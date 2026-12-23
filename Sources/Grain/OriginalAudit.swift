import CryptoKit
import Foundation
import GrainZig

package enum OriginalIssue: Sendable, Equatable {
    case offline, changed, unreadable
}

// This disposable index never authorizes a relink or export. Those operations
// still verify the chosen bytes independently of the displayed status.
package actor OriginalAudit {
    // A different volume can inherit the old device number after a remount.
    private struct CacheKey: Codable, Hashable {
        let stamp: FileStamp
        let volume: String
    }

    private let file: URL
    private var known: [CacheKey: String]?

    package init(cache: URL, project: URL? = nil) {
        let digest = SHA256.hash(data: Data((project?.path ?? "").utf8))
        let key = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        file = cache.appending(path: "Originals-\(key).json")
    }

    package func scan(_ photos: [Photo], verifyAll: Bool = false,
                      preliminary: (@MainActor @Sendable ([URL: OriginalIssue]) -> Void)? = nil) async throws -> [URL: OriginalIssue] {
        try Task.checkCancellation()
        if known == nil {
            known = (try? JSONDecoder().decode([CacheKey: String].self, from: Data(contentsOf: file))) ?? [:]
        }
        var seen = Set<URL>(), results = [URL: OriginalIssue]()
        var verified = [CacheKey: String]()
        var pending = [(URL, CacheKey, String)]()
        var volumes = [dev_t: String]()
        for photo in photos {
            try Task.checkCancellation()
            let url = photo.url
            guard seen.insert(url).inserted else { continue }
            do {
                guard let stamp = try FileStamp(url) else { results[url] = .offline; continue }
                let device = stamp.identity.device
                if !stamp.placeholder && volumes[device] == nil {
                    let fresh = URL(fileURLWithPath: url.path, isDirectory: false)
                    volumes[device] = (try? fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? ""
                }
                let key = CacheKey(stamp: stamp, volume: volumes[device] ?? "")
                let previous = key.volume.isEmpty ? nil : known?[key]
                switch sg_check_original(stamp.placeholder, verifyAll, previous != nil, previous == photo.digest) {
                case SG_ORIGINAL_OFFLINE: results[url] = .offline
                case SG_ORIGINAL_HASH: pending.append((url, key, photo.digest))
                case SG_ORIGINAL_AVAILABLE: verified[key] = previous
                case SG_ORIGINAL_CHANGED:
                    verified[key] = previous
                    results[url] = .changed
                default: preconditionFailure("Unknown original action")
                }
            } catch { results[url] = .unreadable }
        }
        // Missing paths should be visible before a cold library finishes hashing.
        if !pending.isEmpty, let preliminary { await preliminary(results) }
        for (url, key, expected) in pending {
            try Task.checkCancellation()
            do {
                let actual = try verified[key] ?? Imaging.digest(url)
                guard try FileStamp(url) == key.stamp else { results[url] = .unreadable; continue }
                verified[key] = actual
                if actual != expected { results[url] = .changed }
            } catch {
                try Task.checkCancellation()
                results[url] = FileManager.default.fileExists(atPath: url.path) ? .unreadable : .offline
            }
        }
        try Task.checkCancellation()
        if known != verified {
            known = verified
            try? JSONEncoder().encode(verified).write(to: file, options: .atomic)
        }
        return results
    }
}
