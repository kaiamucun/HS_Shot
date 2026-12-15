import AppKit
import XCTest
@testable import HSShot

final class PasteLinkPreviewTests: XCTestCase {
    func testRequiresConsentVisibleHistoryAndEligibleWebsite() throws {
        let link = try XCTUnwrap(PasteLink(" https://example.com/q?word=12#here "))
        XCTAssertNil(link.previewURL(enabled: false, temporary: false, visible: true))
        XCTAssertNil(link.previewURL(enabled: true, temporary: true, visible: true))
        XCTAssertNil(link.previewURL(enabled: true, temporary: false, visible: false))
        XCTAssertEqual(link.previewURL(enabled: true, temporary: false, visible: true)?.absoluteString,
                       "https://example.com/q?word=12")
        XCTAssertEqual(link.url.fragment, "here")
        for invalid in ["file:///tmp/a.txt", "javascript:1", "ftp://example.com", "https://a:b@example.com",
                        "https://example.com bad", "https://example.com/" + String(repeating: "a", count: 8192)] {
            XCTAssertNil(PasteLink(invalid), invalid)
        }
        for text in ["http://example.com", "https://localhost", "https://localhost.local", "https://web.lan",
                     "https://127.0.0.1", "https://[::1]", "https://example.com:8443", "https://ns.internal",
                     "https://files", "https://192.168.0.2", "https://app.home.arpa"] {
            XCTAssertNil(PasteLink(text)?.previewURL(enabled: true, temporary: false, visible: true), text)
        }
    }

    func testPrefersSocialMetadataAndRestrictsIconAndRedirectOrigins() throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/area/index"))
        let html = """
        <!doctype html><html><head><title>別のタイトル</title>
        <meta name="description" content="その他">
        <meta property="og:title" content=" ショット &amp;  コピペ ">
        <meta property="og:description" content=" 詳しい説明 ">
        <link rel="icon" href="https://elsewhere.com/track">
        <link rel="shortcut icon" href="dog.png"></head></html>
        """
        let info = try PasteLinkMetadata(html: Data(html.utf8), page: page)
        XCTAssertEqual(info.title, "ショット & コピペ")
        XCTAssertEqual(info.summary, "詳しい説明")
        XCTAssertEqual(info.iconURL.absoluteString, "https://example.com/area/dog.png")
        for value in ["http://example.com", "https://app.example.com/", "https://x@example.com/", "file:///tmp/image",
                      "https://example.com:4443", "https://localhost", "data:image/png;base64,AA"] {
            XCTAssertFalse(PasteLink.sameOrigin(try XCTUnwrap(URL(string: value)), as: page))
        }
    }

    func testFallbackDescriptionFaviconAndBoundedText() throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/area/index?q=abc"))
        let html = """
        <html><head><title>\(String(repeating: "犬", count: 900))</title>
        <meta name="description" content=" 1   2 ">
        <link rel="icon" href="file:///tmp/test"></head><body></body></html>
        """
        let info = try PasteLinkMetadata(html: Data(html.utf8), page: page)
        XCTAssertEqual(info.title?.count, 512)
        XCTAssertEqual(info.summary, "1 2")
        XCTAssertEqual(info.iconURL.absoluteString, "https://example.com/favicon.ico")
    }

    func testPrivateSessionRetrievesPageAndIconAndRejectsInvalidResponses() async throws {
        let configuration = PasteLinkClient.configuration()
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        configuration.protocolClasses = [LinkPreviewStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PasteLinkClient()
        let page = try XCTUnwrap(URL(string: "https://example.com/"))
        let metadata = try await client.metadata(for: page, session: session)
        XCTAssertEqual(metadata.title, "ページ")
        let icon = try await client.icon(for: metadata, session: session)
        XCTAssertEqual(icon?.width, 1)
        for path in ["outside", "failure", "favicon.ico"] {
            do {
                _ = try await client.metadata(for: page.appendingPathComponent(path), session: session)
                XCTFail("Unexpected response for \(path)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .badServerResponse)
            }
        }
    }
}

private final class LinkPreviewStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let original = request.url!
        let image = original.path == "/favicon.ico"
        let content = image ? Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
            : Data("<html><head><title>ページ</title></head></html>".utf8)
        let url = original.path == "/outside" ? URL(string: "https://other.example.com")! : original
        let response = HTTPURLResponse(url: url, statusCode: original.path == "/failure" ? 403 : 200,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": image ? "image/png" : "text/html"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: content)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
