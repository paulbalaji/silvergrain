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
        guard sg_recovery_plan(&sources, count, &groups, groupCount) else { throw Failure("Invalid recovery scan.") }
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
