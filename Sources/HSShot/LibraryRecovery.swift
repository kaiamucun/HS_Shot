import Foundation
import ImageIO
import Darwin

/// The previous catalog and its latest changes keep both generations of metadata
/// without storing duplicate capture files or rewriting two full catalog copies here.
struct LibraryBackup: Codable {
    let previous: [CaptureItem]
    let changed: [CaptureItem]
    let deletedFiles: Set<String>
    let supersededFiles: Set<String>

    init(previous: [CaptureItem], next: [CaptureItem], prior: LibraryBackup?) {
        self.previous = previous
        let priorItems = Set(previous)
        changed = next.filter { !priorItems.contains($0) }
        let nextIDs = Set(next.map(\.id))
        let nextFiles = Set(next.map(\.filename))
        let retired = previous.filter { !nextFiles.contains($0.filename) }
        // Keep exclusions even after physical cleanup. Later merging an old
        // partial backup must not resurrect a deleted capture or draft generation.
        deletedFiles = (prior?.deletedFiles ?? [])
            .union(retired.filter { !nextIDs.contains($0.id) }.map(\.filename)).subtracting(nextFiles)
        supersededFiles = (prior?.supersededFiles ?? [])
            .union(retired.filter { nextIDs.contains($0.id) }.map(\.filename)).subtracting(nextFiles)
    }

    var excluded: Set<String> { deletedFiles.union(supersededFiles) }

    var latest: [CaptureItem] {
        let replaced = Set(changed.map(\.id))
        let excluded = self.excluded
        return changed + previous.filter { !replaced.contains($0.id) && !excluded.contains($0.filename) }
    }
}

struct LibraryRecovery {
    let root: URL
    // A media-only rescan must not turn a sharing original into a normal preview.
    func protectionMarker(_ item: CaptureItem) -> URL {
        root.appendingPathComponent(".protected-" + item.filename)
    }
    var backupURL: URL { root.appendingPathComponent("library-backup.json") }

    var pendingURL: URL { root.appendingPathComponent("library-backup.pending") }

    func promotePending() throws {
        guard rename(pendingURL.path, backupURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func existing(_ items: [CaptureItem]) throws -> [CaptureItem] {
        var ids = Set<UUID>()
        var names = Set<String>()
        return try items.filter { item in
            guard URL(fileURLWithPath: item.filename).lastPathComponent == item.filename,
                  !ids.contains(item.id), !names.contains(item.filename),
                  try regularFile(root.appendingPathComponent(item.filename)) != nil else { return false }
            ids.insert(item.id)
            names.insert(item.filename)
            return true
        }.map { item in
            guard item.isProtectedSource == nil,
                  FileManager.default.fileExists(atPath: protectionMarker(item).path) else { return item }
            var protected = item
            protected.isProtectedSource = true
            return protected
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Explicitly indexed entries take precedence. Unindexed recovery is restricted
    /// to our own UUID media at the root, so previews, caches and symlinks are skipped.
    func supplement(_ items: [CaptureItem], backup: LibraryBackup?) throws -> (items: [CaptureItem], rebuiltPreviews: Int) {
        let excluded = backup?.excluded ?? []
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])
        let fileNames = Set(files.map(\.lastPathComponent))
        var regenerated: [URL] = []
        for file in files where file.lastPathComponent.hasSuffix(".hsedit.json") {
            let stem = file.deletingPathExtension().deletingPathExtension()
            let image = stem.appendingPathExtension("png")
            guard UUID(uuidString: stem.lastPathComponent) != nil,
                  !fileNames.contains(image.lastPathComponent), !excluded.contains(image.lastPathComponent),
                  let bytes = try regularFile(file)?.fileSize, bytes <= EditorProject.maximumFileBytes else { continue }
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard let project = try? JSONDecoder().decode(EditorProject.self, from: data),
                  let png = try? project.recoveredPreviewPNG() else { continue }
            try png.write(to: image, options: .atomic)
            regenerated.append(image)
        }

        var result = items
        var ids = Set(items.map(\.id))
        var names = Set(items.map(\.filename))
        for item in try existing(backup?.latest ?? []) where !ids.contains(item.id) && !names.contains(item.filename) {
            result.append(item)
            ids.insert(item.id)
            names.insert(item.filename)
        }
        for url in files + regenerated where !names.contains(url.lastPathComponent) && !excluded.contains(url.lastPathComponent) {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  !ids.contains(id), let item = try mediaItem(id: id, at: url) else { continue }
            result.append(item)
            ids.insert(id)
        }
        return (result.sorted { $0.createdAt > $1.createdAt }, regenerated.count)
    }

    private func regularFile(_ url: URL) throws -> URLResourceValues? {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey])
            return values.isRegularFile == true && values.isSymbolicLink != true ? values : nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func mediaItem(id: UUID, at url: URL) throws -> CaptureItem? {
        let ext = url.pathExtension
        guard ["png", "mp4", "mov", "m4v"].contains(ext),
              let media = try regularFile(url), let bytes = media.fileSize, bytes > 0 else { return nil }
        let kind: MediaKind = ext == "png" ? .image : .video
        let createdAt = media.creationDate ?? .distantPast
        if kind == .video {
            return CaptureItem(id: id, title: L("復元した録画"), filename: url.lastPathComponent, kind: .video,
                               createdAt: createdAt, width: 0, height: 0, byteCount: Int64(bytes), isFavorite: false)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let project = url.deletingPathExtension().appendingPathExtension("hsedit.json")
        let sidecar = try regularFile(project)
        var item = CaptureItem(id: id, title: L("復元した画像"), filename: url.lastPathComponent, kind: .image,
                               createdAt: createdAt, width: width, height: height,
                               byteCount: Int64(bytes) + Int64(sidecar?.fileSize ?? 0), isFavorite: false)
        if let sidecar {
            // Preserve editability even for an unreadable or newer project. Its editor
            // will surface the existing recovery error instead of flattening its layers.
            struct Header: Decodable { let schemaVersion: Int; let sourceTitle: String? }
            var header: Header?
            if let size = sidecar.fileSize, size <= EditorProject.maximumFileBytes {
                let data = try Data(contentsOf: project, options: .mappedIfSafe)
                header = try? JSONDecoder().decode(Header.self, from: data)
            }
            item.editableProjectVersion = header?.schemaVersion ?? EditorProject.currentSchemaVersion
            // Without an index there is no reliable completion marker. Recover the
            // editable pixels as a draft so the user can review and complete them.
            item.isDraft = true
            item.title = L("%@ — 編集中", header?.sourceTitle ?? L("復元した画像"))
        }
        if FileManager.default.fileExists(atPath: protectionMarker(item).path) { item.isProtectedSource = true }
        return item
    }
}
