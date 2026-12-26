import CoreGraphics
import CryptoKit
import Foundation
import Grain
import ImageIO

extension Checks {
    static func matchedExportChecks(_ jpeg: Photo, engine: Imaging, root: URL) async throws {
        let files = FileManager.default
        let folder = root.appending(path: "matched")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        // An empty folder stands in for missing Lightroom profiles.
        let empty = folder.appending(path: "resources")
        try files.createDirectory(at: empty, withIntermediateDirectories: false)
        try expect(ExportOptions().lightroom == nil, "Lightroom matching is off by default")

        let plain = try await matchedJPEG(jpeg, "plain", nil, engine: engine, folder: folder)
        let ignored = try await matchedJPEG(jpeg, "ignored", empty, engine: engine, folder: folder)
        try expect(plain.data == ignored.data && plain.unmatched == 0 && ignored.unmatched == 1,
                   "an ordinary image keeps its exact JPEG and is reported as unmatched")

        let input = folder.appending(path: "ricoh.dng")
        try syntheticDNG(model: "RICOH GR III", at: input)
        var ricoh = try await engine.ingest(input)
        try expect(ricoh.profileCamera == .gr3 && ricoh.lightroomLook == .adobe(.color), "GR III without ISO matches Adobe Color")
        try await checkEligibility(ricoh)
        ricoh.edits.turns = 1
        ricoh.edits.crop = .square
        let standard = try await matchedJPEG(ricoh, "standard", nil, engine: engine, folder: folder)
        let refused = try await matchedJPEG(ricoh, "refused", empty, engine: engine, folder: folder)
        try expect(standard.data == refused.data && refused.unmatched == 1,
                   "a RAW the renderer refuses keeps its exact standard JPEG and is counted once")
        ricoh.edits.exposure = 0.5
        let edited = try await matchedJPEG(ricoh, "edited", nil, engine: engine, folder: folder)
        let kept = try await matchedJPEG(ricoh, "kept", empty, engine: engine, folder: folder)
        try expect(edited.data == kept.data && kept.unmatched == 1 && edited.data != standard.data,
                   "tone edits survive an export that asks for a Lightroom match")

        ricoh.edits = Edits()
        var options = ExportOptions()
        options.lightroom = empty
        options.format = .both
        options.prefix = "both"
        let both = try await engine.deliver(options.plan([ricoh])[0], folder: folder, options: options)
        try expect(try both.written.count == 2 && both.unmatched == 1 && Data(contentsOf: both.written[1]) == Data(contentsOf: input),
                   "the RAW copy is never counted as a JPEG fallback")
        options.format = .jpeg
        options.prefix = "cancelled"
        let cancelled = Task { [ricoh, options] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.deliver(options.plan([ricoh])[0], folder: folder, options: options)
        }
        do {
            _ = try await cancelled.value
            throw Failure("Accepted a cancelled matched export")
        } catch is CancellationError {
            try expect(!files.fileExists(atPath: folder.appending(path: "cancelled-0001.jpg").path),
                       "a cancelled matched export leaves no JPEG")
        }
        try await checkChangedOriginal(ricoh, resources: empty, engine: engine, folder: folder)
        try await checkOversized(input, resources: empty, engine: engine, folder: folder)

        // The reader accepts this file, so the missing profiles are an error.
        let accepted = folder.appending(path: "accepted.dng")
        let layout = try acceptedDNG
        try layout.write(to: accepted)
        let digest = SHA256.hash(data: layout).map { String(format: "%02x", $0) }.joined()
        let broken = try record(ricoh, url: accepted, digest: digest, camera: "RICOH GR III", iso: 0, correctable: false)
        try await checkFailure([broken, ricoh], "Cannot read matching RICOH GR III", resources: empty, engine: engine, folder: folder)

        let env = ProcessInfo.processInfo.environment
        for (path, resources) in [("Q3_DNG", "Q3_PROFILE_RESOURCES"), ("GR3_DNG", "GR3_PROFILE_RESOURCES"),
                                  ("CANON_CR2", "CANON_PROFILE_RESOURCES"), ("R6_CR3", "R6_PROFILE_RESOURCES"),
                                  ("R6_DNG", "R6_PROFILE_RESOURCES"), ("A7IV_COMPRESSED_ARW", "A7IV_PROFILE_RESOURCES"),
                                  ("A7IV_ZOOM_ARW", "A7IV_PROFILE_RESOURCES"), ("ZR_NEF", "ZR_PROFILE_RESOURCES"),
                                  ("IPHONE_DNG", "IPHONE_PROFILE_RESOURCES")] {
            guard let path = env[path], let resources = env[resources] else { continue }
            try await checkMatchedPixels(URL(fileURLWithPath: path), resources: URL(fileURLWithPath: resources),
                                         engine: engine, folder: folder)
        }
    }

    private static func matchedJPEG(_ photo: Photo, _ prefix: String, _ lightroom: URL?, engine: Imaging, folder: URL,
                                    edge: Int = 0, limit: Int? = nil) async throws -> (data: Data, unmatched: Int) {
        var options = ExportOptions()
        options.prefix = prefix
        options.lightroom = lightroom
        options.longEdge = edge
        options.maxJPEGBytes = limit
        options.quality = 1
        let report = try await engine.deliver(options.plan([photo])[0], folder: folder, options: options)
        guard report.failed.isEmpty, report.skipped.isEmpty, let url = try report.renderedJPEG?.verifiedURL() else {
            throw Failure("FAIL \(prefix) JPEG. " + report.failed.joined())
        }
        defer { try? FileManager.default.removeItem(at: url) }
        return (try Data(contentsOf: url), report.unmatched)
    }

    private static func checkEligibility(_ original: Photo) async throws {
        func profile(_ change: (inout Edits) -> Void) -> LightroomLook? {
            var photo = original
            change(&photo.edits)
            return photo.lightroomLook
        }
        try expect(profile { $0.turns = 3; $0.crop = .wide; $0.centerX = 0.2 } == .adobe(.color) &&
                   profile { $0.framing = CropFraming(rect: [0.1, 0.1, 0.8, 0.9], angle: 2) } == .adobe(.color),
                   "rotation, crop and straightening can match Lightroom")
        try expect(profile { $0.finishing = FinishingEdits(); $0.finishing?.radius = 2; $0.vibrance = 0 } == .adobe(.color),
                   "dormant settings do not block a Lightroom match")
        let blockers: [(String, (inout Edits) -> Void)] = [
            ("exposure", { $0.exposure = 0.1 }), ("white balance", { $0.warmth = 100 }),
            ("saturation", { $0.saturation = 1.1 }), ("profile", { $0.basic = BasicEdits(); $0.basic?.profile = .vivid }),
            ("curve", { $0.curves = CurveEdits(); $0.curves?.composite.place(CurvePoint(0.5, 0.6)) }),
            ("sharpening", { $0.finishing = FinishingEdits(); $0.finishing?.sharpen = 10 }),
            ("grain", { $0.finishing = FinishingEdits(); $0.finishing?.grain = 10 }),
            ("transform", { $0.finishing = FinishingEdits(); $0.finishing?.vertical = 10 }),
            ("manual distortion", { $0.finishing = FinishingEdits(); $0.finishing?.distortion = 10 })
        ]
        for (name, change) in blockers {
            try expect(profile(change) == nil, "\(name) edits keep the standard renderer")
        }

        func record(_ camera: String, _ format: String, iso: Int, lens: String = "", size: (Int, Int)? = nil,
                    correctable: Bool) throws -> Photo {
            try self.record(original, url: URL(fileURLWithPath: "/missing/frame.\(format)"), digest: original.digest,
                            camera: camera, iso: iso, lens: lens, size: size, correctable: correctable)
        }
        // Expected look with the lens switch on, then off.
        let cases: [(String, Photo, LightroomLook?, LightroomLook?)] = [
            ("GR III", try record("RICOH GR III", "dng", iso: 200, correctable: false), .adobe(.importColor), .adobe(.importColor)),
            ("5D Mark IV", try record("Canon EOS 5D Mark IV", "cr2", iso: 100, correctable: false), .adobe(.importColor), .adobe(.importColor)),
            ("Leica Q3", try record("LEICA Q3", "dng", iso: 100, correctable: true), .adobe(.importColor), nil),
            ("Nikon ZR", try record("NIKON ZR", "nef", iso: 100, correctable: true), .adobe(.importColor), nil),
            ("R6 Mark III", try record("Canon EOS R6 Mark III", "cr3", iso: 100, correctable: true), .adobe(.color), .adobe(.color)),
            ("α7 IV with a measured lens",
             try record("ILCE-7M4", "arw", iso: 100, lens: "FE 24-105mm F4 G OSS", correctable: true), .adobe(.importColor), nil),
            ("α7 IV with another lens", try record("ILCE-7M4", "arw", iso: 100, lens: "Other", correctable: true), nil, .adobe(.color)),
            ("iPhone ProRAW", try record("iPhone 18 Pro", "dng", iso: 80, size: (6048, 8064), correctable: false), .embedded, .embedded),
            ("unsupported ISO", try record("NIKON ZR", "nef", iso: 200, correctable: true), nil, nil),
            ("another camera", try record("LEICA Q3 43", "dng", iso: 100, correctable: true), nil, nil)
        ]
        for (name, photo, on, off) in cases {
            var disabled = photo
            disabled.edits.lens = false
            try expect(photo.lightroomLook == on && disabled.lightroomLook == off,
                       "\(name) follows the lens switch when matching Lightroom")
        }
    }

    private static func record(_ original: Photo, url: URL, digest: String, camera: String, iso: Int, lens: String = "",
                               size: (Int, Int)? = nil, correctable: Bool) throws -> Photo {
        var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any] ?? [:]
        fields["url"] = url.absoluteString
        fields["digest"] = digest
        fields["camera"] = camera
        fields["lens"] = lens
        fields["exif"] = ["iso": iso]
        fields["correctable"] = correctable
        if let size { (fields["width"], fields["height"]) = size }
        return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    // The first photo is accepted and then fails. The rest of the batch still exports.
    private static func checkFailure(_ photos: [Photo], _ message: String, resources: URL, engine: Imaging, folder: URL) async throws {
        var options = ExportOptions()
        options.prefix = "failure"
        options.lightroom = resources
        for (index, plan) in try options.plan(photos).enumerated() {
            let report = try await engine.deliver(plan, folder: folder, options: options)
            if index == 0 {
                try expect(report.failed.count == 1 && report.failed[0].contains("Could not match Lightroom. " + message) &&
                           report.written.isEmpty && report.unmatched == 0,
                           "an accepted RAW fails its export instead of changing renderer. \(message)")
            } else {
                try expect(report.failed.isEmpty && report.written.count == 1, "the batch continues after a failed match")
            }
            for url in report.written { try FileManager.default.removeItem(at: url) }
        }
    }

    // Apple RAW reads the file by URL, so it has no size limit.
    private static func checkOversized(_ source: URL, resources: URL, engine: Imaging, folder: URL) async throws {
        let url = folder.appending(path: "oversized.dng")
        try FileManager.default.copyItem(at: source, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: (256 << 20) + 1)
        try file.close()
        let photo = try await engine.ingest(url)
        let plain = try await matchedJPEG(photo, "large-plain", nil, engine: engine, folder: folder)
        let large = try await matchedJPEG(photo, "large", resources, engine: engine, folder: folder)
        try expect(plain.data == large.data && large.unmatched == 1, "a RAW over 256 MiB keeps its exact standard JPEG and is counted")
        try await checkChangedOriginal(photo, resources: resources, engine: engine, folder: folder, matched: false)
    }

    private static func checkChangedOriginal(_ photo: Photo, resources: URL, engine: Imaging, folder: URL,
                                             matched: Bool = true) async throws {
        let file = try FileHandle(forUpdating: photo.url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        try file.write(contentsOf: Data([0]))
        defer { try? file.truncate(atOffset: size) }
        var options = ExportOptions()
        options.prefix = "changed"
        options.lightroom = resources
        let report = try await engine.deliver(options.plan([photo])[0], folder: folder, options: options)
        try expect(report.failed.count == 1 && report.failed[0].contains("changed since import") &&
                   report.failed[0].contains("Could not match Lightroom") == matched &&
                   report.written.isEmpty && report.unmatched == 0,
                   "a changed original fails in the \(matched ? "matched" : "standard") renderer")
    }

    // Compare the delivered JPEG with the existing TIFF export, converted by
    // ColorSync outside Core Image. The R6 TIFF leaves lens correction off.
    private static func checkMatchedPixels(_ url: URL, resources: URL, engine: Imaging, folder: URL) async throws {
        var photo = try await engine.ingest(url, copyTo: folder)
        guard let camera = photo.profileCamera else { throw Failure("Expected a supported camera") }
        if camera == .r6 { photo.edits.lens = false }
        let tiff = folder.appending(path: "reference.tif")
        switch photo.lightroomLook {
        case .adobe(let profile): try await engine.exportProfileTIFF(photo, profile: profile, resources: resources, to: tiff)
        case .embedded: try await engine.exportUneditedProRAW(photo, to: tiff)
        case nil: throw Failure("Expected a matching look for \(camera.rawValue)")
        }
        defer { try? FileManager.default.removeItem(at: tiff) }
        let reference = try Pixels(CGImageSourceCreateWithURL(tiff as CFURL, nil))

        var matched = (data: Data(), unmatched: 0)
        let elapsed = try await ContinuousClock().measure {
            matched = try await matchedJPEG(photo, "match", resources, engine: engine, folder: folder)
        }
        let standard = try await matchedJPEG(photo, "apple", nil, engine: engine, folder: folder)
        let full = try Pixels(matched.data), apple = try Pixels(standard.data)
        let close = try full.difference(reference) { ($0, $1) }
        let far = apple.width == reference.width && apple.height == reference.height ?
            try apple.difference(reference) { ($0, $1) }.mean : .infinity
        print("Matched \(camera.rawValue): mean \(close.mean), max \(close.max), standard mean \(far)")
        try expect(matched.unmatched == 0 && close.mean < 1 && close.max <= 7 && close.mean < far / 2,
                   "\(camera.rawValue) JPEG matches its TIFF export")

        // Cancel halfway through the same export, while the RAW is rendering.
        var options = ExportOptions()
        options.lightroom = resources
        options.quality = 1
        options.prefix = "stopped"
        let export = Task { [photo, options] in
            try await engine.deliver(options.plan([photo])[0], folder: folder, options: options)
        }
        try await Task.sleep(for: elapsed / 2)
        export.cancel()
        do {
            _ = try await export.value
            throw Failure("Accepted a cancelled matched render")
        } catch is CancellationError {
            try expect(!FileManager.default.fileExists(atPath: folder.appending(path: "stopped-0001.jpg").path),
                       "cancelling a \(camera.rawValue) matched render leaves no JPEG")
        }

        // An off-centre straightened crop must match the same edits on the TIFF.
        // Both sides are JPEGs here, so allow the encoding error twice.
        photo.edits.framing = CropFraming(rect: [0.05, 0.15, 0.5, 0.6], angle: 2)
        var flat = try await engine.ingest(tiff)
        flat.edits.framing = photo.edits.framing
        let framed = try Pixels(await matchedJPEG(photo, "framed", resources, engine: engine, folder: folder).data)
        let guide = try Pixels(await matchedJPEG(flat, "flat", nil, engine: engine, folder: folder).data)
        let offset = try framed.difference(guide) { ($0, $1) }
        print("Framed \(camera.rawValue): \(framed.width) x \(framed.height), mean \(offset.mean), max \(offset.max)")
        try expect(framed.width == guide.width && framed.height == guide.height && offset.mean < 1 && offset.max <= 14,
                   "\(camera.rawValue) matched JPEG keeps an off-centre straightened crop")
        photo.edits.framing = nil

        // Quarter turn clockwise, then the central square.
        photo.edits.turns = 1
        photo.edits.crop = .square
        let turned = try Pixels(await matchedJPEG(photo, "turned", resources, engine: engine, folder: folder).data)
        let side = min(reference.width, reference.height)
        let left = (reference.width - side) / 2, top = (reference.height - side) / 2
        try expect(turned.width == side && turned.height == side &&
                   turned.difference(reference) { x, y in (left + y, top + side - 1 - x) }.mean < 1,
                   "\(camera.rawValue) matched JPEG keeps rotation and crop")
        let ample = try await matchedJPEG(photo, "resized", resources, engine: engine, folder: folder, edge: 1024)
        let limited = try await matchedJPEG(photo, "limited", resources, engine: engine, folder: folder,
                                            edge: 1024, limit: ample.data.count / 2)
        let small = try Pixels(limited.data)
        try expect(limited.unmatched == 0 && small.width == 1024 && small.height == 1024 &&
                   limited.data.count <= ample.data.count / 2, "\(camera.rawValue) matched JPEG honours long edge and size limits")
        photo.edits = Edits()
        if camera == .r6 && photo.format == "DNG" {
            print("Converted R6 DNG lens switch: \(photo.correctable)")
            let converted = try await matchedJPEG(photo, "lens", resources, engine: engine, folder: folder)
            try expect(photo.correctable && converted.unmatched == 1, "a converted R6 DNG with lens corrections uses the standard renderer")
        } else if camera == .r6 {
            let corrected = try await matchedJPEG(photo, "lens", resources, engine: engine, folder: folder)
            let guide = try Pixels(await matchedJPEG(photo, "guide", nil, engine: engine, folder: folder).data)
            let aligned = try Pixels(corrected.data).difference(guide) { ($0, $1) }.mean
            try expect(try corrected.unmatched == 0 && aligned < full.difference(guide) { ($0, $1) }.mean,
                       "R6 Mark III matched JPEG follows the lens switch")
        }
        try await checkChangedOriginal(photo, resources: resources, engine: engine, folder: folder)
        // Converted R6 DNGs are supported without lens corrections only.
        if camera == .r6 { photo.edits.lens = false }
        if photo.lightroomLook != .embedded {
            try await checkFailure([photo], "Cannot read matching", resources: folder.appending(path: "resources"), engine: engine, folder: folder)
        }
        try await checkPatchedOriginal(photo, camera: camera, resources: resources, engine: engine, folder: folder)
        try FileManager.default.removeItem(at: photo.url)
    }

    // Change one property of a real original in place.
    private static func checkPatchedOriginal(_ photo: Photo, camera: ProfileCamera, resources: URL, engine: Imaging, folder: URL) async throws {
        var raw = try Data(contentsOf: photo.url)
        switch camera {
        case .gr3:
            raw.replaceSubrange(raw.count * 3 / 5 ..< raw.count * 3 / 5 + 4096, with: Data(repeating: 0xff, count: 4096))
            try raw.write(to: photo.url)
            try await checkFailure([engine.ingest(photo.url)], "", resources: resources, engine: engine, folder: folder)
        case .q3:
            // Raise the blue gain past the measured range in AsShotNeutral.
            guard let tag = raw.range(of: Data([0x28, 0xc6, 5, 0, 3, 0, 0, 0])) else { throw Failure("Missing AsShotNeutral") }
            let start = raw[tag.upperBound..<tag.upperBound + 4].reversed().reduce(0) { $0 << 8 | Int($1) } + 16
            raw.replaceSubrange(start..<start + 8, with: Data([1, 0, 0, 0, 5, 0, 0, 0]))
            try raw.write(to: photo.url)
            let warm = try await engine.ingest(photo.url)
            let standard = try await matchedJPEG(warm, "warm", nil, engine: engine, folder: folder)
            let refused = try await matchedJPEG(warm, "refused", resources, engine: engine, folder: folder)
            try expect(refused.unmatched == 1 && refused.data == standard.data, "an unsupported white balance uses the standard renderer")
        case .a7iv:
            // With another lens, Adobe Color leaves distortion and shading alone.
            while let lens = raw.range(of: Data(photo.lens.utf8)) {
                raw.replaceSubrange(lens, with: Data(repeating: 0x58, count: lens.count))
            }
            try raw.write(to: photo.url)
            var other = try await engine.ingest(photo.url)
            let corrected = try await matchedJPEG(other, "on", resources, engine: engine, folder: folder)
            let bent = try Pixels(await matchedJPEG(other, "bent", nil, engine: engine, folder: folder).data)
            other.edits.lens = false
            let plain = try await matchedJPEG(other, "off", resources, engine: engine, folder: folder)
            let straight = try Pixels(await matchedJPEG(other, "straight", nil, engine: engine, folder: folder).data)
            let pixels = try Pixels(plain.data)
            let near = try pixels.difference(straight) { ($0, $1) }.mean, away = try pixels.difference(bent) { ($0, $1) }.mean
            print("Sony with another lens: corrections off \(near), on \(away)")
            try expect(other.correctable && corrected.unmatched == 1 && plain.unmatched == 0 && near < away,
                       "an unmeasured Sony lens matches only without lens corrections")
        default: break
        }
    }

    private struct Pixels {
        let width, height: Int
        let bytes: [UInt8]

        init(_ data: Data) throws { try self.init(CGImageSourceCreateWithData(data as CFData, nil)) }

        init(_ source: CGImageSource?) throws {
            guard let source, let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure("Missing pixels") }
            let (w, h) = (image.width, image.height)
            var buffer = [UInt8](repeating: 0, count: w * h * 4)
            try buffer.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                    throw Failure("Cannot read pixels")
                }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            (width, height, bytes) = (w, h, buffer)
        }

        func difference(_ other: Pixels, at map: (Int, Int) -> (Int, Int)) throws -> (mean: Double, max: Int) {
            var total = 0, highest = 0
            for y in 0..<height {
                for x in 0..<width {
                    let (u, v) = map(x, y)
                    guard (0..<other.width).contains(u), (0..<other.height).contains(v) else { throw Failure("Size mismatch") }
                    for channel in 0..<3 {
                        let delta = abs(Int(bytes[4 * (y * width + x) + channel]) - Int(other.bytes[4 * (v * other.width + u) + channel]))
                        total += delta
                        highest = Swift.max(highest, delta)
                    }
                }
            }
            return (Double(total) / Double(width * height * 3), highest)
        }
    }

    // The GR III layout from Zig/gr3_dng.zig at ISO 500, with an empty image strip.
    static var acceptedDNG: Data {
        get throws {
            guard let packed = Data(base64Encoded: """
                bZE7TgMxEIbH3uWhCAhEWVZBASxRJIqAA9CQKEiLI5KgiIJHQ4foKKlQlAaaIAoOQEVNnQJR+QQU0OUQ1Fl+r80+gFn948+z47HH\
                lrJGs0Q0TxNyiYG08ozTGsYxJovgIngCLjAnzmkxlzhGAXd5a9Y+gguKoRJywEXFURkxcEVNkQOugquW6+CaykVrj8GnytRfgs4s\
                e5Q2Lz5nZMzw2Af+cJ6I23MuQI7lGWja8kYfe9j8B+zrpfpaTtXxLet+yqmc4cCJeuf47gemXxyA+yrJKakkZ0W5Uc45AqvK1Bzt\
                Eq0rc4dXcMLyNdyWSnoc2rV9Tv8Yy7zbX+vJZndfyHYjkJ1ANLvtw0bnZFMcHO1tC2H/Bj0hpRTGMjGiF9R4YxTv8FvaPfNscARd\
                3IShntT1K6eUg+Z0x3ixJ9xwGbwDvYNfEQs/wk9GlTtzj1+2qW8=
                """) else { throw Failure("Invalid GR III fixture") }
            return try (packed as NSData).decompressed(using: .zlib) as Data
        }
    }

    // A small uncompressed Bayer gradient. Core Image can decode it, but the
    // camera readers reject its layout.
    private static func syntheticDNG(model: String, at url: URL) throws {
        let width = 768, height = 512
        func le<T: FixedWidthInteger>(_ values: [T]) -> Data { values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        } }
        let text = Data(model.utf8) + [0]
        let matrix: [Int32] = [32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572].flatMap { [$0, 10000] }
        var fields: [(tag: UInt16, type: UInt16, count: Int, data: Data)] = [
            (254, 4, 1, le([UInt32(0)])), (256, 4, 1, le([UInt32(width)])), (257, 4, 1, le([UInt32(height)])),
            (258, 3, 1, le([UInt16(16)])), (259, 3, 1, le([UInt16(1)])), (262, 3, 1, le([UInt16(32803)])),
            (271, 2, text.count, text), (272, 2, text.count, text), (273, 4, 1, Data(count: 4)), (274, 3, 1, le([UInt16(1)])),
            (277, 3, 1, le([UInt16(1)])), (278, 4, 1, le([UInt32(height)])), (279, 4, 1, le([UInt32(width * height * 2)])),
            (33421, 3, 2, le([UInt16(2), 2])), (33422, 1, 4, Data([0, 1, 1, 2])), (50706, 1, 4, Data([1, 4, 0, 0])),
            (50707, 1, 4, Data([1, 1, 0, 0])), (50708, 2, text.count, text), (50714, 3, 1, le([UInt16(512)])),
            (50717, 4, 1, le([UInt32(16383)])), (50721, 10, 9, le(matrix)), (50728, 5, 3, le([UInt32](repeating: 1, count: 6))),
            (50778, 3, 1, le([UInt16(21)]))
        ]
        let start = 8 + 2 + 12 * fields.count + 4
        let pixels = start + fields.reduce(0) { $0 + ($1.data.count > 4 ? ($1.data.count + 1) & ~1 : 0) }
        fields[8].data = le([UInt32(pixels)])
        var file = Data("II".utf8) + le([UInt16(42)]) + le([UInt32(8)]) + le([UInt16(fields.count)])
        var extra = Data()
        for field in fields {
            file += le([field.tag, field.type]) + le([UInt32(field.count)])
            if field.data.count > 4 {
                file += le([UInt32(start + extra.count)])
                extra += field.data + Data(count: field.data.count & 1)
            } else {
                file += field.data + Data(count: 4 - field.data.count)
            }
        }
        file += Data(count: 4) + extra
        file += le((0..<width * height).map { UInt16(512 + ($0 % width) * 12) })
        try file.write(to: url)
    }
}
