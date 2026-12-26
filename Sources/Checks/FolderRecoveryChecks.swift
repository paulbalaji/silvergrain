import CryptoKit
import Foundation
import Grain
import SQLite3

extension Checks {
    @MainActor static func folderRecoveryChecks(_ sample: Photo, root: URL) async throws {
        let files = FileManager.default
        let folder = root.appending(path: "Recovery")
        let search = folder.appending(path: "Archive")
        let nested = search.appending(path: "Nested")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let project = folder.appending(path: "Session.silvergrain")
        let db = try Catalogue.project(project, cache: folder, create: true)
        let viewer = Imaging(previews: db.previews)

        // The scan verifies bytes, never decodes the stand-ins or requires a RAW codec.
        guard let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any]
        else { throw Failure("Invalid recovery fixture") }
        func record(_ path: String, _ byte: UInt8) throws -> Photo {
            var row = fields
            row["url"] = folder.appending(path: path).absoluteString
            row["digest"] = SHA256.hash(data: Data([byte])).map { String(format: "%02x", $0) }.joined()
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: row))
        }
        @discardableResult func candidate(_ name: String, _ byte: UInt8) throws -> URL {
            let url = nested.appending(path: name)
            try Data([byte]).write(to: url)
            return url.standardizedFileURL.resolvingSymlinksInPath()
        }
        var master = try record("original.dng", 1)
        master.albums = ["Press"]
        master.rating = 5
        var version = master
        version.virtualCopy = "proof"
        version.edits.exposure = -1
        let second = try record("second.jpg", 2)
        let online = try record("online.jpg", 3)
        let multiple = try record("multiple.jpg", 4)
        let missing = try record("missing.jpg", 5)
        let claimed = try record("claimed.jpg", 6)
        let occupant = try record("Archive/Nested/occupied.jpg", 6)
        let twin = try record("first.jpg", 7), sibling = try record("sibling.jpg", 7)
        let unreadable = try record("directory.jpg", 8)
        let unselected = try record("unselected.jpg", 9)
        let rows = [master, unselected, second, version, online, multiple, missing, claimed, occupant, twin, sibling, unreadable]
        try db.save(rows)
        try Data([3]).write(to: online.url)
        try files.createDirectory(at: unreadable.url, withIntermediateDirectories: false)
        let renamed = try candidate("renamed.DNG", 1)
        let moved = try candidate("moved.jpg", 2)
        let a = try candidate("a.jpg", 4), b = try candidate("b.jpg", 4)
        try candidate("missing.jpg", 0)
        try candidate("wrong-format.dng", 5)
        try candidate("occupied.jpg", 6)
        let shared = try candidate("shared.jpg", 7)
        try candidate("unselected.jpg", 9)

        let selected = [version, master, second, online, multiple, missing, claimed, twin, sibling, unreadable]
        let scan = try await FolderRecovery.scan(selected, in: search, catalogue: rows, viewer: viewer)
        let safe = scan.filter { $0.status == .matched }
        try expect(scan.count == 9 && safe.map(\.photo.id) == [version.id, second.id] &&
                   safe.map(\.candidates) == [[renamed], [moved]],
                   "nested recovery keeps the first selected version and matches renamed originals once")
        try expect(scan[2].status == .online && scan[3].status == .ambiguous && Set(scan[3].candidates) == [a, b] &&
                   scan[4].status == .missing && scan[5].status == .occupied && scan[5].candidates == [occupant.url] &&
                   scan[8].status == .unreadable, "scan separates online, ambiguous, wrong bytes or format, occupied and unreadable")
        try expect(scan[6...7].allSatisfy { $0.status == .ambiguous && $0.candidates == [shared] },
                   "two originals competing for identical bytes cannot share one destination")
        try await expectError("mixed unsafe recovery requests are refused") { _ = try await db.relinkInWorkspace(scan) }
        try Data([0]).write(to: moved)
        try await expectError("confirm rechecks the last file after a stale scan") { _ = try await db.relinkInWorkspace(safe) }
        try Data([2]).write(to: moved)
        try Data([2]).write(to: second.url)
        try await expectError("a source back online after the scan blocks the batch") {
            _ = try await db.relinkInWorkspace(safe)
        }
        try files.removeItem(at: second.url)
        // The main queue runs in order: the swap waits there until the files are verified, ahead of the commit.
        // On a stalled Mac it may land during verification, where the digest refuses it.
        let swapped = Task { @MainActor in _ = try await db.relinkInWorkspace(safe) }
        let swap = Task { @MainActor in
            usleep(500_000)
            try Data([9]).write(to: moved, options: .atomic)
        }
        try await swap.value
        do {
            try await swapped.value
            throw Failure("A swapped file was linked")
        } catch let error as Failure where error.localizedDescription.contains("changed during verification") ||
                    error.localizedDescription.contains("does not match the original") {}
        try Data([2]).write(to: moved)
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await db.relinkInWorkspace(safe)
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled folder recovery succeeded")
        } catch is CancellationError {}
        try expect(try db.load().map(\.id) == rows.map(\.id), "scan, refusal and cancellation leave every row in place")
        try await checkRecoveryRollback(safe, rows: rows, folder: folder)

        // The proposal predates this change. Commit must use current catalogue metadata.
        version.flag = .pick
        version.photographer = "Test"
        TimeCorrection.shift(seconds: 60).apply(to: &version)
        try db.save([version])
        let families = try await db.relinkInWorkspace(safe)
        try expect(families.count == 2 && families[master.url]?.map(\.url) == [renamed, renamed] &&
                   families[second.url]?.map(\.url) == [moved], "commit returns complete families keyed by previous source")
        let saved = try Catalogue.project(project, cache: folder).load()
        var expected = rows.map(\.url)
        expected[0] = renamed
        expected[2] = moved
        expected[3] = renamed
        try expect(saved.map(\.url) == expected && saved.map(\.digest) == rows.map(\.digest) &&
                   saved.map(\.virtualCopy) == rows.map(\.virtualCopy) && saved.map(\.edits) == rows.map(\.edits) &&
                   saved[0].albums == ["Press"] && saved[0].rating == 5 && saved[3].flag == .pick &&
                   saved[3].photographer == "Test" && saved[3].displayCapture == version.displayCapture,
                   "reopened recovery preserves order, unselected paths, versions and edits made after scanning")
    }

    // Fail after two successful UPDATEs, regardless of which family is written first.
    @MainActor private static func checkRecoveryRollback(_ matches: [FolderMatch], rows: [Photo], folder: URL) async throws {
        let project = folder.appending(path: "Rollback.silvergrain")
        try Catalogue.project(project, cache: folder, create: true).save(rows)
        let sql = """
        CREATE TABLE writes (path TEXT);
        CREATE TRIGGER fail_third AFTER UPDATE OF path ON photos BEGIN
            INSERT INTO writes VALUES (NEW.path);
            SELECT RAISE(ABORT, 'injected failure') WHERE (SELECT COUNT(*) FROM writes) = 3;
        END;
        """
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(project.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure("Cannot install recovery trigger") }
        let db = try Catalogue.project(project, cache: folder)
        do {
            _ = try await db.relinkInWorkspace(matches)
            throw Failure("Injected update failure was ignored")
        } catch let error as Failure where error.localizedDescription.contains("injected failure") {}
        try expect(try db.load().map(\.id) == rows.map(\.id), "late SQLite failure rolls back every recovery family")
    }
}
