import AppKit
import ImageIO
import SwiftUI

struct PasteLink {
    static let preference = "clipboard.linkPreviews"
    let url: URL

    init?(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 8192, !value.contains(where: \.isWhitespace),
              let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        self.url = url
    }

    // Opening in the browser is an explicit user action. Background requests
    // are opt-in, HTTPS only and exclude IP literals and local host names.
    func previewURL(enabled: Bool, temporary: Bool, visible: Bool) -> URL? {
        guard enabled, visible, !temporary, url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              host.utf8.count <= 253 else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, let suffix = labels.last, suffix.count > 1,
              (suffix.allSatisfy(\.isLetter) || suffix.hasPrefix("xn--")),
              !["localhost", "local", "internal", "lan", "home", "test", "invalid", "arpa", "onion"].contains(suffix),
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" &&
                  $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return nil }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        return parts?.url
    }

    static func sameOrigin(_ candidate: URL, as page: URL) -> Bool {
        page.scheme?.lowercased() == "https" && (page.port == nil || page.port == 443) &&
            candidate.scheme?.lowercased() == "https" && candidate.host?.lowercased() == page.host?.lowercased() &&
            candidate.user == nil && candidate.password == nil && (candidate.port == nil || candidate.port == 443)
    }
}

struct PasteLinkMetadata {
    var title: String?
    var summary: String?
    let iconURL: URL

    init(html: Data, page: URL) throws {
        // Parse inert HTML, without a web view, scripts, subresources or external entities.
        let document = try XMLDocument(xmlString: String(decoding: html, as: UTF8.self),
                                       options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let text = value.prefix(512).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.isEmpty ? nil : text
        }
        var icon: URL?
        for case let element as XMLElement in try document.nodes(forXPath: "//head/*") {
            func attr(_ name: String) -> String? { element.attribute(forName: name)?.stringValue }
            switch element.name?.lowercased() {
            case "title": title = title ?? clean(element.stringValue)
            case "meta":
                let key = (attr("property") ?? attr("name"))?.lowercased()
                guard let content = clean(attr("content")) else { continue }
                if key == "og:title" { title = content }
                if key == "og:description" || (key == "description" && summary == nil) { summary = content }
            case "link":
                guard icon == nil, attr("rel")?.lowercased().split(separator: " ").contains("icon") == true,
                      let href = attr("href"), !href.isEmpty, href.utf8.count <= 4096,
                      let url = URL(string: href, relativeTo: page)?.absoluteURL,
                      PasteLink.sameOrigin(url, as: page) else { continue }
                icon = url
            default: break
            }
        }
        guard let favicon = icon ?? URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL else {
            throw URLError(.badURL)
        }
        iconURL = favicon
    }
}

final class PasteLinkClient: NSObject, URLSessionTaskDelegate {
    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 6
        return config
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let page = task.originalRequest?.url, let next = request.url,
              PasteLink.sameOrigin(next, as: page) else { completionHandler(nil); return }
        completionHandler(request)
    }

    private func read(_ url: URL, image: Bool, session: URLSession) async throws -> (Data, URL) {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.setValue(image ? "image/*" : "text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let final = http.url, PasteLink.sameOrigin(final, as: url),
              let mime = http.mimeType,
              image ? mime.hasPrefix("image/") : ["text/html", "application/xhtml+xml"].contains(mime)
        else { throw URLError(.badServerResponse) }
        // A page can be very large. Only its leading metadata is useful here.
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if !image, byte == 62, data.suffix(7).elementsEqual("</head>".utf8) { break }
            if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            if data.count == 256 * 1024 {
                if image { throw URLError(.dataLengthExceedsMaximum) }
                break
            }
        }
        try Task.checkCancellation()
        return (data, final)
    }

    func metadata(for url: URL, session: URLSession) async throws -> PasteLinkMetadata {
        let (data, page) = try await read(url, image: false, session: session)
        return try PasteLinkMetadata(html: data, page: page)
    }

    func icon(for metadata: PasteLinkMetadata, session: URLSession) async throws -> CGImage? {
        let (data, _) = try await read(metadata.iconURL, image: true, session: session)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "com.microsoft.ico", "com.compuserve.gif", "org.webmproject.webp"].contains(type)
        else { return nil }
        let image = try MediaImage(data)
        guard image.size.width <= 2048, image.size.height <= 2048 else { return nil }
        return try image.thumbnail(maximum: 64)
    }
}

struct PasteLinkPreview: View {
    let link: PasteLink
    let item: ClipItem
    @ObservedObject var controller: PastePanelController
    @ObservedObject var store: ClipboardStore
    @AppStorage(PasteLink.preference) private var enabled = false
    @State private var metadata: PasteLinkMetadata?
    @State private var icon: CGImage?
    @State private var failed = false

    private var request: URL? {
        link.previewURL(enabled: enabled, temporary: store.temporary || item.temporary,
                        visible: controller.historyVisible && controller.tab == .history)
    }

    private var current: Bool {
        guard controller.historyVisible, controller.tab == .history,
              controller.selection.order.isEmpty else { return false }
        let rows = controller.rows
        let selected = controller.selection.cursor ?? rows.first?.id
        return selected == item.id && rows.contains {
            if case .clip(let clip) = $0 { return clip.id == item.id && clip.text == item.text }
            return false
        }
    }

    var body: some View {
        let url = request
        HStack(spacing: 10) {
            if url != nil, let icon {
                Image(decorative: icon, scale: 2).resizable().scaledToFit().frame(width: 26, height: 26)
            } else {
                Image(systemName: "globe").font(.title2).foregroundStyle(ShotTheme.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: (url == nil ? nil : metadata?.title) ?? link.url.host ?? "URL")
                    .font(.callout.bold()).lineLimit(1)
                if url != nil, let summary = metadata?.summary {
                    Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else if url != nil && failed {
                    Text(L("ページ情報を取得できませんでした")).font(.caption).foregroundStyle(.secondary)
                } else if !enabled && link.previewURL(enabled: true, temporary: store.temporary || item.temporary,
                                                      visible: controller.historyVisible) != nil {
                    Text(L("自動プレビューは設定でオンにできます")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if url != nil && metadata == nil && !failed { ProgressView().controlSize(.small) }
            Button(L("ブラウザで開く")) {
                guard current else { return }
                if !NSWorkspace.shared.open(link.url) { controller.notice = { L("URLを開けませんでした。") } }
            }.keyboardShortcut("r").controlSize(.small).help(L("ブラウザで開く ⌘R"))
        }
        .padding(10).background(ShotTheme.background, in: RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            metadata = nil
            icon = nil
            failed = false
            guard let url else { return }
            do {
                // Avoid making requests while the user is moving through the list.
                try await Task.sleep(for: .milliseconds(450))
                guard current, request == url else { return }
                let session = URLSession(configuration: PasteLinkClient.configuration())
                defer { session.invalidateAndCancel() }
                let client = PasteLinkClient()
                let info = try await client.metadata(for: url, session: session)
                guard !Task.isCancelled, current, request == url else { return }
                metadata = info
                let image = try? await client.icon(for: info, session: session)
                guard !Task.isCancelled, current, request == url else { return }
                icon = image
            } catch {
                if !Task.isCancelled, current, request == url { failed = true }
            }
        }
    }
}
