import Foundation
import CryptoKit

private struct UpdateVersion: Comparable, Sendable {
    let text: String
    private let components: [Int]

    init?(_ text: String) {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        var values = [Int]()
        for field in fields {
            guard let value = Int(field), value >= 0, String(value) == field else { return nil }
            values.append(value)
        }
        self.text = text
        self.components = values
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

struct SoftwareUpdateRelease: Equatable, Sendable {
    fileprivate struct Package: Equatable, Sendable {
        let file: GitHubUpdateRelease.Asset
        let checksum: GitHubUpdateRelease.Asset
    }

    fileprivate struct SignedArchive: Equatable, Sendable {
        let package: Package
        let signature: GitHubUpdateRelease.Asset
    }

    fileprivate let number: UpdateVersion
    fileprivate let installer: Package
    fileprivate let automaticArchive: SignedArchive?
    let isPrerelease: Bool
    var isDiskImage: Bool { installer.file.name.hasSuffix(".dmg") }
    let hasCommandArchive: Bool
    var supportsAutomaticUpdate: Bool { automaticArchive != nil }
    var packageSize: Int64 { installer.file.size }

    var version: String { number.text }
    var releaseURL: URL { Self.repository.appendingPathComponent("releases/tag/v" + version) }

    private static let repository = URL(string: "https://github.com/kaiamucun/HS_Shot")!
    fileprivate func downloadURL(named filename: String) -> URL {
        Self.repository.appendingPathComponent("releases/download/v" + version).appendingPathComponent(filename)
    }

    fileprivate init?(_ release: GitHubUpdateRelease, newerThan current: UpdateVersion) {
        guard !release.draft, release.tag_name.first == "v",
              let version = UpdateVersion(String(release.tag_name.dropFirst())), version > current else { return nil }
        let base = Self.repository.appendingPathComponent("releases/download/v" + version.text)
        func unique(_ name: String) -> GitHubUpdateRelease.Asset? {
            let matches = release.assets.filter { $0.name == name }
            guard matches.count == 1, let asset = matches.first, asset.size > 0,
                  asset.state == "uploaded",
                  asset.browser_download_url == base.appendingPathComponent(name).absoluteString else { return nil }
            return asset
        }
        func pair(_ brand: String, _ ext: String) -> Package? {
            let name = brand + "-" + version.text + "." + ext
            guard let file = unique(name), let checksum = unique(name + ".sha256"),
                  checksum.size <= 4096 else { return nil }
            return Package(file: file, checksum: checksum)
        }
        // A release can also publish compatibility assets for older HS Shot clients.
        let installer = pair("Waco", "dmg") ?? pair("Waco", "pkg") ??
            pair("HS-Shot", "dmg") ?? pair("HS-Shot", "pkg")
        guard let installer else { return nil }
        self.number = version
        self.isPrerelease = release.prerelease
        self.installer = installer
        // The bundled installer requests this exact archive with --version.
        let archive = pair("Waco", "zip")
        self.hasCommandArchive = archive != nil
        if !release.prerelease, let archive, archive.file.size <= 536_870_912,
           archive.checksum.size == 64 + 2 + archive.file.name.utf8.count + 1,
           let signature = unique(archive.file.name + ".sig"), signature.size == 64 {
            automaticArchive = SignedArchive(package: archive, signature: signature)
        } else {
            automaticArchive = nil
        }
        guard release.html_url == releaseURL.absoluteString else { return nil }
    }
}

private struct GitHubUpdateRelease: Decodable {
    struct Asset: Decodable, Equatable, Sendable {
        let name: String
        let state: String
        let size: Int64
        let browser_download_url: String
        let digest: String?
    }
    let tag_name: String
    let html_url: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
}

enum SoftwareUpdateError: LocalizedError, Equatable {
    case invalidVersion, invalidResponse, rateLimited, invalidChecksum, invalidSignature, sizeMismatch, digestMismatch

    var errorDescription: String? {
        switch self {
        case .invalidVersion: return L("このアプリのバージョンを読み取れませんでした。")
        case .invalidResponse: return L("公式リリースの情報を取得できませんでした。時間をおいてもう一度お試しください。")
        case .rateLimited: return L("GitHubの取得上限に達しました。時間をおいてもう一度お試しください。")
        case .invalidChecksum: return L("更新ファイルに対応するSHA-256確認ファイルを読み取れませんでした。")
        case .invalidSignature: return L("自動更新ファイルの署名を確認できませんでした。")
        case .sizeMismatch: return L("ダウンロードしたファイルサイズが公式リリースと一致しません。")
        case .digestMismatch: return L("更新ファイルのSHA-256が公式リリースと一致しません。")
        }
    }
}

struct SoftwareUpdateService: Sendable {
    private let session: URLSession
    private let temporaryDirectory: URL

    init(session: URLSession = URLSession(configuration: .ephemeral), temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.session = session
        self.temporaryDirectory = temporaryDirectory
    }

    func check(currentVersion: String, stableOnly: Bool = false) async throws -> SoftwareUpdateRelease? {
        try Task.checkCancellation()
        guard let current = UpdateVersion(currentVersion) else { throw SoftwareUpdateError.invalidVersion }
        var newest: SoftwareUpdateRelease?
        var page = 1
        while true {
            try Task.checkCancellation()
            let api = URL(string: "https://api.github.com/repos/kaiamucun/HS_Shot/releases?per_page=100&page=\(page)")!
            var request = request(for: api)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request, delegate: UpdateRedirects(origin: api, asset: false))
            try validate(response, origin: api, asset: false)

            // One incomplete release must not mask a usable release elsewhere in the list.
            struct Entry: Decodable {
                let release: GitHubUpdateRelease?
                init(from decoder: Decoder) { release = try? GitHubUpdateRelease(from: decoder) }
            }
            guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
                throw SoftwareUpdateError.invalidResponse
            }
            for entry in entries {
                guard let release = entry.release, !stableOnly || !release.prerelease,
                      let candidate = SoftwareUpdateRelease(release, newerThan: newest?.number ?? current) else { continue }
                newest = candidate
            }
            try Task.checkCancellation()
            guard entries.count == 100 else { return newest }
            page += 1
        }
    }

    func download(_ release: SoftwareUpdateRelease) async throws -> URL {
        let checksum = try await readMetadata(release.installer.checksum, from: release)
        let expected = try expectedDigest(checksum, for: release.installer.file.name)
        return try await downloadFile(release.installer.file, from: release, expected: expected)
    }

    func downloadAutomaticUpdate(_ release: SoftwareUpdateRelease, publicKey: Data) async throws -> (archive: URL, digest: String) {
        try Task.checkCancellation()
        guard let archive = release.automaticArchive,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else {
            throw SoftwareUpdateError.invalidSignature
        }
        let file = archive.package.file
        let manifest = try await readMetadata(archive.package.checksum, from: release)
        let signature = try await readMetadata(archive.signature, from: release)
        // The signature binds the exact checksum, Waco filename and version to the bundled public key.
        guard key.isValidSignature(signature, for: manifest) else { throw SoftwareUpdateError.invalidSignature }
        let digest = try expectedDigest(manifest, for: file.name)
        guard manifest == Data((digest + "  " + file.name + "\n").utf8) else { throw SoftwareUpdateError.invalidChecksum }
        let url = try await downloadFile(file, from: release, expected: digest, manifest: manifest)
        return (url, digest)
    }

    private func readMetadata(_ asset: GitHubUpdateRelease.Asset, from release: SoftwareUpdateRelease) async throws -> Data {
        try Task.checkCancellation()
        let url = release.downloadURL(named: asset.name)
        let (bytes, response) = try await session.bytes(for: request(for: url), delegate: UpdateRedirects(origin: url, asset: true))
        defer { bytes.task.cancel() }
        try validate(response, origin: url, asset: true)
        var data = Data()
        for try await byte in bytes {
            guard data.count < asset.size else { throw SoftwareUpdateError.sizeMismatch }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard data.count == asset.size else { throw SoftwareUpdateError.sizeMismatch }
        if let published = asset.digest {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard published.lowercased() == "sha256:" + digest else { throw SoftwareUpdateError.digestMismatch }
        }
        return data
    }

    private func downloadFile(_ file: GitHubUpdateRelease.Asset, from release: SoftwareUpdateRelease,
                              expected: String, manifest: Data? = nil) async throws -> URL {
        if let published = file.digest, (manifest != nil || published.hasPrefix("sha256:")),
           published.lowercased() != "sha256:" + expected {
            throw SoftwareUpdateError.digestMismatch
        }

        try Task.checkCancellation()
        let url = release.downloadURL(named: file.name)
        let (temporary, packageResponse) = try await session.download(for: request(for: url),
            delegate: UpdateRedirects(origin: url, asset: true))
        let files = FileManager.default
        defer { try? files.removeItem(at: temporary) }
        try Task.checkCancellation()
        try validate(packageResponse, origin: url, asset: true)
        let attributes = try temporary.resourceValues(forKeys: [.fileSizeKey])
        guard let size = attributes.fileSize, Int64(size) == file.size else { throw SoftwareUpdateError.sizeMismatch }
        let handle = try FileHandle(forReadingFrom: temporary)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw SoftwareUpdateError.digestMismatch }
        try Task.checkCancellation()
        // An installer can still be reading the result of a previous download.
        let directory = temporaryDirectory.appendingPathComponent("Waco-Update-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let package = directory.appendingPathComponent(file.name)
        do {
            try files.moveItem(at: temporary, to: package)
            try manifest?.write(to: package.appendingPathExtension("sha256"), options: .withoutOverwriting)
            try Task.checkCancellation()
            return package
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Waco-Updater", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func validate(_ response: URLResponse, origin: URL, asset: Bool) throws {
        guard let http = response as? HTTPURLResponse, let url = http.url,
              UpdateRedirects.permits(url, origin: origin, asset: asset) else { throw SoftwareUpdateError.invalidResponse }
        if http.statusCode == 429 || (http.statusCode == 403 && http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0") {
            throw SoftwareUpdateError.rateLimited
        }
        guard http.statusCode == 200 else { throw SoftwareUpdateError.invalidResponse }
    }

    private func expectedDigest(_ data: Data, for filename: String) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else { throw SoftwareUpdateError.invalidChecksum }
        let line = text.trimmingCharacters(in: .newlines)
        let digest = line.prefix(64)
        let suffix = line.dropFirst(64)
        let hex = Set("0123456789abcdefABCDEF".utf8)
        guard digest.utf8.count == 64, digest.utf8.allSatisfy(hex.contains),
              suffix == "  " + filename || suffix == " *" + filename else { throw SoftwareUpdateError.invalidChecksum }
        return digest.lowercased()
    }
}

private final class UpdateRedirects: NSObject, URLSessionTaskDelegate {
    let origin: URL
    let asset: Bool
    init(origin: URL, asset: Bool) {
        self.origin = origin
        self.asset = asset
    }

    static func permits(_ url: URL, origin: URL, asset: Bool) -> Bool {
        if url.absoluteString == origin.absoluteString { return true }
        guard asset, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host else { return false }
        return ["release-assets.githubusercontent.com", "objects.githubusercontent.com", "github-releases.githubusercontent.com"].contains(host)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, Self.permits(url, origin: origin, asset: asset) else { completionHandler(nil); return }
        completionHandler(request)
    }
}
