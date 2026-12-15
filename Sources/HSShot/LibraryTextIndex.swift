import AppKit
import Combine

/// LibraryStore gives every replacement rendering a new filename, including revisions of the same draft.
@MainActor final class LibraryTextIndex: ObservableObject {
    typealias Recognizer = @Sendable (URL) async throws -> String

    @Published private(set) var isIndexing = false

    private let root: URL
    private let cacheDirectory: URL
    private let recognize: Recognizer
    private var activeFilenames = Set<String>()
    private var textByFilename: [String: String] = [:]
    private var failed = Set<String>()
    private var pending: [String] = []
    private var didReconcile = false
    private var worker: Task<Void, Never>?

    init(root: URL, recognize: @escaping Recognizer) {
        self.root = root
        self.cacheDirectory = root.appendingPathComponent(".ocr-search-v1", isDirectory: true)
        self.recognize = recognize
    }

    deinit { worker?.cancel() }

    nonisolated static func recognizeRenderedImage(_ url: URL) async throws -> String {
        guard let image = NSImage(contentsOf: url) else { throw LibraryError.invalidImage }
        return try await ImageServices.recognizeText(in: image)
    }

    func contains(_ search: String, in item: CaptureItem) -> Bool {
        item.kind == .image && (textByFilename[item.filename]?.localizedStandardContains(search) == true)
    }

    /// The paste panel may only preview the currently indexed, public rendering.
    func renderedText(for item: CaptureItem) -> String? {
        guard item.availableToPastePanel, activeFilenames.contains(item.filename) else { return nil }
        return textByFilename[item.filename]
    }

    func reconcile(_ items: [CaptureItem]) {
        let filenames = items.compactMap { item -> String? in
            guard item.kind == .image, item.isProtectedSource != true,
                  URL(fileURLWithPath: item.filename).lastPathComponent == item.filename else { return nil }
            return item.filename
        }
        let next = Set(filenames)
        guard !didReconcile || next != activeFilenames else { return }

        let cacheExists = Self.isCacheDirectory(cacheDirectory)
        if !didReconcile && cacheExists {
            // Also discard cache files left by a quit between a library commit and cache cleanup.
            let cached = (try? FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)) ?? []
            for file in cached where file.hasSuffix(".png.txt") && !next.contains(String(file.dropLast(4))) {
                try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(file))
            }
        }
        didReconcile = true
        for removed in activeFilenames.subtracting(next) {
            textByFilename.removeValue(forKey: removed)
            failed.remove(removed)
            if cacheExists { try? FileManager.default.removeItem(at: cachedURL(for: removed)) }
        }
        activeFilenames = next
        // Newest first. A changed set can include the in-flight file, so the worker rechecks its state.
        pending = filenames.reversed().filter { textByFilename[$0] == nil && !failed.contains($0) }
        guard !pending.isEmpty, worker == nil else { return }
        isIndexing = true
        worker = Task(priority: .utility) { [weak self, root, recognize] in
            while !Task.isCancelled, let filename = self?.nextFilename(),
                  let cache = self?.cachedURL(for: filename) {
                let source = root.appendingPathComponent(filename)
                let cached = await Self.readCache(cache, for: source)
                let text: String?
                if let cached { text = cached }
                else { text = try? await recognize(source) }
                guard !Task.isCancelled else { return }
                self?.finish(filename: filename, text: text, wasCached: cached != nil)
            }
            self?.worker = nil
            self?.isIndexing = false
        }
    }

    private func nextFilename() -> String? {
        while let filename = pending.popLast() {
            if textByFilename[filename] == nil && !failed.contains(filename) { return filename }
        }
        return nil
    }

    private func cachedURL(for filename: String) -> URL {
        cacheDirectory.appendingPathComponent(filename).appendingPathExtension("txt")
    }

    private nonisolated static func isCacheDirectory(_ url: URL) -> Bool {
        let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return info?.isDirectory == true && info?.isSymbolicLink == false
    }

    private nonisolated static func readCache(_ cache: URL, for source: URL) async -> String? {
        guard isCacheDirectory(cache.deletingLastPathComponent()),
              let info = try? cache.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey, .isRegularFileKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, let cachedAt = info.contentModificationDate,
              let changedAt = try? source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              cachedAt >= changedAt else { return nil }
        return try? String(contentsOf: cache, encoding: .utf8)
    }

    private func finish(filename: String, text: String?, wasCached: Bool) {
        // A recognizer can finish after its source was deleted or covered by a new black mask.
        guard activeFilenames.contains(filename) else { return }
        guard let text else { failed.insert(filename); return }
        objectWillChange.send()
        textByFilename[filename] = text
        if !wasCached {
            // A full or read-only disk still allows searching this session's recognized text.
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            guard Self.isCacheDirectory(cacheDirectory) else { return }
            try? text.write(to: cachedURL(for: filename), atomically: true, encoding: .utf8)
        }
    }
}
