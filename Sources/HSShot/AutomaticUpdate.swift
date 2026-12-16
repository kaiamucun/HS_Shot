import Foundation

/// The archive is private to this launch. Only the already installed helper runs at quit.
struct StagedUpdate {
    let install: () throws -> Void
    let discard: () -> Void
}

struct AutomaticUpdateTarget {
    private let app: URL
    private let identity: String
    private let version: String
    private let publicKey: Data

    init?(bundle: Bundle = .main) {
        let files = FileManager.default
        let app = bundle.bundleURL
        let destination = app.deletingLastPathComponent()
        guard bundle.bundleIdentifier == "jp.huntersite.hsshot",
              app.lastPathComponent == "Waco.app",
              ["/Applications", files.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path].contains(destination.path),
              app.resolvingSymlinksInPath().path == app.path,
              files.isWritableFile(atPath: destination.path),
              files.isExecutableFile(atPath: app.appendingPathComponent("Contents/Resources/install.sh").path),
              let identity = Self.identity(of: app),
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let key = bundle.object(forInfoDictionaryKey: "WacoUpdatePublicKey") as? String,
              let publicKey = Data(base64Encoded: key), publicKey.count == 32 else { return nil }
        self.app = app
        self.identity = identity
        self.version = version
        self.publicKey = publicKey
    }

    private static func identity(of url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }

    func stage(_ release: SoftwareUpdateRelease, using service: SoftwareUpdateService) async throws -> StagedUpdate {
        let (archive, digest) = try await service.downloadAutomaticUpdate(release, publicKey: publicKey)
        return StagedUpdate(install: {
            guard Self.identity(of: app) == identity else { throw UpdateInstallError.installerUnavailable }
            try Self.launch(app: app, identity: identity, version: version, archive: archive, digest: digest)
        }, discard: {
            try? FileManager.default.removeItem(at: archive.deletingLastPathComponent())
        })
    }

    // Keep the expected digest outside the download directory. The installer checks it
    // again on a private copy, after the old process exits and before extraction.
    static func launch(app: URL, identity: String, version: String, archive: URL, digest: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", """
            /bin/zsh -f "$1" --zip "$2" --destination "$3" --after-exit "$4" "$5" "$6" "$7"
            result=$?
            /bin/unlink "$2"
            /bin/unlink "$2.sha256"
            /bin/rmdir "${2:h}"
            exit "$result"
            """, "waco-update", app.appendingPathComponent("Contents/Resources/install.sh").path,
            archive.path, app.deletingLastPathComponent().path, String(getpid()), digest, version, identity]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
