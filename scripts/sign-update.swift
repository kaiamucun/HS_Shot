import CryptoKit
import Foundation
import Security

// Only the release maintainer needs this key. Never export private key bytes to the shell.
typealias SigningKey = Curve25519.Signing.PrivateKey

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func signingKey(create: Bool) throws -> SigningKey {
    let id: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "jp.huntersite.hsshot.update-signing",
        kSecAttrAccount as String: "ed25519-v1"
    ]
    var query = id
    query[kSecReturnData as String] = true
    var item: CFTypeRef?
    let result = SecItemCopyMatching(query as CFDictionary, &item)
    if result == errSecSuccess, let data = item as? Data {
        return try SigningKey(rawRepresentation: data)
    }
    guard result == errSecItemNotFound, create else {
        fail("Cannot access the Waco release key in this Keychain (\(result)).")
    }
    let key = SigningKey()
    var record = id
    record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    record[kSecValueData as String] = key.rawRepresentation
    let added = SecItemAdd(record as CFDictionary, nil)
    guard added == errSecSuccess else { fail("Cannot store release key (\(added)).") }
    return key
}

func sign(_ archive: URL) throws {
    let plist = archive.deletingLastPathComponent().appendingPathComponent("Waco.app/Contents/Info.plist")
    let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
    let key = try signingKey(create: false)
    guard info?["WacoUpdatePublicKey"] as? String == key.publicKey.rawRepresentation.base64EncodedString(),
          let version = info?["CFBundleShortVersionString"] as? String,
          archive.lastPathComponent == "Waco-\(version).zip" else {
        fail("Release key or version does not match the built Waco.app.")
    }
    let checksum = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
    let manifest = try Data(contentsOf: archive.appendingPathExtension("sha256"))
    guard manifest == Data("\(checksum)  \(archive.lastPathComponent)\n".utf8) else { fail("Invalid checksum file.") }
    let signature = try key.signature(for: manifest)
    let output = archive.appendingPathExtension("sig")
    try signature.write(to: output, options: .atomic)
    guard key.publicKey.isValidSignature(try Data(contentsOf: output), for: manifest) else { fail("Invalid signature.") }
    print("Verified Ed25519 signature: \(output.lastPathComponent)")
}

guard CommandLine.arguments.count == 2 else { fail("Usage: swift scripts/sign-update.swift --create-key | dist/Waco-X.Y.Z.zip") }
do {
    if CommandLine.arguments[1] == "--create-key" {
        print(try signingKey(create: true).publicKey.rawRepresentation.base64EncodedString())
    } else {
        try sign(URL(fileURLWithPath: CommandLine.arguments[1]))
    }
} catch { fail(error.localizedDescription) }
