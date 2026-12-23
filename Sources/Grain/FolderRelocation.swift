import Darwin
import Foundation
import GrainZig

// A review is scoped to one explicit watch. Nested watches have their own
// identity even if their photos are included in this search.
package struct FolderRelocation: Sendable {
    package let source, destination: URL
    package let matches: [FolderMatch]
    package let folderCount: Int
    private struct Directory: Equatable, Sendable {
        let identity: FileStamp.Identity
        let volume: String?
    }
    private let directory: Directory

    private static func identity(_ url: URL) throws -> Directory {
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

    package static func scan(from root: URL, to folder: URL, catalogue: [Photo],
                             viewer: Imaging) async throws -> FolderRelocation {
        try Task.checkCancellation()
        let target = folder.standardizedFileURL.resolvingSymlinksInPath()
        let cache = viewer.previews.standardizedFileURL.resolvingSymlinksInPath()
        guard root.isFileURL, folder.isFileURL, target.path != root.path, target.path != "/",
              target.path.caseInsensitiveCompare(URL.homeDirectory.path) != .orderedSame,
              !target.pathComponents.starts(with: cache.pathComponents) else {
            throw Failure("Choose a different local photo folder.")
        }
        let directory = try identity(target)
        let path = root.path
        let originals = try catalogue.filter {
            try Task.checkCancellation()
            return sg_folder_contains(path, $0.url.path)
        }
        let candidates = originals.isEmpty ? [] : try await viewer.files(in: [target]).filter {
            try Task.checkCancellation()
            return sg_folder_contains(target.path, $0.path) && !sg_folder_contains(cache.path, $0.path)
        }
        let matches = try await FolderRecovery.scan(originals, candidates: candidates, catalogue: catalogue)
        let review = FolderRelocation(source: root, destination: target, matches: matches,
                                      folderCount: Set(matches.map { $0.photo.url.deletingLastPathComponent() }).count,
                                      directory: directory)
        try review.checkDestination()
        return review
    }

    func checkDestination() throws {
        guard try Self.identity(destination) == directory else {
            throw Failure("The destination folder changed. Search again.")
        }
    }

    func updatedFolders(_ folders: [URL]) throws -> [URL] {
        guard let index = folders.firstIndex(of: source), folders.lastIndex(of: source) == index else {
            throw Failure("The tracked folder changed. Search again.")
        }
        var updated = folders
        if folders.contains(where: { $0.path == destination.path }) { updated.remove(at: index) }
        else { updated[index] = destination }
        return updated
    }

    func requests(for selected: [FolderMatch]) throws -> [(Photo, URL)] {
        guard !selected.isEmpty || matches.isEmpty else { throw Failure("Select an original to reconnect.") }
        let verified = Dictionary(uniqueKeysWithValues: matches.filter(\.canReconnect).map { ($0.photo.url, $0) })
        return try selected.map { selection in
            guard let match = verified[selection.photo.url], selection.canReconnect,
                  selection.candidates == match.candidates, let file = match.candidates.first else {
                throw Failure("Select only verified matches from this search.")
            }
            return (match.photo, file)
        }
    }
}
