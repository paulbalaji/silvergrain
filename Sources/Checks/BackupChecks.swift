import Foundation
import Grain
import SQLite3

extension Checks {
    @MainActor static func backupChecks(root: URL) async throws {
        let manager = FileManager.default
        let folder = root.appending(path: "BackupChecks")
        let originals = folder.appending(path: "Originals")
        let cache = folder.appending(path: "Fresh previews")
        try manager.createDirectory(at: originals, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let library = try Catalogue(at: folder.appending(path: "Default"))
        let source = originals.appending(path: "frame.jpg")
        try fixture(at: source, stripes: true)
        var master = try await Imaging(previews: library.previews).ingest(source)
        master.albums = ["Project", "Selects"]
        master.rating = 5
        master.flag = .pick
        master.edits.exposure = 0.75
        master.photographer = "Test"
        TimeCorrection.shift(seconds: 60).apply(to: &master)
        var copy = master
        copy.virtualCopy = "proof"
        copy.albums = ["Proofs"]
        copy.edits.exposure = -0.5
        let filters = [SavedFilter(name: "Top", credit: "Test", stars: 5, exact: true)]
        let tracked = [folder.appending(path: "Offline café", directoryHint: .isDirectory), originals]
        try expect(try library.trackedFolders().isEmpty, "new catalogues start without tracked folders")
        try library.saveTrackedFolders(tracked)
        try await expectError("tracking rejects non-file URLs") {
            try library.saveTrackedFolders([URL(string: "https://example.invalid/photos")!])
        }
        try expect(try Catalogue(at: folder.appending(path: "Default")).trackedFolders() == tracked,
                   "tracked folders preserve order and offline paths on reopen")
        try library.save([master, copy])
        try library.saveFilters(filters)
        try manager.removeItem(at: source)

        // Fail after the first row has been written, before the transaction commits.
        var newer = master, invalid = copy
        newer.rating = 1
        invalid.edits.exposure = .nan
        try await expectError("interrupted multi-photo save rolls back") { try library.save([newer, invalid]) }
        let snapshot = folder.appending(path: "Default.silvergrain")
        try await library.backup(to: snapshot)
        try library.save([newer])
        try library.saveFilters([])
        try library.saveTrackedFolders([])
        let project = try Catalogue.project(snapshot, cache: cache)
        try expect(try project.trackedFolders() == tracked && library.trackedFolders().isEmpty,
                   "clearing tracked folders leaves the default catalogue backup unchanged")
        try expect(try project.load().first?.rating == 5 && project.savedFilters() == filters,
                   "default backup opens independently and contains only committed changes")

        let backup = folder.appending(path: "Backup.silvergrain")
        try await project.backup(to: backup)
        try project.saveTrackedFolders([originals])
        try project.save([newer])
        let bytes = try Data(contentsOf: backup)
        let restored = folder.appending(path: "Recovered.silvergrain")
        try await Catalogue.restore(from: backup, to: restored)
        let recovered = try Catalogue.project(restored, cache: cache)
        try expect(try recovered.trackedFolders() == tracked &&
                   Catalogue.project(snapshot, cache: cache).trackedFolders() == [originals],
                   "restored folder roots are independent of the live project")
        let photos = try recovered.load()
        try expect(photos.map(\.id) == [master.id, copy.id] && photos.map(\.edits) == [master.edits, copy.edits]
                   && photos.map(\.albums) == [master.albums, copy.albums] && photos.allSatisfy {
                       $0.url == master.url && $0.digest == master.digest && $0.flag == .pick && $0.rating == 5
                           && $0.photographer == master.photographer && $0.displayCapture == master.displayCapture
                   }, "project restore recovers offline versions, metadata, collections and edits")
        try expect(try recovered.savedFilters() == filters && project.load().first?.rating == 1,
                   "restored filters and edits remain independent of the live project")
        try recovered.save([newer])
        try expect(try Data(contentsOf: backup) == bytes && manager.contentsOfDirectory(atPath: originals.path).isEmpty,
                   "editing the restored project leaves the backup intact without writing originals or sidecars")

        try await expectError("backup refuses existing destination") { try await project.backup(to: backup) }
        try await expectError("restore refuses existing destination") {
            try await Catalogue.restore(from: snapshot, to: backup)
        }
        try expect(try Data(contentsOf: backup) == bytes, "collisions preserve the existing backup")
        let target = folder.appending(path: "New.silvergrain")
        let wal = URL(fileURLWithPath: target.path + "-wal")
        let sentinel = Data("unrelated".utf8)
        try sentinel.write(to: wal)
        try await expectError("restore refuses an orphaned destination WAL") {
            try await Catalogue.restore(from: backup, to: target)
        }
        try expect(try !manager.fileExists(atPath: target.path) && Data(contentsOf: wal) == sentinel,
                   "rejected restore leaves the orphaned WAL intact")
        try manager.removeItem(at: wal)
        let before = Set(try manager.contentsOfDirectory(atPath: folder.path))
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await project.backup(to: target)
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled backup was published.")
        } catch is CancellationError {}
        try expect(try Set(manager.contentsOfDirectory(atPath: folder.path)) == before,
                   "cancelled backup publishes no file or temporary catalogue")

        let damaged = folder.appending(path: "Damaged.silvergrain")
        try bytes.prefix(bytes.count / 2).write(to: damaged)
        try await expectError("restore rejects truncated database") {
            try await Catalogue.restore(from: damaged, to: target)
        }
        for (problem, sql) in [("unrelated application ID", "PRAGMA application_id = 123"),
                               ("mismatched photo identity", "UPDATE photos SET path = path || '-other'"),
                               ("incomplete photo record", "UPDATE photos SET record = '{}'"),
                               ("malformed filter JSON", "UPDATE saved_filters SET record = 'broken'"),
                               ("malformed roots", "UPDATE catalogue_metadata SET record = '{}' WHERE key='tracked_folders'"),
                               ("remote root", "UPDATE catalogue_metadata SET record = '[\"file://server/share\"]' WHERE key='tracked_folders'")] {
            try bytes.write(to: damaged)
            try modifyBackup(damaged, sql)
            let original = try Data(contentsOf: damaged)
            try await expectError("restore rejects \(problem)") {
                try await Catalogue.restore(from: damaged, to: target)
            }
            try expect(try !manager.fileExists(atPath: target.path) && Data(contentsOf: damaged) == original,
                       "failed restore leaves source untouched and destination vacant")
        }

        let old = folder.appending(path: "Older.silvergrain")
        try bytes.write(to: old)
        try modifyBackup(old, "DROP TABLE saved_filters; DROP TABLE catalogue_metadata")
        let legacy = try Data(contentsOf: old)
        try await Catalogue.restore(from: old, to: target)
        let migrated = try Catalogue.project(target, cache: cache)
        try expect(try migrated.load().map(\.edits) == [master.edits, copy.edits] &&
                   migrated.savedFilters().isEmpty && migrated.trackedFolders().isEmpty && Data(contentsOf: old) == legacy,
                   "restore adds missing settings only in the new destination")
        try migrated.saveTrackedFolders(tracked)
        try expect(try Catalogue.project(target, cache: cache).trackedFolders() == tracked,
                   "a restored older project can save tracked folders")
        try expect(try Catalogue.project(old, cache: cache).trackedFolders().isEmpty,
                   "an older project can also open directly without tracked folders")
    }

    // Construct legacy and structurally valid but unreadable databases from scratch copies.
    private static func modifyBackup(_ file: URL, _ sql: String) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw Failure("Cannot construct catalogue recovery fixture.")
        }
    }
}
