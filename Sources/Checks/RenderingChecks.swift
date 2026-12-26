import CoreGraphics
import Foundation
import Grain
import SQLite3

extension Checks {
    @MainActor static func renderingChecks(root: URL) async throws {
        let folder = root.appending(path: "Rendering")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await existingCatalogueChecks(folder)
        try await updateChecks(folder)
        try await decoderChecks(folder)
        try profileKeyChecks()
    }

    // A project exactly as builds before versions wrote it: two columns and no
    // version in the record.
    @MainActor private static func existingCatalogueChecks(_ folder: URL) async throws {
        let cache = folder.appending(path: "Existing")
        let source = folder.appending(path: "existing.dng")
        try syntheticDNG(model: "RICOH GR III", at: source)
        let file = folder.appending(path: "Existing.silvergrain")
        let digest = try await Imaging(previews: folder).ingest(source).digest
        func record(_ copy: String, _ edits: String) -> String {
            """
            {"url":"\(source.absoluteString)","digest":"\(digest)","width":768,"height":512,"camera":"RICOH GR III",\
            "lens":"","capture":"","settings":"","tags":[],"focus":1,"correctable":false,"requiresLensWarp":false,\(copy)\
            "flag":"pick","rating":3,"photographer":"","albums":["Set"],"edits":{"exposure":0.7,"contrast":1.1,\
            "saturation":0.9,"warmth":250,"crop":"1:1","centerX":0.5,"centerY":0.5,"turns":1,"lens":true\(edits)}}
            """
        }
        let master = record("", ""), proof = record("\"virtualCopy\":\"proof\",", ",\"tint\":12")
        let copyID = "version:5:proof:\(source.path)"
        try run(file, """
            PRAGMA application_id=1397183054;
            CREATE TABLE photos(path TEXT PRIMARY KEY, record TEXT NOT NULL);
            INSERT INTO photos VALUES('\(source.path)','\(master)'),('\(copyID)','\(proof)');
            """)

        let library = try Catalogue.project(file, cache: cache)
        let photos = try library.load()
        try expect(photos.map(\.id) == [source.path, copyID] && photos.allSatisfy { $0.renderingVersion == 1 && $0.rendering == nil },
                   "photos and virtual copies in an existing catalogue use the first version")
        let stored = try text(file, "SELECT group_concat(record, '|') FROM (SELECT record FROM photos ORDER BY rowid)")
        try expect(stored == master + "|" + proof, "opening an existing catalogue rewrites no photo")

        // Only the preview an older build left is available offline.
        let offline = folder.appending(path: "existing-offline.dng")
        try FileManager.default.moveItem(at: source, to: offline)
        let legacy = library.previews.appending(path: "\(digest)-1.jpg")
        try fixture(at: legacy, stripes: true)
        let before = try Data(contentsOf: legacy)
        for edge in [640, 2048] {
            let old = try await Imaging(previews: library.previews).load(photos[0], edge: edge)
            try expect(old.notice == .outdated, "a preview from an unknown macOS is marked at \(edge)")
        }
        try FileManager.default.moveItem(at: offline, to: source)
        let fresh = try await Imaging(previews: library.previews).load(photos[0], edge: 640)
        try expect(try fresh.notice == nil && Data(contentsOf: legacy) == before, "reconnecting draws a new preview and keeps the old file")
    }

    @MainActor private static func updateChecks(_ folder: URL) async throws {
        let cache = folder.appending(path: "Update")
        let file = folder.appending(path: "Update.silvergrain")
        let source = folder.appending(path: "update.dng")
        try syntheticDNG(model: "RICOH GR III", at: source)
        let library = try Catalogue.project(file, cache: cache, create: true)
        let previews = library.previews
        let engine = Imaging(previews: previews)
        var photo = try await engine.ingest(source)
        try expect(photo.rendering?.version == Rendering.current, "import records the current version")
        photo.edits.exposure = 0.8
        photo.edits.crop = .square
        var proof = photo
        proof.virtualCopy = "proof"
        proof.edits.exposure = -0.4
        let first = try await exported(photo, engine, folder)
        let shown = try await engine.preview(photo, edge: 2048)
        try await engine.keepPreview(photo)

        var updated = photo
        updated.updateRendering(to: 2)
        updated.updateRendering(to: 1)
        updated.edits.exposure = 2
        try library.save([updated, proof])
        let reopened = try Catalogue.project(file, cache: cache).load()
        try expect(reopened.map(\.renderingVersion) == [2, 1] && reopened[0].edits == updated.edits &&
                   reopened[0].rendering?.earlier.map(\.edits) == [photo.edits] && reopened[1].edits == proof.edits,
                   "an updated photo reopens with its old edits and leaves its virtual copy alone")

        // An older build decodes the record without the version and writes it back.
        try run(file, "UPDATE photos SET record=json_set(json_remove(record,'$.rendering'),'$.rating',4,'$.edits.contrast',1.3)")
        let returned = try Catalogue.project(file, cache: cache).load()
        try expect(returned.map(\.renderingVersion) == [2, 1] && returned.allSatisfy { $0.rating == 4 && $0.edits.contrast == 1.3 } &&
                   returned[0].rendering?.earlier.map(\.edits) == [photo.edits],
                   "a save from an older build keeps the version, old edits and its own changes")

        var restored = reopened[0]
        restored.restoreEarlierRendering()
        let again = try await exported(restored, engine, folder)
        try expect(restored.renderingVersion == 1 && restored.edits == photo.edits && again == first,
                   "restored edits export the same bytes")

        // This build has no second renderer, so it must not guess.
        for original in [false, true] {
            try await expectError("an unknown version never borrows another's preview, Before \(original)") {
                _ = try await engine.load(reopened[0], edge: 640, original: original)
            }
        }
        try await refusesExport(reopened[0], engine, folder, "This photo was edited in a newer Silvergrain. Update the app to edit or export it.")

        // Apple's decoder is gone. The kept preview has the edits, the copy never had one.
        let later = Imaging(previews: previews, drawable: [2])
        let kept = try await later.load(photo, edge: 2048)
        try expect(kept.notice == .saved && kept.image.width == shown.width && kept.image.height == shown.height && close(kept.image, shown),
                   "old edits keep their last preview after their renderer is deleted")
        let plain = try await later.load(proof, edge: 2048)
        try expect(plain.notice == .unedited && plain.image.width != shown.width, "a preview without the edits says so")
        try expect(later.cachedPreview(photo, edge: 2048) == nil, "saved previews never become current frames")
        try await refusesExport(photo, later, folder, "This photo uses an older process version that Silvergrain can no longer draw.")
        try await expectError("Auto refuses pixels it cannot draw") { _ = try await later.meter(photo) }

        // Frames in memory follow the version too.
        let both = Imaging(previews: previews, drawable: [1, 2])
        _ = try await both.preview(photo, edge: 640)
        var moved = photo
        moved.updateRendering(to: 2)
        try expect(both.cachedPreview(photo, edge: 640) != nil && both.cachedPreview(moved, edge: 640) == nil,
                   "a frame from one version is never reused for another")
    }

    @MainActor private static func decoderChecks(_ folder: URL) async throws {
        let manager = FileManager.default
        let cache = folder.appending(path: "Decoder")
        try manager.createDirectory(at: cache, withIntermediateDirectories: false)
        let source = folder.appending(path: "decoder.dng"), away = folder.appending(path: "away.dng")
        try syntheticDNG(model: "RICOH GR III", at: source)
        let photo = try await Imaging(previews: cache, rawDecoder: "26A1").ingest(source)
        let old = cache.appending(path: previewFile(photo, "1", decoder: "26A1"))
        // Mark the old picture, so reuse is visible in the pixels.
        try fixture(at: old, stripes: true)
        let bytes = try Data(contentsOf: old)

        try manager.moveItem(at: source, to: away)
        let updated = Imaging(previews: cache, rawDecoder: "26B2")
        let same = try await Imaging(previews: cache, rawDecoder: "26A1").load(photo, edge: 640)
        let stale = try await updated.load(photo, edge: 640)
        try expect(same.notice == nil && stale.notice == .outdated && close(same.image, stale.image) &&
                   updated.cachedPreview(photo, edge: 640) == nil,
                   "after a macOS update an offline original shows its older preview, marked")
        var next = photo
        next.updateRendering(to: 2)
        let crossed = try await Imaging(previews: cache, rawDecoder: "26A1", drawable: [1, 2]).load(next, edge: 640)
        try expect(crossed.notice == .outdated, "another version's preview is always marked")
        try await expectError("an earlier version never borrows a newer preview") {
            try manager.moveItem(at: old, to: cache.appending(path: previewFile(next, "1", decoder: "26A1")))
            defer { try? manager.moveItem(at: cache.appending(path: previewFile(next, "1", decoder: "26A1")), to: old) }
            _ = try await updated.load(photo, edge: 640)
        }
        try await expectError("an update needs a current preview to keep") { try await updated.keepPreview(photo) }
        var edited = photo
        edited.edits.exposure = 0.8
        try await expectError("an update never keeps an offline approximation of a RAW edit") {
            try await Imaging(previews: cache, rawDecoder: "26A1").keepPreview(edited)
        }

        // Another file at the same path must not hide the photo's own picture.
        try fixture(at: source, stripes: false)
        let replaced = try await updated.load(photo, edge: 640)
        try expect(replaced.notice == .outdated && close(replaced.image, stale.image), "a changed original still shows its older preview, marked")
        try manager.removeItem(at: source)

        try manager.moveItem(at: away, to: source)
        let fresh = try await updated.load(photo, edge: 640)
        try expect(try fresh.notice == nil && !close(fresh.image, stale.image) && Data(contentsOf: old) == bytes &&
                   manager.fileExists(atPath: cache.appending(path: previewFile(photo, "1", decoder: "26B2")).path),
                   "a reconnected original is drawn again and the older preview stays on disk")
    }

    private static func profileKeyChecks() throws {
        func key(_ contents: [Data?], version: Int = 1, name: String = "Adobe Color") -> PreviewKey {
            PreviewKey(digest: "d", version: version, decoder: "26A1", profile: ProfileIdentity(name: name, contents: contents), picture: "1")
        }
        let a = Data("ab".utf8), b = Data("c".utf8)
        let keys = [key([a, b]), key([Data("a".utf8), Data("bc".utf8)]), key([a]), key([a, b], version: 2),
                    key([a, b], name: "Adobe Monochrome"),
                    PreviewKey(digest: "d", version: 1, decoder: "26B2", profile: ProfileIdentity(name: "Adobe Color", contents: [a, b]), picture: "1"),
                    PreviewKey(digest: "d", version: 1, decoder: "26A1", picture: "1")]
        try expect(Set(keys.compactMap(\.file)).count == keys.count && key([a, b]).file == keys[0].file,
                   "profile contents, version, decoder and picture each change the preview file")
        let missing = key([a, nil])
        try expect(missing.file == nil && missing.version(ofOlder: keys[0].file!) == 1 &&
                   missing.version(ofOlder: keys[4].file!) == nil && missing.version(ofOlder: keys[6].file!) == nil &&
                   missing.version(ofOlder: "d-1.jpg") == nil,
                   "a missing profile only finds older previews of the same profile")
    }

    private static func exported(_ photo: Photo, _ engine: Imaging, _ folder: URL) async throws -> Data {
        var options = ExportOptions()
        options.prefix = UUID().uuidString
        let report = try await engine.deliver(options.plan([photo])[0], folder: folder, options: options)
        guard let file = report.written.first else { throw Failure(report.failed.joined()) }
        return try Data(contentsOf: file)
    }

    private static func refusesExport(_ photo: Photo, _ engine: Imaging, _ folder: URL, _ reason: String) async throws {
        var options = ExportOptions()
        options.prefix = "refused"
        let report = try await engine.deliver(options.plan([photo])[0], folder: folder, options: options)
        try expect(report.written.isEmpty && report.failed == ["refused-0001.jpg · \(reason)"], "export refuses: \(reason)")
    }

    // Kept previews are JPEGs, so compare within compression error.
    private static func close(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        func pixels(_ image: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes {
                CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                          bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return bytes
        }
        let sum = zip(pixels(a), pixels(b)).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(sum) < 3 * Double(a.width * a.height * 3)
    }

    private static func run(_ file: URL, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw Failure(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func text(_ file: URL, _ sql: String) throws -> String {
        var db: OpaquePointer?, row: OpaquePointer?
        defer { sqlite3_finalize(row); sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_prepare_v2(db, sql, -1, &row, nil) == SQLITE_OK,
              sqlite3_step(row) == SQLITE_ROW, let text = sqlite3_column_text(row, 0) else { throw Failure("Cannot read the catalogue.") }
        return String(cString: text)
    }
}
