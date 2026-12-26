import Darwin
import Foundation
import GrainZig
import ImageIO

package struct FolderChanges: Sendable {
    package let additions: [URL]
    package let possibleMoves: [Photo]
    package let offline: [URL]
    package let settling: Bool
}

package actor FolderDiscovery {
    private struct Content: Hashable {
        let format, digest: String
    }

    private let excluded: [String]?
    private var previous = [URL: FileStamp]()
    private var hashes = [FileStamp: String]()
    private var reviewed = Set<URL>()

    package init(excluding: URL? = nil) {
        excluded = excluding?.standardizedFileURL.pathComponents
    }

    struct Directory: Equatable, Sendable {
        let identity: FileStamp.Identity
        let volume: String?
    }

    static func identity(_ url: URL) throws -> Directory {
        let handle = try FolderDiscovery.openLocal(url, directory: true)
        defer { try? handle.close() }
        var info = stat()
        // A remounted drive can reuse the device number. Read fresh volume
        // metadata each time, bypassing any values cached by the browser.
        let fresh = URL(fileURLWithPath: url.path, isDirectory: true)
        let values = try fresh.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey])
        guard fstat(handle.fileDescriptor, &info) == 0, values.volumeIsLocal == true else {
            throw Failure("Choose an available local folder.")
        }
        return Directory(identity: FileStamp.Identity(device: info.st_dev, inode: info.st_ino),
                         volume: values.volumeUUIDString)
    }

    // Darwin's no-follow flag covers every component, including directories
    // replaced with links since enumeration. Expand the system aliases only.
    static func openLocal(_ url: URL, directory: Bool = false) throws -> FileHandle {
        let path = url.path
        let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        let fd = open(physical, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { throw Failure("Cannot open \(url.lastPathComponent) directly.") }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    // Background discovery can still show files from available roots. A
    // recovery review must reject an incomplete walk before claiming uniqueness.
    static func walk(_ roots: [URL], excluding excluded: [String]?, visit: (URL) throws -> Void) throws -> [URL] {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser.standardizedFileURL.path
        var visited = Set<String>(), offline = [URL]()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        for root in roots {
            try Task.checkCancellation()
            let folder = root.standardizedFileURL
            guard visited.insert(folder.path).inserted else { continue }
            guard root.isFileURL, folder.path != "/", folder.path.caseInsensitiveCompare(home) != .orderedSame,
                  excluded.map({ !folder.pathComponents.starts(with: $0) }) ?? true,
                  let handle = try? Self.openLocal(folder, directory: true) else {
                offline.append(root)
                continue
            }
            defer { try? handle.close() }
            var incomplete = false
            guard let entries = manager.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                  errorHandler: { _, _ in incomplete = true; return true }) else {
                offline.append(root)
                continue
            }
            for case let entry as URL in entries {
                try Task.checkCancellation()
                // DirectoryEnumerator never follows symlink entries. Calling
                // skipDescendants on a leaf can skip the next real directory.
                guard let values = try? entry.resourceValues(forKeys: keys) else { incomplete = true; continue }
                if values.isSymbolicLink == true { continue }
                // Directory enumeration can expand /var and /tmp through /private.
                // Match the same standardised paths used by ordinary imports.
                let file = entry.standardizedFileURL
                if values.isDirectory == true {
                    if file.path.caseInsensitiveCompare(home) == .orderedSame || file.pathComponents == excluded ||
                        !visited.insert(file.path).inserted {
                        entries.skipDescendants()
                    }
                    continue
                }
                guard values.isRegularFile == true, Imaging.extensions.contains(file.pathExtension.lowercased()) else { continue }
                try visit(file)
            }
            if incomplete { offline.append(root) }
        }
        return offline
    }

    package func scan(roots: [URL], photos: [Photo]) throws -> FolderChanges {
        try Task.checkCancellation()
        var known = Set<String>(), formats = Set<String>()
        var masters = [Content: [Photo]]()
        for photo in photos {
            try Task.checkCancellation()
            known.insert(photo.url.standardizedFileURL.path)
            guard photo.virtualCopy == nil else { continue }
            formats.insert(photo.format)
            masters[Content(format: photo.format, digest: photo.digest), default: []].append(photo)
        }

        var next = [URL: FileStamp]()
        var candidates = [(url: URL, stamp: FileStamp, compare: Bool)]()
        var settling = false
        let offline = try Self.walk(roots, excluding: excluded) { file in
            // Skip extra metadata reads for registered originals.
            let registered = known.contains(file.path)
            let stamp = registered ? nil : (try? FileStamp(file))
            let action = sg_discovery_file(registered, stamp?.placeholder ?? false, stamp?.size == 0,
                                           previous[file] == stamp, formats.contains(file.pathExtension.uppercased()))
            guard action != SG_DISCOVERY_SKIP, let stamp else { return }
            next[file] = stamp
            if action == SG_DISCOVERY_SETTLE { settling = true; return }
            candidates.append((file, stamp, action == SG_DISCOVERY_COMPARE))
        }

        // Retain only hashes used in this pass. No hash is needed for an
        // existing path, or for a format absent from the catalogue.
        var verified = [FileStamp: String]()
        func digest(_ url: URL, _ stamp: FileStamp) throws -> String {
            if let cached = verified[stamp] ?? hashes[stamp] {
                verified[stamp] = cached
                return cached
            }
            let value = try stamp.verifiedDigest(url)
            verified[stamp] = value
            return value
        }
        var moves = Set<URL>()
        var additions = [URL]()
        for (url, stamp, compare) in candidates.sorted(by: { $0.url.path < $1.url.path }) {
            try Task.checkCancellation()
            var possible = false, uncertain = false
            if compare {
                do {
                    let key = Content(format: url.pathExtension.uppercased(), digest: try digest(url, stamp))
                    for photo in masters[key] ?? [] {
                        try Task.checkCancellation()
                        let original = try FileStamp(photo.url)
                        var same = false
                        if let original, !original.placeholder { same = try digest(photo.url, original) == photo.digest }
                        switch sg_discovery_source(original == nil, original?.placeholder == true, same) {
                        case SG_DISCOVERY_MOVE: moves.insert(photo.url); possible = true
                        case SG_DISCOVERY_SKIP: uncertain = true
                        default: break
                        }
                    }
                } catch {
                    try Task.checkCancellation()
                    if (try? FileStamp(url)) != stamp { settling = true; next[url] = nil }
                    uncertain = true
                }
            }
            if !possible && !uncertain { additions.append(url) }
        }
        try Task.checkCancellation()
        previous = next
        hashes = verified
        reviewed = Set(additions)
        return FolderChanges(additions: additions,
                             possibleMoves: photos.filter { $0.virtualCopy == nil && moves.contains($0.url) },
                             offline: offline, settling: settling)
    }

    package func validateAddition(_ url: URL) throws {
        try Task.checkCancellation()
        let changed = Failure("File changed or is incomplete. Scan the folder again.")
        guard reviewed.contains(url), let stamp = previous[url], !stamp.placeholder,
              try FileStamp(url) == stamp else { throw changed }
        let handle = try Self.openLocal(url)
        defer { try? handle.close() }
        if ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
            // ImageIO can report a truncated JPEG as complete. Require an
            // end marker after the last scan, allowing appended metadata.
            guard let data = try handle.readToEnd(),
                  let scan = data.range(of: Data([0xff, 0xda]), options: .backwards),
                  data.range(of: Data([0xff, 0xd9]), in: scan.upperBound..<data.endIndex) != nil,
                  let image = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetStatus(image) == .statusComplete,
                  CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete else { throw changed }
        }
        try Task.checkCancellation()
        guard try FileStamp(url) == stamp else { throw changed }
    }
}
