import CryptoKit
import Foundation
import Security

/// One local Keychain key per collection. Only the randomly generated key goes in
/// the Keychain. Associated data binds each encrypted object to its collection/name.
struct LocalVault {
    let directory: URL
    private let keys: VaultKey

    init(directory: URL) {
        self.directory = directory
        keys = VaultKey(account: directory.lastPathComponent)
    }

    /// Isolated test vault. Never consults or changes the user's Keychain.
    init(directory: URL, key: SymmetricKey) {
        self.directory = directory
        keys = VaultKey(account: directory.lastPathComponent, key: key)
    }

    func read(_ name: String) throws -> Data? {
        let url = try location(name)
        let bytes: Data
        do { bytes = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        let key = try keys.get(create: false)
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key, authenticating: context(name))
        } catch {
            throw VaultError.authentication
        }
    }

    func write(_ data: Data, name: String) throws {
        let url = try location(name)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else { throw VaultError.invalidPath }
        let key = try keys.get(create: !manager.fileExists(atPath: url.path))
        guard let sealed = try AES.GCM.seal(data, using: key, authenticating: context(name)).combined else {
            throw VaultError.authentication
        }
        try sealed.write(to: url, options: .atomic)
    }

    func remove(_ name: String) throws {
        do {
            let url = try location(name)
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false else { throw VaultError.invalidPath }
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
    }

    private func context(_ name: String) -> Data {
        // These bytes authenticate existing ciphertext and must survive product renames.
        Data("HS Shot/v1/\(directory.lastPathComponent)/\(name)".utf8)
    }

    private func location(_ name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw VaultError.invalidPath
        }
        let url = directory.appendingPathComponent(name)
        do {
            let container = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard container.isDirectory == true, container.isSymbolicLink == false else { throw VaultError.invalidPath }
            let file = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard file.isRegularFile == true, file.isSymbolicLink == false else { throw VaultError.invalidPath }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Both the vault directory and the requested object may be new.
        }
        return url
    }
}

private final class VaultKey {
    private let lock = NSLock()
    private let account: String
    private var cached: SymmetricKey?

    init(account: String, key: SymmetricKey? = nil) {
        self.account = account
        cached = key
    }

    func get(create: Bool) throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "jp.huntersite.hsshot.local-vault.v1",
            kSecAttrAccount: account,
            kSecAttrSynchronizable: false
        ]
        var lookup = query
        lookup[kSecReturnData] = true
        var result: CFTypeRef?
        var status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound && create {
            let key = SymmetricKey(size: .bits256)
            var add = query
            add[kSecValueData] = key.withUnsafeBytes { Data($0) }
            add[kSecAttrLabel] = "Waco · " + account
            status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecSuccess {
                cached = key
                return key
            }
            if status == errSecDuplicateItem {
                status = SecItemCopyMatching(lookup as CFDictionary, &result)
            }
        }
        guard status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 else {
            throw VaultError.keychain(status)
        }
        let key = SymmetricKey(data: bytes)
        cached = key
        return key
    }
}

private enum VaultError: LocalizedError {
    case invalidPath, keychain(OSStatus), authentication

    var errorDescription: String? {
        switch self {
        case .invalidPath: return L("暗号化したデータの保存先を確認してください。")
        case .keychain(let status): return L("キーチェーンで暗号鍵を使用できません（%@）。", String(status))
        case .authentication: return L("暗号化したデータを検証できません。鍵またはファイルを確認してください。")
        }
    }
}
