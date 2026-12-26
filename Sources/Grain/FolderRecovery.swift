import Foundation
import GrainZig

package struct FolderMatch: Sendable {
    package enum Status: Sendable, Equatable {
        case online, matched, ambiguous, missing, occupied, unreadable
    }

    package let photo: Photo
    package let candidates: [URL]
    package let status: Status
    package var canReconnect: Bool { status == .matched && candidates.count == 1 }
}

package enum FolderRecovery {
    private struct Content: Hashable {
        let digest, format: String
    }

    // Keep the original review scope, but never let the background monitor's
    // earlier view of the disk decide which files are unique now.
    package static func reviewMoves(_ selection: [Photo], roots: [URL], catalogue: [Photo],
                                    viewer: Imaging) async throws -> [FolderMatch] {
        try Task.checkCancellation()
        guard !roots.isEmpty else { throw Failure("No folders are being tracked.") }
        let formats = Set(selection.map(\.format))
        let excluded = viewer.previews.standardizedFileURL.pathComponents
        func directories() throws -> [FolderDiscovery.Directory] {
            try roots.map { root in
                try Task.checkCancellation()
                do { return try FolderDiscovery.identity(root) }
                catch { throw Failure("Cannot read \(root.lastPathComponent). Reconnect the folder and click Check Again.") }
            }
        }
        func snapshot() throws -> [URL: FileStamp] {
            var files = [URL: FileStamp]()
            let incomplete = try FolderDiscovery.walk(roots, excluding: excluded) { url in
                guard formats.contains(url.pathExtension.uppercased()) else { return }
                guard let stamp = try FileStamp(url), !stamp.placeholder else {
                    throw Failure("Make \(url.lastPathComponent) available locally and click Check Again.")
                }
                if stamp.size > 0 { files[url] = stamp }
            }
            if let folder = incomplete.first {
                throw Failure("Cannot check all of \(folder.lastPathComponent). Check access and click Check Again.")
            }
            return files
        }

        let volumes = try directories()
        let files = try snapshot()
        // A registered path cannot be offered. Check it for matching content
        // if the catalogue expects that digest or it could duplicate a free
        // candidate. Avoid rereading an entire shoot of unrelated RAW files.
        let requested = Set(selection.map(\.digest))
        var registered = [String: String]()
        for photo in catalogue { registered[photo.url.path] = photo.digest }
        let sizes = Set(files.compactMap { registered[$0.key.path] == nil ? $0.value.size : nil })
        let candidates = files.compactMap { url, stamp -> URL? in
            if let digest = registered[url.path], !requested.contains(digest), !sizes.contains(stamp.size) { return nil }
            return url
        }.sorted { $0.path < $1.path }
        let matches = try await scan(selection, candidates: candidates, catalogue: catalogue)
        // An added duplicate or a removed drive during hashing invalidates
        // the whole review. A retry will start with a fresh snapshot.
        guard try snapshot() == files, try directories() == volumes else {
            throw Failure("Tracked folders changed during verification. Click Check Again.")
        }
        try Task.checkCancellation()
        return matches
    }

    // Nonisolated async work stays off the workspace actor. Cache hashes only
    // within this scan, including originals found again in the search folder.
    package static func scan(_ selection: [Photo], in folder: URL, catalogue: [Photo],
                             viewer: Imaging) async throws -> [FolderMatch] {
        try await scan(selection, catalogue: catalogue) {
            guard folder.isFileURL, try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            else { throw Failure("Choose a folder to search.") }
            return try await viewer.files(in: [folder])
        }
    }

    package static func scan(_ selection: [Photo], candidates: [URL], catalogue: [Photo]) async throws -> [FolderMatch] {
        try await scan(selection, catalogue: catalogue) { candidates }
    }

    private static func scan(_ selection: [Photo], catalogue: [Photo],
                             files: @Sendable () async throws -> [URL]) async throws -> [FolderMatch] {
        try Task.checkCancellation()
        var hashes = [FileStamp: String]()
        func digest(_ url: URL, _ stamp: FileStamp) throws -> String {
            if let hash = hashes[stamp] { return hash }
            let hash = try stamp.verifiedDigest(url)
            hashes[stamp] = hash
            return hash
        }

        var seen = Set<URL>()
        var photos = [Photo]()
        var sources = [sg_recovery_source]()
        var indices = [Content: Int]()
        var wanted = Set<Content>()
        var formats = Set<String>()
        for photo in selection {
            try Task.checkCancellation()
            guard seen.insert(photo.url).inserted else { continue }
            let key = Content(digest: photo.digest, format: photo.format)
            let index = indices[key] ?? indices.count
            indices[key] = index
            var source = sg_recovery_source()
            source.group = index
            do {
                if let stamp = try FileStamp(photo.url) {
                    source.online = try digest(photo.url, stamp) == photo.digest
                }
                if !source.online {
                    wanted.insert(key)
                    formats.insert(photo.format)
                }
            } catch {
                try Task.checkCancellation()
                source.unreadable = true
            }
            photos.append(photo)
            sources.append(source)
        }

        var groups = Array(repeating: sg_recovery_group(), count: indices.count)
        var candidates = Array(repeating: [URL](), count: indices.count)
        if !wanted.isEmpty {
            var paths = [String: Int]()
            var folded = Set<String>()
            var owners = [FileStamp.Identity: Int]()
            for url in try await files() {
                try Task.checkCancellation()
                let format = url.pathExtension.uppercased()
                guard formats.contains(format) else { continue }
                // A partial search cannot establish uniqueness.
                guard let stamp = try FileStamp(url) else { throw Failure("The folder changed during the scan.") }
                if stamp.placeholder { continue }
                let key = Content(digest: try digest(url, stamp), format: format)
                guard wanted.contains(key), let index = indices[key] else { continue }
                candidates[index].append(url)
                groups[index].candidates += 1
                paths[url.path] = index
                folded.insert(url.path.lowercased())
                owners[stamp.identity] = index
            }

            // Check every catalogue path without probing unrelated volumes.
            // On case-sensitive disks similar spellings can be distinct files.
            for photo in catalogue {
                try Task.checkCancellation()
                let path = photo.url.path
                if let index = paths[path] {
                    groups[index].occupied = true
                } else if folded.contains(path.lowercased()), let stamp = try FileStamp(photo.url), let index = owners[stamp.identity] {
                    groups[index].occupied = true
                }
            }
        }

        try Task.checkCancellation()
        let count = sources.count, groupCount = groups.count
        guard sg_recovery_plan(&sources, count, &groups, groupCount) else { throw Failure("Could not match the originals. Search again.") }
        return try zip(photos, sources).map { photo, source in
            try Task.checkCancellation()
            let status: FolderMatch.Status = switch source.status {
            case SG_RECOVERY_ONLINE: .online
            case SG_RECOVERY_MATCHED: .matched
            case SG_RECOVERY_AMBIGUOUS: .ambiguous
            case SG_RECOVERY_MISSING: .missing
            case SG_RECOVERY_OCCUPIED: .occupied
            default: .unreadable
            }
            let files = source.online || source.unreadable ? [] : candidates[source.group]
            return FolderMatch(photo: photo, candidates: files, status: status)
        }
    }
}
