import Darwin
import Foundation

// A large batch may take seconds to hash. Check both ends again after the
// last hash, so replacing an early file invalidates the whole proposal.
struct FileStamp: Hashable, Codable {
    struct Identity: Hashable, Codable {
        let device: dev_t
        let inode: ino_t
    }
    let identity: Identity
    let size: off_t
    let seconds, nanos, changeSeconds, changeNanos: Int
    let placeholder: Bool

    func verifiedDigest(_ url: URL) throws -> String {
        guard !placeholder else { throw Failure("The file is not available locally.") }
        let handle = try FolderDiscovery.openLocal(url)
        defer { try? handle.close() }
        let digest = try Imaging.digest(handle)
        guard try FileStamp(url) == self else { throw Failure("A file changed during verification. Search again.") }
        return digest
    }

    init?(_ url: URL) throws {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw Failure("Cannot check \(url.lastPathComponent).")
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure("Expected a regular file.") }
        identity = Identity(device: info.st_dev, inode: info.st_ino)
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        changeSeconds = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
        placeholder = info.st_flags & UInt32(SF_DATALESS) != 0
    }
}

struct VerifiedMove: Sendable {
    let photo: Photo
    let destination: URL
    private let before: FileStamp?
    private let after: FileStamp

    static func verify(_ requests: [(Photo, URL)], requireDirect: Bool = false) throws -> [VerifiedMove] {
        guard !requests.isEmpty else { throw Failure("Select an original to reconnect.") }
        var sources = Set<URL>(), destinations = Set<FileStamp.Identity>()
        var moves = [VerifiedMove]()
        for (photo, file) in requests {
            try Task.checkCancellation()
            let url = file.standardizedFileURL.resolvingSymlinksInPath()
            guard url.isFileURL, !requireDirect || file == url, url != photo.url, url.pathExtension.uppercased() == photo.format,
                  let after = try FileStamp(url), try after.verifiedDigest(url) == photo.digest else {
                throw Failure("The chosen file does not match the original.")
            }
            guard sources.insert(photo.url).inserted, destinations.insert(after.identity).inserted else {
                throw Failure("Each original needs a different file.")
            }
            let before = try FileStamp(photo.url)
            if let before, try before.verifiedDigest(photo.url) == photo.digest {
                throw Failure("The original is already available.")
            }
            moves.append(VerifiedMove(photo: photo, destination: url, before: before, after: after))
        }
        for move in moves { try move.checkUnchanged() }
        return moves
    }

    func checkUnchanged() throws {
        try Task.checkCancellation()
        guard try FileStamp(photo.url) == before, try FileStamp(destination) == after else {
            throw Failure("A file changed during verification. Search again.")
        }
    }
}
