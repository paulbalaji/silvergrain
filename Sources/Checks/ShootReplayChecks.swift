import CoreGraphics
import Foundation
import Grain
import ImageIO
import UniformTypeIdentifiers

extension Checks {
    // Freshly generated JPEG charts exercise the delivery pipeline. The .dng
    // and .cr3 names test selection and exact file copying, not camera decoding.
    private static func shootFrame(_ url: URL, seed: Int, serial: String?, captured: String?) throws {
        guard let context = CGContext(data: nil, width: 32 + seed, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure("Cannot generate shoot chart.") }
        context.setFillColor(gray: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let image = context.makeImage() else { throw Failure("Missing shoot pixels.") }
        var exif = [CFString: Any]()
        exif[kCGImagePropertyExifBodySerialNumber] = serial
        exif[kCGImagePropertyExifDateTimeOriginal] = captured
        let place: [CFString: Any] = [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
                                      kCGImagePropertyGPSLongitude: 0.1, kCGImagePropertyGPSLongitudeRef: "W"]
        var metadata: [CFString: Any] = [kCGImagePropertyExifDictionary: exif, kCGImagePropertyGPSDictionary: place]
        if serial != nil || captured != nil { metadata[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFModel: "Studio X"] }
        CGImageDestinationAddImage(target, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw Failure("Cannot encode shoot chart.") }
    }

    private static func shootClock(_ photos: inout [Photo]) throws {
        var body = MetadataFilter()
        body.select(.body, value: .text("Studio X · B"))
        let targets = photos.indices.filter { body.matches(photos[$0]) }
        let original = photos.map(\.capture)
        let expected = ["2027:12:31 23:40:00", "2027:12:31 23:55:02", "2028:01:01 00:10:04",
                        "2028:01:01 00:25:06", "2028:01:01 00:40:08"]
        guard targets.count == 6, let anchor = targets.first,
              let offset = TimeCorrection.align(from: photos[anchor].capture, to: photos[0].capture)
        else { throw Failure("Missing B clock anchor.") }
        // B1, B3 and B5 are the only marked events. B2 and B4 are held out.
        let events = [(photos[6], photos[0]), (photos[8], photos[3]), (photos[10], photos[5])]
        guard let suggestion = TimeCorrection.suggest(events) else { throw Failure("Missing shared event suggestion.") }
        let eligible = suggestion.targets(in: photos)
        try expect(suggestion.targetSerial == "B" && suggestion.seconds == -1804 && suggestion.support == 3 &&
                   suggestion.residual == 4 && eligible.map(\.id) == photos[6...10].map(\.id) &&
                   eligible.allSatisfy { $0.capture == $0.displayCapture },
                   "three shared events suggest −1804 s and preview only five timed B records unchanged")
        let suggested = TimeCorrection.shift(seconds: suggestion.seconds)
        try expect(suggested.preview(photos[7]) == "2027:12:31 23:54:58" &&
                   suggested.preview(photos[9]) == "2028:01:01 00:25:02",
                   "unmarked events retain two seconds of residual clock drift")
        var version = photos[6]
        version.virtualCopy = "second selection"
        let missing = (photos[11], photos[0])
        try expect(TimeCorrection.suggest(events + [(version, photos[0]), missing]) == suggestion &&
                   TimeCorrection.suggest([events[0], (version, photos[0]), missing]) == nil,
                   "virtual copies and untimed marks add no votes")
        let reused = events + [(photos[6], photos[3])]
        try expect(TimeCorrection.suggest(reused) == nil && TimeCorrection.suggest(reused.reversed()) == nil &&
                   TimeCorrection.suggest(events + [(photos[7], photos[0])]) == nil,
                   "repeated event marks on either body abstain regardless of order")
        let competing = [events[0], (photos[7], photos[2]), (photos[8], photos[4]), (photos[9], photos[5])]
        try expect(TimeCorrection.suggest(competing) == nil, "equally supported clock offsets produce no suggestion")
        try expect(TimeCorrection.suggest(events + [(photos[12], photos[2])]) == nil &&
                   TimeCorrection.suggest(events + [(photos[2], photos[7])]) == nil &&
                   TimeCorrection.suggest([(photos[0], photos[1]), (photos[2], photos[3])]) == nil,
                   "missing, reversed and same-body serials cannot mix camera clocks")
        try expect(targets.compactMap { offset.preview(photos[$0]) } == expected &&
                   photos.map(\.displayCapture) == original, "B clock preview crosses midnight and skips untimed frame")
        for index in targets { offset.apply(to: &photos[index]) }
        let incremental = TimeCorrection.suggest([(photos[6], photos[0]), (photos[8], photos[3]), (photos[10], photos[5])])
        try expect(incremental?.seconds == -4, "new event suggestions use previously corrected display times")
        body.select(.capture, value: .text("2027:12:31 00:00:00"), through: .text("2027:12:31 23:59:59"))
        try expect(photos.filter { body.matches($0) }.map(\.displayCapture) == Array(expected.prefix(2)),
                   "only the first two B frames move into the previous year")
        try expect(photos.map(\.capture) == original && photos.indices.allSatisfy {
            targets.contains($0) || photos[$0].displayCapture == original[$0]
        }, "clock correction leaves same-model A and unknown serials untouched")
        for index in targets { TimeCorrection.reset.apply(to: &photos[index]) }
        try expect(photos.map(\.displayCapture) == original, "reset restores all recorded camera times")
        for index in targets { offset.apply(to: &photos[index]) }
    }

    private static func shootDelivery(_ photos: [Photo], companion: Photo, engine: Imaging, folder: URL) async throws -> [String: Data] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var picks = SavedFilter(name: "Rated picks", stars: 4)
        picks.metadata.select(.flag, value: .text("Picked"))
        let selected = photos.filter { picks.matches($0) && $0.albums.contains("Hero") }
        var options = ExportOptions()
        options.format = .both
        let planned = try options.plan(selected)
        try expect(selected.count == 5 && planned.map(\.filenames) == [
            ["IMG_0001.jpg", "IMG_0001.dng"], ["IMG_0002.jpg"], ["IMG_0001-2.jpg", "IMG_0001-2.cr3"], ["Exit.jpg"]
        ], "five Hero picks group by folder and stem, sharing suffixes across formats")
        // Add an explicitly selected B companion for the pixel test so neither
        // stand-in needs to be decoded as a RAW on any macOS version.
        let plan = try options.plan(selected + [companion])
        try expect(plan.map(\.filenames) == planned.map(\.filenames), "JPEG companion does not duplicate a delivery")
        let reserved = folder.appending(path: "IMG_0002.jpg")
        let sentinel = Data("reserved".utf8)
        try sentinel.write(to: reserved, options: .withoutOverwriting)
        var outputs = [String: Data]()
        var skipped = [String]()
        for item in plan {
            let report = try await engine.deliver(item, folder: folder, options: options)
            guard report.failed.isEmpty else { throw Failure("Shoot delivery failed: \(report.failed)") }
            skipped += report.skipped
            for url in report.written { outputs[url.lastPathComponent] = try Data(contentsOf: url) }
        }
        try expect(try outputs.count == 5 && skipped.count == 3 && Data(contentsOf: reserved) == sentinel &&
                   outputs["IMG_0001.dng"] == Data(contentsOf: selected[0].url) &&
                   outputs["IMG_0001-2.cr3"] == Data(contentsOf: selected[3].url),
                   "two unchanged RAW stand-ins, two absent RAWs and one reserved JPEG")
        for (name, width) in [("IMG_0001.jpg", 34), ("IMG_0001-2.jpg", 48), ("Exit.jpg", 40)] {
            guard let data = outputs[name], let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == width, image.height == 32
            else { throw Failure("Wrong shoot raster for \(name).") }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            try expect(exif[kCGImagePropertyExifBodySerialNumber] == nil && exif[kCGImagePropertyExifDateTimeOriginal] == nil &&
                       properties[kCGImagePropertyGPSDictionary] == nil && data.range(of: Data("camera-raw-settings".utf8)) == nil,
                       "\(name) leaves the camera serial, capture time, location and edits out")
        }
        return outputs
    }

    static func shootReplayChecks(root: URL) async throws {
        let files = FileManager.default
        let folder = root.resolvingSymlinksInPath().appending(path: "Shoot")
        defer { try? files.removeItem(at: folder) }
        let cache = folder.appending(path: "Cache")
        let studio = folder.appending(path: "Studio.silvergrain")
        let proof = folder.appending(path: "Proof.silvergrain")
        let archived = folder.appending(path: "Archived.silvergrain")
        let disk = folder.appending(path: "Disk")
        let shoot = disk.appending(path: "Shoot")
        let card = folder.appending(path: "Card")
        let spare = folder.appending(path: "Spare")
        for dir in [shoot, card, spare] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        let engine = Imaging(previews: try Catalogue.project(studio, cache: cache, create: true).previews)
        let timeA = "2027:12:31 23:40:00", timeB = "2028:01:01 00:10:00"
        let assets: [(URL, String, String?, String?)] = [
            (shoot, "IMG_0001.dng", "A", timeA), (shoot, "IMG_0001.jpg", "A", timeA),
            (shoot, "IMG_0002.jpg", "A", "2027:12:31 23:55:00"), (shoot, "IMG_0003.jpg", "A", timeB),
            (shoot, "IMG_0004.jpg", "A", "2028:01:01 00:25:00"), (shoot, "IMG_0005.jpg", "A", "2028:01:01 00:40:00"),
            (card, "IMG_0001.cr3", "B", timeB), (card, "IMG_0002.jpg", "B", "2028:01:01 00:25:02"),
            (card, "IMG_0003.jpg", "B", "2028:01:01 00:40:04"), (card, "IMG_0004.jpg", "B", "2028:01:01 00:55:06"),
            (card, "IMG_0005.jpg", "B", "2028:01:01 01:10:08"), (card, "IMG_0006.jpg", "B", nil),
            (shoot, "IMG_0006.jpg", nil, "2028:01:01 00:18:00"), (shoot, "Scan.jpg", nil, nil)
        ]
        var photos = [Photo]()
        var bytes = [String: Data]()
        for (dir, name, serial, time) in assets {
            let url = dir.appending(path: name)
            let raster = url.pathExtension == "jpg" ? url : folder.appending(path: "Seed.jpg")
            try shootFrame(raster, seed: photos.count + 1, serial: serial, captured: time)
            var photo = try await engine.ingest(raster)
            if raster != url {
                try files.moveItem(at: raster, to: url)
                guard var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any]
                else { throw Failure("Invalid synthetic record") }
                fields["url"] = url.absoluteString
                photo = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fields))
            }
            bytes[photo.digest] = try Data(contentsOf: url)
            photos.append(photo)
        }
        try shootFrame(spare.appending(path: "IMG_0001.cr3"), seed: 15, serial: "B", captured: timeB)
        try expect(bytes.count == 14 && MetadataFilter().counts(for: .body, in: photos) ==
                   [.text("Studio X · A"): 6, .text("Studio X · B"): 6, .missing: 2], "two-camera shoot reads distinct serials and missing EXIF")
        var reject = photos[0]
        reject.rating = 1
        reject.flag = .reject
        reject.edits.exposure = -1
        for i in [0, 1, 2, 6, 7] {
            photos[i].flag = .pick
            photos[i].rating = 5
            photos[i].albums.insert("Hero")
        }
        for i in [0, 6, 7] { photos[i].albums.insert("Press") }
        photos[0].edits.exposure = 1
        photos[1].edits.exposure = 1
        try Catalogue.project(studio, cache: cache).save(photos)
        try Catalogue.project(proof, cache: cache, create: true).save([reject])
        try files.moveItem(at: proof, to: archived)

        // Explicitly accept only unique suggestions. Check every linked file
        // against fixture bytes independently of the relinker and path names.
        var scans = (unique: 0, offline: 0, ambiguous: 0)
        func reopen(_ project: URL, mounted: [URL], offline: Int = 0, ambiguous: Int = 0) async throws -> [Photo] {
            let index = try RelinkIndex(files: await engine.files(in: mounted))
            let db = try Catalogue.project(project, cache: cache)
            let records = try db.load()
            guard records.count == (project == studio ? 14 : 1) else { throw Failure("Lost shoot records.") }
            var missing = 0, multiple = 0
            for photo in records {
                let matches = index.matches(for: photo)
                switch matches.count {
                case 0: missing += 1
                case 1:
                    guard try Data(contentsOf: matches[0]) == bytes[photo.digest] else { throw Failure("Wrong content match.") }
                    if photo.url.path != matches[0].path { _ = try db.relink(photo, to: matches[0]) }
                default:
                    guard try matches.count == 2 && matches.allSatisfy({ try Data(contentsOf: $0) == bytes[photo.digest] })
                    else { throw Failure("Wrong duplicate candidates.") }
                    multiple += 1
                }
            }
            let saved = try db.load()
            guard missing == offline, multiple == ambiguous, saved.map(\.digest) == records.map(\.digest) else {
                throw Failure("Wrong offline, duplicate or persisted records after shoot scan.")
            }
            scans.unique += records.count - missing - multiple
            scans.offline += missing
            scans.ambiguous += multiple
            return saved
        }
        let mounted = [disk, card]
        _ = try await reopen(studio, mounted: mounted)
        _ = try await reopen(archived, mounted: mounted)
        let final = disk.appending(path: "Final")
        try files.moveItem(at: shoot, to: final)
        try files.moveItem(at: card.appending(path: "IMG_0002.jpg"), to: card.appending(path: "Exit.jpg"))
        let moved = try await reopen(studio, mounted: mounted)
        try expect(moved.count == 14 && moved[7].name == "Exit.jpg" && moved[7].albums.contains("Press") &&
                   moved[13].url.deletingLastPathComponent().path == final.path,
                   "moved folder, untimed scan and renamed selection relink without losing collections")

        let away = folder.appending(path: "Away")
        try files.moveItem(at: card, to: away)
        try files.moveItem(at: spare, to: card)
        var raw = ExportOptions()
        raw.format = .raw
        let stale = try await engine.deliver(raw.plan([moved[6]])[0], folder: folder, options: raw)
        try expect(stale.failed.count == 1 && stale.written.isEmpty, "reused card path refuses delivery before rescan")
        let swapped = try await reopen(studio, mounted: mounted, offline: 6)
        try await expectError("same name, body and time cannot relink changed bytes") {
            _ = try Catalogue.project(studio, cache: cache).relink(swapped[6], to: swapped[6].url)
        }
        let unplugged = folder.appending(path: "Unplugged")
        try files.moveItem(at: disk, to: unplugged)
        let absent = try await reopen(studio, mounted: [card], offline: 14)
        let preview = try await engine.preview(absent[2], edge: 512)
        let blocked = try await engine.deliver(raw.plan([absent[0]])[0], folder: folder, options: raw)
        try expect(preview.width == 35 && blocked.written.isEmpty && blocked.failed.count == 1,
                   "offline project retains previews and blocks original delivery")
        try files.moveItem(at: card, to: spare)
        try files.moveItem(at: away, to: card)
        try files.moveItem(at: unplugged, to: disk)
        let chosen = final.appending(path: "renamed.dng")
        let duplicate = disk.appending(path: "duplicate.dng")
        try files.moveItem(at: moved[0].url, to: chosen)
        try files.copyItem(at: chosen, to: duplicate)
        let waiting = try await reopen(studio, mounted: mounted, ambiguous: 1)
        let unresolved = try await engine.deliver(raw.plan([waiting[0]])[0], folder: folder, options: raw)
        try expect(waiting[0].id == moved[0].id && unresolved.written.isEmpty && unresolved.failed.count == 1,
                   "ambiguous originals wait for explicit choice without exporting either")
        let accepted = try Catalogue.project(studio, cache: cache).relink(waiting[0], to: chosen)
        try expect(accepted.count == 1 && accepted[0].url.path == chosen.path, "explicit duplicate choice accepted")
        try files.moveItem(at: chosen, to: moved[0].url)
        try files.removeItem(at: duplicate)
        let other = try await reopen(archived, mounted: mounted)
        var restored = try await reopen(studio, mounted: mounted)
        try expect(other.count == 1 && other[0].url == restored[0].url && other[0].rating == 1 &&
                   other[0].flag == .reject && other[0].edits.exposure == -1 &&
                   restored[0].edits.exposure == 1 && restored[0].albums == ["Hero", "Press"],
                   "moved Proof and Studio projects keep independent edits to the same bytes")
        try shootClock(&restored)
        try Catalogue.project(studio, cache: cache).save(restored)
        let jpeg = card.appending(path: "IMG_0001.jpg")
        try shootFrame(jpeg, seed: 16, serial: "B", captured: timeB)
        let companion = try await engine.ingest(jpeg)
        let first = try await shootDelivery(restored, companion: companion, engine: engine, folder: folder.appending(path: "First"))
        let rawOnly = try await engine.deliver(raw.plan([restored[6]])[0], folder: folder, options: raw)
        let jpegOnly = ExportOptions()
        let pair = try jpegOnly.plan(Array(restored.prefix(2)))
        let rendered = try await engine.deliver(pair[0], folder: folder, options: jpegOnly)
        try expect(try rawOnly.written.count == 1 && rendered.written.count == 1 &&
                   Data(contentsOf: rawOnly.written[0]) == first["IMG_0001-2.cr3"] &&
                   Data(contentsOf: rendered.written[0]) == first["IMG_0001.jpg"],
                   "RAW-only and JPEG-only each reproduce their selected mixed output")
        let saved = try await reopen(studio, mounted: mounted)
        try expect(scans == (79, 20, 1), "100 shoot decisions across two projects \(scans)")
        let again = try await shootDelivery(saved, companion: companion, engine: engine, folder: folder.appending(path: "Again"))
        try expect(try saved.map(\.displayCapture) == restored.map(\.displayCapture) && first == again &&
                   saved.allSatisfy { try Data(contentsOf: $0.url) == bytes[$0.digest] },
                   "shoot reopens with corrected times, repeatable delivery and all 14 originals intact")
        try await versionRelinkChecks(folder: folder, engine: engine)
    }

    private static func versionRelinkChecks(folder: URL, engine: Imaging) async throws {
        let db = try Catalogue(at: folder.appending(path: "Versions"))
        let source = folder.appending(path: "Original.jpg")
        try fixture(at: source, stripes: false)
        let master = try await engine.ingest(source)
        let duplicate = folder.appending(path: "Duplicate.jpg")
        let moved = folder.appending(path: "Moved.jpg")
        try FileManager.default.copyItem(at: master.url, to: duplicate)
        let occupied = try await engine.ingest(duplicate)
        var version = master
        version.virtualCopy = "alternate"
        version.edits.exposure = -2
        try db.save([master, version, occupied])
        try FileManager.default.copyItem(at: master.url, to: moved)
        try await expectError("a duplicate cannot replace an online original") {
            _ = try db.relink(master, to: moved)
        }
        try fixture(at: master.url, stripes: true)
        try await expectError("relink cannot overwrite another catalogue record") {
            _ = try db.relink(master, to: duplicate)
        }
        let candidates = try RelinkIndex(files: [moved]).matches(for: master)
        guard let candidate = candidates.first else { throw Failure("Missing proposal.") }
        try fixture(at: candidate, stripes: true)
        try await expectError("a candidate changed after the scan is rejected at confirmation") {
            _ = try db.relink(master, to: candidate)
        }
        try Data(contentsOf: duplicate).write(to: moved, options: .atomic)
        var edited = version
        edited.edits.exposure = 2
        try db.save([edited])
        let updated = try db.relink(version, to: moved)
        let stored = try db.load()
        try expect(updated.count == 2 && stored.map(\.url) == [moved, moved, duplicate] &&
                   stored[0].edits == master.edits && stored[1].edits == edited.edits &&
                   stored[1].virtualCopy == version.virtualCopy && stored[2].id == occupied.id,
                   "reused path relinks master and virtual copy together, preserving independent edits and other records")
    }
}
