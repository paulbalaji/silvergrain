import CryptoKit
import Foundation
import Grain
import SQLite3

extension Checks {
    @MainActor static func relocationChecks(_ sample: Photo, root: URL) async throws {
        let files = FileManager.default
        let folder = root.appending(path: "Relocation")
        func directory(_ path: String) -> URL {
            folder.appending(path: path, directoryHint: .isDirectory).standardizedFileURL
        }
        let source = directory("First/Shoot"), child = directory("First/Shoot/Night")
        let sibling = directory("First/Shootout"), other = directory("Second/Shoot")
        let target = directory("Archive/Renamed"), nested = directory("Archive/Renamed/Evening")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let project = folder.appending(path: "Studio.silvergrain")
        let db = try Catalogue.project(project, cache: folder, create: true)
        let viewer = Imaging(previews: db.previews)
        let tracked = [other, source, child]
        try db.saveTrackedFolders(tracked)

        // The two offline volumes have the same shoot and file names.
        guard let template = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any]
        else { throw Failure("Invalid relocation fixture") }
        func record(_ parent: URL, _ name: String, _ byte: UInt8) throws -> Photo {
            var fields = template
            fields["url"] = parent.appending(path: name).absoluteString
            fields["digest"] = SHA256.hash(data: Data([byte])).map { String(format: "%02x", $0) }.joined()
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        var master = try record(source, "day.dng", 1)
        master.rating = 5
        master.albums = ["Press"]
        var proof = master
        proof.virtualCopy = "proof"
        proof.rating = 3
        proof.edits.exposure = -1
        let night = try record(child, "night.dng", 2)
        let unchecked = try record(source, "skip.dng", 3)
        let ambiguous = try record(child, "two.dng", 4)
        let occupied = try record(child, "claimed.dng", 5)
        let owner = try record(target, "owner.dng", 5)
        let missing = try record(source, "missing.dng", 6)
        let similar = try record(sibling, "day.dng", 1)
        let unrelated = try record(other, "day.dng", 1)
        let rows = [master, proof, night, unchecked, ambiguous, occupied, owner, missing, similar, unrelated]
        try db.save(rows)

        let dayFile = target.appending(path: "renamed.dng"), nightFile = nested.appending(path: "night.dng")
        let originals: [URL: UInt8] = [
            dayFile: 1, nightFile: 2, target.appending(path: "skip.dng"): 3, owner.url: 5,
            target.appending(path: "one.dng"): 4, nested.appending(path: "two.dng"): 4,
            target.appending(path: "day.dng"): 90, target.appending(path: "missing.dng"): 91
        ]
        for (url, byte) in originals { try Data([byte]).write(to: url) }
        let review = try await FolderRelocation.scan(from: source, to: target, catalogue: rows, viewer: viewer)
        let eligible = review.matches.filter(\.canReconnect)
        let chosen = eligible.filter { $0.photo.url != unchecked.url }
        try expect(review.source.path == source.path && review.destination.path == target.path &&
                   review.folderCount == 2 && review.matches.count == 6 &&
                   Set(eligible.map(\.photo.url)) == [master.url, night.url, unchecked.url],
                   "relocation includes nested families once and excludes similar names on both volumes")
        try expect(review.matches.contains { $0.photo.url == missing.url && $0.status == .missing } &&
                   review.matches.contains { $0.photo.url == occupied.url && $0.status == .occupied } &&
                   review.matches.contains { $0.photo.url == ambiguous.url && $0.status == .ambiguous },
                   "a reused filename, occupied destination and duplicate candidates remain unresolved")

        try await expectError("a populated root requires checked matches") {
            _ = try await db.relocateFolder(review, selected: [])
        }
        try await expectError("a mixed selection cannot force unresolved files into the new location") {
            _ = try await db.relocateFolder(review, selected: review.matches)
        }
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await db.relocateFolder(review, selected: chosen)
        }
        do {
            _ = try await cancelled.value
            throw Failure("Cancelled relocation switched folders")
        } catch is CancellationError {}
        try Data([0]).write(to: nightFile)
        try await expectError("a replaced nested file invalidates relocation") {
            _ = try await db.relocateFolder(review, selected: chosen)
        }
        try expect(try Data(contentsOf: nightFile) == Data([0]), "rejected relocation leaves replacement bytes intact")
        try Data([2]).write(to: nightFile)
        let detached = directory("Detached")
        try files.moveItem(at: target, to: detached)
        try await expectError("a disconnected destination blocks relocation") {
            _ = try await db.relocateFolder(review, selected: chosen)
        }
        try files.copyItem(at: detached, to: target)
        try await expectError("a replacement folder with identical files requires a new review") {
            _ = try await db.relocateFolder(review, selected: chosen)
        }
        try files.removeItem(at: target)
        try files.moveItem(at: detached, to: target)
        let alias = directory("Alias")
        try files.moveItem(at: nested, to: alias)
        try files.createSymbolicLink(at: nested, withDestinationURL: alias)
        try await expectError("a nested link cannot redirect a reviewed file outside the new folder") {
            _ = try await db.relocateFolder(review, selected: chosen)
        }
        try files.removeItem(at: nested)
        try files.moveItem(at: alias, to: nested)
        try expect(try db.trackedFolders() == tracked && db.load().map(\.id) == rows.map(\.id),
                   "cancelled and rejected relocations keep every original and watched root")
        try db.saveTrackedFolders([other, child])
        try await expectError("a stale review cannot revive an untracked root") {
            _ = try await db.relocateFolder(review, selected: chosen)
        }
        try expect(try db.trackedFolders() == [other, child] && db.load().map(\.id) == rows.map(\.id),
                   "stale watch rejection preserves newer project state")
        try db.saveTrackedFolders(tracked)

        // Force a real failure writing the watch, even though all photo checks pass.
        let refreshed = try await FolderRelocation.scan(from: source, to: target, catalogue: rows, viewer: viewer)
        let confirmed = refreshed.matches.filter { $0.canReconnect && $0.photo.url != unchecked.url }
        let blocked = folder.appending(path: "Blocked.silvergrain")
        try await db.backup(to: blocked)
        try blockWatchUpdate(blocked)
        let rollback = try Catalogue.project(blocked, cache: folder)
        do {
            _ = try await rollback.relocateFolder(refreshed, selected: confirmed)
            throw Failure("Injected watch failure was ignored")
        } catch let error as Failure where error.localizedDescription.contains("blocked watch") {}
        try expect(try rollback.trackedFolders() == tracked && rollback.load().map(\.id) == rows.map(\.id),
                   "watch write failure rolls back master, proof and nested photo together")

        let result = try await db.relocateFolder(refreshed, selected: confirmed)
        let expectedRoots = [other, target, child].map(\.path)
        try expect(result.folders.map(\.path) == expectedRoots && result.families.count == 2 &&
                   result.families[master.url]?.map(\.url) == [dayFile, dayFile] &&
                   result.families[night.url]?.map(\.url) == [nightFile],
                   "only the chosen watch and checked families move, preserving the overlapping child watch")
        let snapshot = folder.appending(path: "Backup.silvergrain")
        let restored = folder.appending(path: "Restored.silvergrain")
        try await db.backup(to: snapshot)
        try await Catalogue.restore(from: snapshot, to: restored)
        let arrival = nested.appending(path: "later.dng")
        try Data([92]).write(to: arrival)
        for file in [project, restored] {
            let reopened = try Catalogue.project(file, cache: folder)
            let saved = try reopened.load()
            let roots = try reopened.trackedFolders()
            let expected = [dayFile, dayFile, nightFile] + rows.dropFirst(3).map(\.url)
            try expect(roots.map(\.path) == expectedRoots && saved.map(\.url) == expected &&
                       saved.map(\.virtualCopy) == rows.map(\.virtualCopy) && saved.map(\.edits) == rows.map(\.edits) &&
                       saved.map(\.rating) == rows.map(\.rating) && saved.map(\.albums) == rows.map(\.albums),
                       "reopened \(file.lastPathComponent) preserves unchecked paths, ratings and virtual edits")
            let discovery = FolderDiscovery()
            _ = try await discovery.scan(roots: roots, photos: saved)
            let changes = try await discovery.scan(roots: roots, photos: saved)
            try expect(changes.additions.contains(arrival) && !changes.additions.contains(nightFile),
                       "discovery follows the relocated root in \(file.lastPathComponent)")
        }
        try expect(try originals.allSatisfy { try Data(contentsOf: $0.key) == Data([$0.value]) } &&
                   !files.fileExists(atPath: source.path), "relocation never moves, rewrites or recreates source files")

        let empty = directory("Removed")
        try db.saveTrackedFolders([target, empty])
        let blank = try await FolderRelocation.scan(from: empty, to: target, catalogue: db.load(), viewer: viewer)
        let late = try record(empty, "late.dng", 7)
        try db.save([late])
        try await expectError("new originals invalidate an empty folder review") {
            _ = try await db.relocateFolder(blank, selected: [])
        }
        try db.saveTrackedFolders([target, directory("Vacant")])
        let vacant = try await FolderRelocation.scan(from: directory("Vacant"), to: target,
                                                      catalogue: db.load(), viewer: viewer)
        let merged = try await db.relocateFolder(vacant, selected: [])
        try expect(try db.trackedFolders().count == 1 && blank.matches.isEmpty && merged.families.isEmpty &&
                   merged.folders.map(\.path) == [target.path], "empty roots switch without duplicating an existing watch")
    }

    private static func blockWatchUpdate(_ file: URL) throws {
        let sql = """
        CREATE TRIGGER block_watch BEFORE UPDATE ON catalogue_metadata WHEN OLD.key = 'tracked_folders'
        BEGIN SELECT RAISE(ABORT, 'blocked watch'); END;
        """
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure("Cannot install watch trigger") }
    }
}
