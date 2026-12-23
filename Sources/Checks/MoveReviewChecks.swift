import CryptoKit
import Foundation
import Grain

extension Checks {
    @MainActor static func moveReviewChecks(_ sample: Photo, root: URL) async throws {
        let files = FileManager.default
        let folder = root.appending(path: "MoveReview")
        let cameraA = folder.appending(path: "A")
        let nested = cameraA.appending(path: "Day")
        let cameraB = folder.appending(path: "B")
        for dir in [nested, cameraB] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? files.removeItem(at: folder) }
        let db = try Catalogue(at: folder)
        let viewer = Imaging(previews: db.previews)
        let roots = [cameraA, nested, cameraB]

        guard let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any]
        else { throw Failure("Invalid move review fixture") }
        func record(_ url: URL, byte: UInt8) throws -> Photo {
            var row = fields
            row["url"] = url.absoluteString
            row["digest"] = SHA256.hash(data: Data([byte])).map { String(format: "%02x", $0) }.joined()
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: row))
        }
        let photos = try (0..<6).map { try record(folder.appending(path: "Old/\($0).dng"), byte: UInt8($0)) }
        let targets = try photos.indices.map { i in
            let url = (i < 3 ? nested : cameraB).appending(path: "frame-\(i % 3).dng")
            try Data([UInt8(i)]).write(to: url)
            return url.standardizedFileURL.resolvingSymlinksInPath()
        }
        let outside = try record(folder.appending(path: "Old/other.dng"), byte: 6)
        try db.save(photos + [outside])
        @MainActor func refresh() async throws -> [FolderMatch] {
            try await FolderRecovery.reviewMoves(photos, roots: roots, catalogue: db.load(), viewer: viewer)
        }

        var choices = MoveChoices()
        let initial = try await refresh()
        var checked = choices.update(initial, checked: [])
        try expect(checked == Set(photos.map(\.url)) && initial.map(\.candidates) == targets.map { [$0] },
                   "six verified moves start checked once across overlapping camera folders")
        checked.remove(photos[0].url)
        try files.removeItem(at: targets[5])
        try Data([6]).write(to: cameraA.appending(path: "unrelated.dng"))
        let five = try await refresh()
        checked = choices.update(five, checked: checked)
        try expect(five.map(\.photo.id) == photos.map(\.id) && five.filter(\.canReconnect).count == 5 &&
                   five[5].status == .missing && checked == Set(photos[1...4].map(\.url)),
                   "retry retains six originals, finds five and preserves a manual deselection")

        let renamed = nested.appending(path: "renamed.dng").standardizedFileURL
        try files.moveItem(at: targets[1], to: renamed)
        let duplicate = cameraB.appending(path: "duplicate.dng").standardizedFileURL
        try files.copyItem(at: targets[2], to: duplicate)
        let owner = try record(targets[3], byte: 3)
        try db.save([owner])
        try Data([5]).write(to: targets[5])
        let changed = try await refresh()
        checked = choices.update(changed, checked: checked)
        try expect(changed.count == 6 && changed[1].candidates == [renamed] && changed[1].canReconnect &&
                   changed[2].status == .ambiguous && Set(changed[2].candidates) == [targets[2], duplicate] &&
                   changed[3].status == .occupied && changed[5].canReconnect && checked == [photos[4].url],
                   "renamed, ambiguous, claimed and returning candidates require fresh review")

        // Losing B would otherwise make the duplicate in A appear unique.
        let detached = folder.appending(path: "Detached")
        try files.moveItem(at: cameraB, to: detached)
        try await expectError("a disconnected root cannot establish a unique match") { _ = try await refresh() }
        try files.moveItem(at: detached, to: cameraB)
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await refresh()
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled move review published matches")
        } catch is CancellationError { print("PASS cancellation stops move review") }
        let retried = try await refresh()
        checked = choices.update(retried, checked: checked)
        try expect(checked == [photos[4].url], "a successful retry preserves choices across a failed or stopped scan")

        // Keep both paths identical but change the requested content identity.
        let replacement = try record(photos[4].url, byte: 7)
        try Data([7]).write(to: targets[4])
        let revised = try await FolderRecovery.reviewMoves([replacement], roots: roots, catalogue: [replacement], viewer: viewer)
        var changedIdentity = choices
        try expect(revised.first?.canReconnect == true && changedIdentity.update(revised, checked: checked).isEmpty,
                   "changed digest invalidates a checked proposal even at the same two paths")
        try Data([4]).write(to: targets[4])

        // The photographer explicitly checks the returning proposal too.
        checked.insert(photos[5].url)
        let selected = retried.filter { checked.contains($0.photo.url) }
        try Data([99]).write(to: targets[5])
        try await expectError("confirmation rechecks bytes after the last successful review") {
            _ = try await db.relinkInWorkspace(selected)
        }
        let before = photos + [outside, owner]
        try expect(try db.load().map(\.id) == before.map(\.id) && Data(contentsOf: targets[5]) == Data([99]),
                   "failed confirmation leaves earlier checked links and replaced files untouched")
        try Data([5]).write(to: targets[5])
        let redirected = folder.appending(path: "Redirected.dng")
        try files.moveItem(at: targets[5], to: redirected)
        try files.createSymbolicLink(at: targets[5], withDestinationURL: redirected)
        try await expectError("an identical file behind a new symlink is not the reviewed destination") {
            _ = try await db.relinkInWorkspace(selected)
        }
        try files.removeItem(at: targets[5])
        try files.moveItem(at: redirected, to: targets[5])
        let accepted = try await db.relinkInWorkspace(selected)
        var expected = before.map(\.url)
        expected[4] = targets[4]
        expected[5] = targets[5]
        try expect(try db.load().map(\.url) == expected && accepted.count == 2,
                   "only the two explicitly confirmed originals reconnect")
    }
}
