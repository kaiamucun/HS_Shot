import CryptoKit
import Foundation
import XCTest
@testable import HSShot

final class SoftwareUpdateServiceTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private func api(page: Int = 1) -> String { "https://api.github.com/repos/kaiamucun/HS_Shot/releases?per_page=100&page=\(page)" }
    private let repository = "https://github.com/kaiamucun/HS_Shot"
    private let bytes = Data("PKG fixture".utf8)
    private var routes: [String: UpdateStub.Reply] = [:]

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        UpdateStub.remove(id: root.lastPathComponent)
        try FileManager.default.removeItem(at: root)
    }

    private func checksum(for name: String, bytes: Data) -> Data {
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return Data((digest + "  " + name + "\n").utf8)
    }

    private func release(_ version: String, prerelease: Bool = false, draft: Bool = false,
                         checksumName: String? = nil, packageSource: String? = nil, packageSize: Int? = nil,
                         packageState: String = "uploaded", manifest: Data? = nil, format: String = "pkg",
                         brand: String = "HS-Shot") -> [String: Any] {
        let name = brand + "-" + version + "." + format
        let prefix = repository + "/releases/download/v" + version + "/"
        let manifestName = checksumName ?? name + ".sha256"
        let data = manifest ?? checksum(for: name, bytes: bytes)
        routes[prefix + name] = .init(data: bytes)
        routes[prefix + manifestName] = .init(data: data)
        return ["tag_name": "v" + version, "html_url": repository + "/releases/tag/v" + version,
                "draft": draft, "prerelease": prerelease, "assets": [
                    ["name": name, "size": packageSize ?? bytes.count, "state": packageState, "browser_download_url": packageSource ?? prefix + name],
                    ["name": manifestName, "size": data.count, "state": "uploaded", "browser_download_url": prefix + manifestName]
                ]]
    }

    private func service(_ releases: [[String: Any]]) throws -> SoftwareUpdateService {
        routes[api()] = .init(data: try JSONSerialization.data(withJSONObject: releases))
        return stubService()
    }

    private func signedRelease(_ version: String, key: Curve25519.Signing.PrivateKey,
                               prerelease: Bool = false, manifest: Data? = nil) throws -> [String: Any] {
        let name = "Waco-\(version).zip"
        let data = manifest ?? checksum(for: name, bytes: bytes)
        var image = release(version, prerelease: prerelease, format: "dmg", brand: "Waco")
        let zip = release(version, manifest: data, format: "zip", brand: "Waco")
        var assets = try [image, zip].flatMap { try XCTUnwrap($0["assets"] as? [[String: Any]]) }
        let url = repository + "/releases/download/v\(version)/" + name + ".sig"
        let signature = try key.signature(for: data)
        routes[url] = .init(data: signature)
        assets.append(["name": name + ".sig", "size": signature.count, "state": "uploaded", "browser_download_url": url])
        image["assets"] = assets
        return image
    }

    private func assertAutomaticFailure(_ updates: SoftwareUpdateService, _ release: SoftwareUpdateRelease,
                                        key: Data, expected: SoftwareUpdateError,
                                        file: StaticString = #filePath, line: UInt = #line) async throws {
        do {
            _ = try await updates.downloadAutomaticUpdate(release, publicKey: key)
            XCTFail("An unverified archive must never be staged", file: file, line: line)
        } catch let error as SoftwareUpdateError {
            XCTAssertEqual(error, expected, file: file, line: line)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [], file: file, line: line)
    }

    private func stubService() -> SoftwareUpdateService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateStub.self]
        config.httpAdditionalHeaders = ["X-HSShot-Test-ID": root.lastPathComponent]
        UpdateStub.install(routes: routes, id: root.lastPathComponent)
        return SoftwareUpdateService(session: URLSession(configuration: config), temporaryDirectory: root)
    }

    func testOnlyCompletedOfficialNewerPackagesQualifyIncludingPrereleases() async throws {
        let updates = try service([
            release("1.4.1"), release("1.9.3"), release("1.10.0", prerelease: true), release("1.9.99"),
            release("8.0.0", draft: true), release("7.0.0", checksumName: "other.sha256"),
            release("6.0.0", packageSource: "https://github.com/unrelated/tool/releases/download/v6.0.0/HS-Shot-6.0.0.pkg"),
            release("5.0.0", packageState: "starter"), release("4.0.0", packageSize: 0), release("3.0.0-beta"),
            ["tag_name": "v9.0.0"]
        ])
        let result = try await updates.check(currentVersion: "1.4.1")
        XCTAssertEqual(result?.version, "1.10.0")
        XCTAssertEqual(result?.isPrerelease, true)
        XCTAssertEqual(result?.releaseURL.absoluteString, repository + "/releases/tag/v1.10.0")
        let none = try await updates.check(currentVersion: "1.10.0")
        XCTAssertNil(none)
    }

    func testAutomaticDownloadSelectsOnlyStableAndStagesSignedChecksumBesideZIP() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let updates = try service([signedRelease("2.0.0", key: key, prerelease: true), signedRelease("1.6.0", key: key)])
        let latest = try await updates.check(currentVersion: "1.5.0")
        let preview = try XCTUnwrap(latest)
        XCTAssertEqual(preview.version, "2.0.0")
        XCTAssertFalse(preview.supportsAutomaticUpdate)
        try await assertAutomaticFailure(updates, preview, key: key.publicKey.rawRepresentation, expected: .invalidSignature)
        let stable = try await updates.check(currentVersion: "1.5.0", stableOnly: true)
        let next = try XCTUnwrap(stable)
        XCTAssertEqual(next.version, "1.6.0")
        XCTAssertTrue(next.supportsAutomaticUpdate)
        XCTAssertTrue(next.hasCommandArchive)
        async let first = updates.downloadAutomaticUpdate(next, publicKey: key.publicKey.rawRepresentation)
        async let second = updates.downloadAutomaticUpdate(next, publicKey: key.publicKey.rawRepresentation)
        let results = try await [first, second]
        XCTAssertNotEqual(results[0].archive, results[1].archive)
        let name = "Waco-1.6.0.zip"
        let manifest = checksum(for: name, bytes: bytes)
        for (archive, digest) in results {
            let folder = archive.deletingLastPathComponent()
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            XCTAssertTrue(folder.lastPathComponent.hasPrefix("Waco-Update-"))
            XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o700)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), [name, name + ".sha256"])
            XCTAssertEqual(archive.lastPathComponent, name)
            XCTAssertEqual(try Data(contentsOf: archive), bytes)
            XCTAssertEqual(try Data(contentsOf: archive.appendingPathExtension("sha256")), manifest)
            XCTAssertEqual(digest, String(decoding: manifest.prefix(64), as: UTF8.self))
        }
    }

    func testAutomaticUpdateRequiresUniqueOfficialAssetsOfExpectedSizes() async throws {
        let key = Curve25519.Signing.PrivateKey()
        var candidate = try signedRelease("1.6.0", key: key)
        let assets = try XCTUnwrap(candidate["assets"] as? [[String: Any]])
        let signature = try XCTUnwrap(assets.last)
        var invalid = [Array(assets.dropLast()), assets + [signature]]
        for (index, field, value) in [(2, "size", 536_870_913 as Any), (3, "size", 65), (4, "size", 63),
                                     (4, "browser_download_url", "https://example.org/file.sig"), (4, "state", "starter")] {
            var changed = assets
            changed[index][field] = value
            invalid.append(changed)
        }
        for incomplete in invalid {
            candidate["assets"] = incomplete
            let updates = try service([candidate])
            let stable = try await updates.check(currentVersion: "1.5.0", stableOnly: true)
            let next = try XCTUnwrap(stable)
            XCTAssertTrue(next.isDiskImage)
            XCTAssertFalse(next.supportsAutomaticUpdate)
            try await assertAutomaticFailure(updates, next, key: key.publicKey.rawRepresentation, expected: .invalidSignature)
        }
    }

    func testAutomaticDownloadRejectsWrongKeyAndNoncanonicalSignedManifests() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let updates = try service([signedRelease("1.6.0", key: key)])
        let result = try await updates.check(currentVersion: "1.5.0")
        let next = try XCTUnwrap(result)
        for badKey in [Data(), Curve25519.Signing.PrivateKey().publicKey.rawRepresentation] {
            try await assertAutomaticFailure(updates, next, key: badKey, expected: .invalidSignature)
        }
        let digest = String(decoding: checksum(for: "Waco-1.6.0.zip", bytes: bytes).prefix(64), as: UTF8.self)
        for line in [digest + "  Waco-1.6.1.zip\n", digest + " *Waco-1.6.0.zip\n",
                     digest + "  Waco-1.6.0.zip\r", digest.uppercased() + "  Waco-1.6.0.zip\n"] {
            let updates = try service([signedRelease("1.6.0", key: key, manifest: Data(line.utf8))])
            try await assertAutomaticFailure(updates, next, key: key.publicKey.rawRepresentation, expected: .invalidChecksum)
        }
    }

    func testAutomaticDownloadRejectsTamperedDataUnexpectedSizesAndForeignResponses() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let updates = try service([signedRelease("1.6.0", key: key)])
        let result = try await updates.check(currentVersion: "1.5.0")
        let next = try XCTUnwrap(result)
        let url = repository + "/releases/download/v1.6.0/Waco-1.6.0.zip"
        for suffix in ["", ".sha256", ".sig"] {
            let original = try XCTUnwrap(routes[url + suffix])
            var changed = original.data
            changed[0] ^= 1
            let cases: [(UpdateStub.Reply, SoftwareUpdateError)] = [
                (.init(data: changed), suffix.isEmpty ? .digestMismatch : .invalidSignature),
                (.init(data: original.data + Data([0])), .sizeMismatch),
                (.init(data: original.data, source: URL(string: "https://example.org/update")), .invalidResponse)
            ]
            for (reply, expected) in cases {
                routes[url + suffix] = reply
                try await assertAutomaticFailure(stubService(), next, key: key.publicKey.rawRepresentation, expected: expected)
            }
            routes[url + suffix] = original
        }
    }

    func testAutomaticDownloadHonorsCancellation() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let updates = try service([signedRelease("1.6.0", key: key)])
        let result = try await updates.check(currentVersion: "1.5.0")
        let next = try XCTUnwrap(result)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await updates.downloadAutomaticUpdate(next, publicKey: key.publicKey.rawRepresentation)
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled update must not be staged")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testDiskImageWorksWithoutPKGAndIsPreferredWhenBothArePublished() async throws {
        let dmg = release("1.5.0", format: "dmg")
        let pkg = release("1.5.0")
        let zip = release("1.5.0", format: "zip")
        var combined = dmg
        combined["assets"] = try [dmg, pkg, zip].flatMap { try XCTUnwrap($0["assets"] as? [[String: Any]]) }
        for candidate in [dmg, combined] {
            let updates = try service([candidate])
            let result = try await updates.check(currentVersion: "1.4.1")
            let next = try XCTUnwrap(result)
            XCTAssertTrue(next.isDiskImage)
            XCTAssertFalse(next.hasCommandArchive, "Waco's installer cannot use a legacy ZIP")
            let diskImage = try await updates.download(next)
            XCTAssertEqual(diskImage.lastPathComponent, "HS-Shot-1.5.0.dmg")
            XCTAssertEqual(try Data(contentsOf: diskImage), bytes)
        }
    }

    func testWacoInstallersTakePrecedenceAndUseVerifiedOfficialFilenames() async throws {
        let legacy = release("1.5.1", format: "dmg")
        let package = release("1.5.1", brand: "Waco")
        let image = release("1.5.1", format: "dmg", brand: "Waco")
        let archive = release("1.5.1", format: "zip", brand: "Waco")
        let incomplete = release("1.5.1", packageState: "starter", format: "dmg", brand: "Waco")
        for (inputs, filename, command) in [
            ([image], "Waco-1.5.1.dmg", false),
            ([package], "Waco-1.5.1.pkg", false),
            ([legacy, package, image, archive], "Waco-1.5.1.dmg", true),
            ([legacy, incomplete, package], "Waco-1.5.1.pkg", false),
            ([legacy, incomplete], "HS-Shot-1.5.1.dmg", false)
        ] {
            var combined = inputs[0]
            combined["assets"] = try inputs.flatMap { try XCTUnwrap($0["assets"] as? [[String: Any]]) }
            let updates = try service([combined])
            let result = try await updates.check(currentVersion: "1.5.0")
            let next = try XCTUnwrap(result)
            XCTAssertEqual(next.releaseURL.absoluteString, repository + "/releases/tag/v1.5.1")
            XCTAssertEqual(next.isDiskImage, filename.hasSuffix(".dmg"))
            XCTAssertEqual(next.hasCommandArchive, command)
            let file = try await updates.download(next)
            XCTAssertEqual(file.lastPathComponent, filename)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testWacoRejectsMismatchedNamesAndForeignURLsWithoutMixingBrands() async throws {
        let invalid = release("1.5.1", manifest: checksum(for: "HS-Shot-1.5.1.dmg", bytes: bytes),
                              format: "dmg", brand: "Waco")
        let updates = try service([
            invalid,
            release("1.5.2", checksumName: "HS-Shot-1.5.2.dmg.sha256", format: "dmg", brand: "Waco"),
            release("1.5.3", packageSource: repository + "/releases/download/v1.5.3/HS-Shot-1.5.3.pkg", brand: "Waco"),
            release("1.5.4", packageSource: "https://example.com/Waco-1.5.4.pkg", brand: "Waco")
        ])
        let result = try await updates.check(currentVersion: "1.5.0")
        let candidate = try XCTUnwrap(result)
        XCTAssertEqual(candidate.version, "1.5.1")
        do {
            _ = try await updates.download(candidate)
            XCTFail("The legacy filename must not validate the renamed disk image")
        } catch let error as SoftwareUpdateError { XCTAssertEqual(error, .invalidChecksum) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testDamagedDiskImageManifestAndUntrustedLinksCannotPassAsUpdates() async throws {
        let invalid = release("1.5.1", manifest: checksum(for: "HS-Shot-1.5.1.pkg", bytes: bytes), format: "dmg")
        let updates = try service([invalid, release("1.6.0", packageSource: "https://example.com/HS-Shot-1.6.0.dmg", format: "dmg"),
                                   release("1.7.0", checksumName: "incomplete.sha256", format: "dmg")])
        let result = try await updates.check(currentVersion: "1.4.1")
        let candidate = try XCTUnwrap(result)
        XCTAssertEqual(candidate.version, "1.5.1")
        do {
            _ = try await updates.download(candidate)
            XCTFail("A PKG checksum cannot identify a disk image")
        } catch let error as SoftwareUpdateError { XCTAssertEqual(error, .invalidChecksum) }
    }

    func testIncompleteDiskImageAndWrongCommandArchiveKeepLegacyPackageWorking() async throws {
        let pkg = release("1.5.0")
        let dmg = release("1.5.0", packageState: "starter", format: "dmg")
        let zip = release("1.5.0", packageSource: "https://example.com/zip", format: "zip", brand: "Waco")
        var combined = pkg
        combined["assets"] = try [pkg, dmg, zip].flatMap { try XCTUnwrap($0["assets"] as? [[String: Any]]) }
        let updates = try service([combined])
        let result = try await updates.check(currentVersion: "1.4.1")
        let next = try XCTUnwrap(result)
        XCTAssertFalse(next.isDiskImage)
        XCTAssertFalse(next.hasCommandArchive)
        let file = try await updates.download(next)
        XCTAssertEqual(file.pathExtension, "pkg")
    }

    func testChecksFurtherPagesForHigherNumericVersion() async throws {
        let second = release("10.0.0")
        routes[api(page: 2)] = .init(data: try JSONSerialization.data(withJSONObject: [second]))
        let updates = try service(Array(repeating: release("1.0.0"), count: 100))
        let result = try await updates.check(currentVersion: "1.4.1")
        XCTAssertEqual(result?.version, "10.0.0")
        XCTAssertEqual(result?.isPrerelease, false)
    }

    func testConcurrentDownloadsKeepMatchingOfficialFilenamesAndSeparateVerifiedFiles() async throws {
        let updates = try service([release("1.4.1")])
        let next = try await updates.check(currentVersion: "1.4.0")
        let candidate = try XCTUnwrap(next)
        async let first = updates.download(candidate)
        async let second = updates.download(candidate)
        let files = try await [first, second]
        XCTAssertNotEqual(files[0], files[1])
        for file in files {
            XCTAssertEqual(file.lastPathComponent, "HS-Shot-1.4.1.pkg")
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testWrongFilenameDigestOrPackageSizeCannotProduceInstaller() async throws {
        let name = "HS-Shot-1.4.1.pkg"
        let cases: [(Data, Int, SoftwareUpdateError)] = [
            (checksum(for: "wrong.pkg", bytes: bytes), bytes.count, .invalidChecksum),
            (checksum(for: name, bytes: Data("changed".utf8)), bytes.count, .digestMismatch),
            (checksum(for: name, bytes: bytes), bytes.count + 1, .sizeMismatch)
        ]
        for (manifest, size, expected) in cases {
            let updates = try service([release("1.4.1", packageSize: size, manifest: manifest)])
            let next = try await updates.check(currentVersion: "1.4.0")
            do {
                _ = try await updates.download(XCTUnwrap(next))
                XCTFail("An invalid installer must never be published")
            } catch let error as SoftwareUpdateError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        }
    }

    func testAnUnofficialPackageResponseCannotSupplyTheInstaller() async throws {
        let releaseInfo = release("1.4.1")
        routes[repository + "/releases/download/v1.4.1/HS-Shot-1.4.1.pkg"] =
            .init(data: bytes, source: URL(string: "https://release-assets.githubusercontent.com.example.org/file.pkg"))
        let updates = try service([releaseInfo])
        let next = try await updates.check(currentVersion: "1.4.0")
        do {
            _ = try await updates.download(XCTUnwrap(next))
            XCTFail("Only official release asset redirects may supply a package")
        } catch let error as SoftwareUpdateError { XCTAssertEqual(error, .invalidResponse) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testAPIErrorIsNotReportedAsUpToDateAndForeignResponsesAreRejected() async throws {
        for reply in [UpdateStub.Reply(data: Data(), status: 429),
                      UpdateStub.Reply(data: Data("[]".utf8), source: URL(string: "https://example.org/list")!)] {
            routes[api()] = reply
            do {
                _ = try await stubService().check(currentVersion: "1.4.1")
                XCTFail("An error is distinct from an empty release list")
            } catch let error as SoftwareUpdateError {
                switch (reply.status, error) {
                case (429, .rateLimited), (200, .invalidResponse): break
                default: XCTFail("Unexpected update error: \(error)")
                }
            }
        }
    }
}

final class UpdateStub: URLProtocol {
    struct Reply {
        let data: Data
        var status = 200
        var source: URL?
    }
    private static let lock = NSLock()
    private static var routes: [String: [String: Reply]] = [:]

    static func install(routes: [String: Reply], id: String) {
        lock.lock(); defer { lock.unlock() }
        Self.routes[id] = routes
    }

    static func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        routes.removeValue(forKey: id)
    }

    private static func response(for request: URLRequest) -> Reply? {
        lock.lock(); defer { lock.unlock() }
        guard let id = request.value(forHTTPHeaderField: "X-HSShot-Test-ID"), let url = request.url else { return nil }
        return routes[id]?[url.absoluteString]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let original = request.url, let reply = Self.response(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return
        }
        let response = HTTPURLResponse(url: reply.source ?? original, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": String(reply.data.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
