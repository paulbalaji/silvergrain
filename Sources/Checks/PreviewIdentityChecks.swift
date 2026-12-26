import CoreImage
import Foundation
import Grain
import ImageIO
import UniformTypeIdentifiers

extension Checks {
    static func previewIdentityChecks(root: URL) async throws {
        let manager = FileManager.default
        let folder = root.appending(path: "PreviewIdentity")
        let cache = folder.appending(path: "Cache")
        try manager.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }

        let engine = Imaging(previews: cache)
        let source = folder.appending(path: "frame.jpg")
        try fixture(at: source, stripes: true)
        let bytes = try Data(contentsOf: source)
        var photo = try await engine.ingest(source)
        let tile = try await engine.preview(photo, edge: 640)
        try expect(engine.cachedPreview(photo, edge: 640) === tile &&
                   engine.cachedPreview(photo, edge: 2048) == nil, "warm filmstrip is immediately available at its real size")
        var edited = photo
        edited.edits.exposure = 1
        try expect(engine.cachedPreview(edited, edge: 640) == nil &&
                   engine.cachedPreview(edited, edge: 640, original: true) === tile,
                   "edited and Before requests cannot reuse the wrong pixels")
        let full = try await engine.preview(edited, edge: 2048)
        let repeated = try await engine.preview(edited, edge: 2048)
        try expect(full === repeated && engine.cachedPreview(photo, edge: 2048) == nil,
                   "Develop and detail share a completed render only for matching edits")
        _ = try await engine.preview(edited, edge: 512, geometryOnly: true)
        try expect(engine.cachedPreview(edited, edge: 512) == nil, "metering cannot replace Navigator pixels")
        let cancelled = Task { [edited] in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await engine.preview(edited, edge: 2048)
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled preview returned a frame.")
        } catch is CancellationError { print("PASS cancellation wins over a display cache hit") }

        // A different card reuses the filename and EXIF. Changing lens mode needs a fresh decode.
        try fixture(at: source, stripes: false)
        let replacement = try await engine.ingest(source)
        try expect(replacement.id == photo.id && replacement.digest != photo.digest &&
                   engine.cachedPreview(replacement, edge: 640) == nil,
                   "a reused card path cannot show the previous photograph")
        photo.edits.lens = false
        try await expectError("preview cache miss rejects a replacement with matching EXIF") {
            _ = try await engine.preview(photo, edge: 300)
        }
        try manager.removeItem(at: source)
        try await expectError("replacement did not populate the original's preview cache") {
            _ = try await engine.preview(photo, edge: 300)
        }
        let cached = try await engine.preview(photo, edge: 300, original: true)
        try expect(cached.width == 300, "previously cached lens mode stays available offline")

        try await offlineLensChecks(photo: photo, bytes: bytes, folder: folder)

        let jpeg = try cameraRecord(photo, camera: "LEICA Q3", url: photo.url)
        let legacy = Imaging(previews: cache)
        let existing = try await legacy.preview(jpeg, edge: 640)
        try expect(legacy.cachedPreview(jpeg, edge: 640) === existing && !jpeg.retryPreviewOnReconnect(edge: 640),
                   "Q3 JPEG keeps its ordinary preview")
        try bytes.write(to: source)
        let regenerated = try await engine.preview(photo, edge: 300)
        try expect(regenerated.width == 300, "matching original can regenerate a missing preview")

        try manager.removeItem(at: cache.appending(path: previewFile(photo, "0")))
        var cropped = photo
        guard let framing = CropFraming(rect: [0.25, 0.25, 0.75, 0.75], angle: 0) else {
            throw Failure("Invalid preview crop fixture.")
        }
        cropped.edits.framing = framing
        let first = try await engine.preview(cropped, edge: 640)
        try manager.removeItem(at: source)
        let offline = Imaging(previews: cache)
        let reopened = try await offline.preview(cropped, edge: 640)
        try expect(first.width == 450 && first.height == 300, "framed filmstrip keeps the available crop resolution")
        let sameCrop = try matches(first, reopened)
        try expect(sameCrop, "regenerated lens-off filmstrip crop matches the saved proxy offline")
        var square = photo
        square.edits.crop = .square
        let tileCrop = try await offline.preview(square, edge: 640)
        try expect(tileCrop.width == 600 && tileCrop.height == 600, "offline grid crops to the aspect ratio before resizing")
        try bytes.write(to: source)

        if let path = ProcessInfo.processInfo.environment["SILVERGRAIN_TEST_REDUCED_CR2"] {
            let samples = URL(fileURLWithPath: path)
            for name in ["medium.CR2", "small.CR2"] {
                let original = try await engine.ingest(samples.appending(path: name))
                try checkDetailSupport(original, folder: folder)
                let proxy = cache.appending(path: previewFile(original, "edge-1"))
                try expect(manager.fileExists(atPath: proxy.path), "reduced CR2 uses a fresh proxy for \(name)")
                let preview = try await engine.preview(original, edge: 2048)
                let full = try await rawReference(engine: engine, photo: original, edge: 2048)
                let a = try pixels(preview), b = try pixels(full)
                try expect(preview.width == full.width && preview.height == full.height &&
                           preview.bitsPerPixel == 32 && full.bitsPerPixel == 32, "reduced CR2 preview dimensions")
                var sum = 0
                for i in 0..<(preview.width * 4) { sum += abs(Int(a[i]) - Int(b[i])) }
                try expect(sum < 3 * preview.width * 3, "reduced CR2 preview top row follows full-size decode for \(name)")
            }
        }

        if let path = ProcessInfo.processInfo.environment["SILVERGRAIN_TEST_DNG"] {
            guard path.hasPrefix("/") else { throw Failure("Use an absolute synthetic DNG path.") }
            try await rawPreviewChecks(input: URL(fileURLWithPath: path), folder: folder)
        }
    }

    static func previewFile(_ photo: Photo, _ picture: String, decoder: String? = nil) -> String {
        PreviewKey(digest: photo.digest, version: photo.renderingVersion,
                   decoder: decoder ?? (photo.isRaw ? PreviewKey.macOSBuild : "image"), picture: picture).file!
    }

    private static func offlineLensChecks(photo: Photo, bytes: Data, folder: URL) async throws {
        let cache = folder.appending(path: "OfflineLens")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        let engine = Imaging(previews: cache)
        // Construct a disconnected 3:2 RAW record with only an import proxy.
        guard var record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any] else {
            throw Failure("Expected a photo record.")
        }
        record["url"] = folder.appending(path: "offline.dng").absoluteString
        record["width"] = 6000
        record["height"] = 4000
        record["correctable"] = false
        record["requiresLensWarp"] = false
        let saved = try JSONSerialization.data(withJSONObject: record)
        var raw = try JSONDecoder().decode(Photo.self, from: saved)
        raw.edits.lens = false
        let proxy = cache.appending(path: "\(raw.digest)-edge-1.jpg")
        try bytes.write(to: proxy, options: .withoutOverwriting)
        for edge in [640, 512, 2048] {
            let restored = try await engine.preview(raw, edge: edge)
            try expect(restored.width > 0 && engine.cachedPreview(raw, edge: edge) == nil &&
                       raw.retryPreviewOnReconnect(edge: edge), "offline RAW without a lens toggle borrows the import proxy at \(edge)")
        }
        var required = raw
        required.requiresLensWarp = true
        try await expectError("mandatory lens correction cannot substitute for a lens-off preview") {
            _ = try await engine.preview(required, edge: 640)
        }
        required.requiresLensWarp = nil
        try await expectError("unknown lens correction cannot substitute for a lens-off preview") {
            _ = try await engine.preview(required, edge: 640)
        }
        var q3 = record
        q3["width"] = 9520
        q3["height"] = 6336
        q3["camera"] = "LEICA Q3"
        var special = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: q3))
        special.edits.lens = false
        try bytes.write(to: cache.appending(path: "\(raw.digest)-optics.jpg"))
        try await expectError("a corrected Q3 proxy cannot substitute for lens-off") {
            _ = try await engine.preview(special, edge: 640)
        }
        record["correctable"] = true
        var capable = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        capable.edits.lens = false
        try await expectError("a correctable RAW cannot borrow the other lens mode") {
            _ = try await engine.preview(capable, edge: 640)
        }
        record["width"] = 4000
        record["height"] = 3000
        var unversioned = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(unversioned.retryFailedThumbnail(edge: 640, failedAt: 7, revision: 8) &&
                   !unversioned.retryFailedThumbnail(edge: 640, failedAt: 8, revision: 8) &&
                   !unversioned.retryFailedThumbnail(edge: 640, failedAt: nil, revision: 8) &&
                   !photo.retryFailedThumbnail(edge: 640, failedAt: 7, revision: 8),
                   "only failed RAW thumbnails retry after a new audit")
        unversioned.edits.lens = false
        try bytes.write(to: cache.appending(path: "\(raw.digest)-1.jpg"), options: .withoutOverwriting)
        try await expectError("a missing lens-off proxy cannot be replaced by a correctable import preview") {
            _ = try await engine.preview(unversioned, edge: 640)
        }
        try expect(unversioned.retryPreviewOnReconnect(edge: 640) &&
                   !unversioned.retryPreviewOnReconnect(edge: 640, original: true),
                   "lens-off RAW without a proxy revision retries on reconnect and Before keeps the import proxy")
        let legacy = cache.appending(path: "\(raw.digest)-0.jpg")
        try fixture(at: legacy, stripes: false)
        let q3Preview = Imaging(previews: cache)
        let fallback = try await q3Preview.preview(special, edge: 640)
        try expect(fallback.width > 0 && q3Preview.cachedPreview(special, edge: 640) == nil &&
                   special.retryPreviewOnReconnect(edge: 640),
                   "an older lens-off Q3 preview is temporary while disconnected")
        // Older previews are listed once, when the app first needs one.
        let reopened = Imaging(previews: cache)
        let matching = try await reopened.preview(capable, edge: 640)
        let preferred = try await reopened.preview(raw, edge: 640)
        try expect(try pixels(matching) == pixels(preferred), "a matching older lens mode takes priority")

        let damaged = cache.appending(path: "\(raw.digest)-edge-0.jpg")
        raw.edits.basic = BasicEdits()
        raw.edits.basic?.profile = .mono
        capable.edits = raw.edits
        for edge in [640, 512, 2048] {
            let exact = try await reopened.preview(capable, edge: edge)
            try Data().write(to: damaged, options: .withoutOverwriting)
            let fallback = try await reopened.preview(raw, edge: edge)
            let same = try matches(fallback, exact)
            try expect(same && reopened.cachedPreview(raw, edge: edge) == nil,
                       "damaged proxy falls back to matching older lens mode without caching at \(edge)")
            try FileManager.default.removeItem(at: damaged)
        }
        try FileManager.default.removeItem(at: legacy)
        try Data([1]).write(to: raw.url)
        try await expectError("a different mounted original cannot use the borrowed proxy") {
            _ = try await reopened.preview(raw, edge: 640)
        }
    }

    private static func cameraRecord(_ photo: Photo, camera: String, url: URL, correctable: Bool? = nil) throws -> Photo {
        guard var record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any] else {
            throw Failure("Expected a photo record.")
        }
        if let correctable { record["correctable"] = correctable }
        record["camera"] = camera
        record["url"] = url.absoluteString
        var migrated = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        migrated.edits.lens = true
        return migrated
    }

    private static func pixels(_ image: CGImage) throws -> Data {
        guard let data = image.dataProvider?.data else { throw Failure("Missing preview pixels.") }
        return data as Data
    }

    private static func matches(_ actual: CGImage, _ expected: CGImage) throws -> Bool {
        guard actual.width == expected.width, actual.height == expected.height,
              actual.bitsPerPixel == 32, expected.bitsPerPixel == 32 else { return false }
        let a = try pixels(actual), b = try pixels(expected)
        var maximum = 0, sum = 0
        for y in 0..<actual.height {
            for x in 0..<(actual.width * 4) {
                let delta = abs(Int(a[y * actual.bytesPerRow + x]) - Int(b[y * expected.bytesPerRow + x]))
                maximum = max(maximum, delta)
                sum += delta
            }
        }
        // The cached half-float intermediate adds a rounding step before
        // conversion to display RGB. No channel may move by more than one code.
        return maximum <= 1 && Double(sum) <= 0.1 * Double(actual.width * actual.height * 3)
    }

    private static func checkDetailSupport(_ photo: Photo, folder: URL) throws {
        let xmp = folder.appending(path: "ZeroDetail.xmp")
        let xml = """
        <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"
                         c:Sharpness="0" c:LuminanceSmoothing="0" c:ColorNoiseReduction="0"/>
        </r:RDF>
        """
        try Data(xml.utf8).write(to: xmp)
        guard let preset = Preset.discover(in: [xmp]).presets.first, let filter = CIRAWFilter(imageURL: photo.url)
        else { throw Failure("Missing RAW detail fixture.") }
        let report = preset.support(on: photo)
        for (field, available) in [("Sharpness", filter.isSharpnessSupported),
                                   ("LuminanceSmoothing", filter.isLuminanceNoiseReductionSupported),
                                   ("ColorNoiseReduction", filter.isColorNoiseReductionSupported)] {
            try expect(report.supported.contains(field) == available && report.unsupported.contains(field) != available,
                       "RAW support follows the decoder for \(field)")
        }
    }

    private static func checkPairedExposure(_ raw: Photo, folder: URL) async throws {
        let cache = folder.appending(path: "PairCache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        let engine = Imaging(previews: cache)
        var options = ExportOptions()
        options.longEdge = 640
        let sibling = raw.url.deletingPathExtension().appendingPathExtension("jpg")
        let thumbnail = try await engine.preview(raw, edge: 640)
        try await engine.writeRenderedJPEG(thumbnail, to: sibling, options: options)
        var jpeg = try await engine.ingest(sibling)
        jpeg.edits.colour = ColourEdits()
        jpeg.edits.colour?.blending = 65
        var edited = raw
        edited.edits.exposure = 1
        func rendered(_ selection: [Photo], prefix: String) async throws -> Data {
            var settings = options
            settings.prefix = prefix
            let items = try settings.plan(selection)
            guard items.count == 1 else { throw Failure("Expected a paired delivery.") }
            let report = try await engine.deliver(items[0], folder: folder, options: settings)
            guard let output = report.renderedJPEG else { throw Failure("Expected a rendered JPEG.") }
            return try Data(contentsOf: output.verifiedURL())
        }
        let neutral = try await rendered([raw], prefix: "neutral")
        let direct = try await rendered([edited], prefix: "direct")
        let paired = try await rendered([jpeg, edited], prefix: "paired")
        let unchanged = try await rendered([jpeg], prefix: "unchanged")
        try expect(paired == direct && paired != unchanged && paired != neutral,
                   "paired delivery matches the edited RAW instead of the neutral RAW or JPEG")

        // Resetting a centred crop through Auto Sync leaves a sibling's pan unchanged.
        var square = Edits()
        square.crop = .square
        jpeg.edits = square
        jpeg.edits.centerX = 0.8
        jpeg.edits.sync(from: square, to: Edits())
        let reset = try await rendered([edited, jpeg], prefix: "reset")
        try expect(reset == direct, "a stored pan with no crop keeps the edited RAW in paired delivery")

        jpeg.edits = Edits()
        jpeg.edits.framing = CropFraming(rect: [0, 0, 1, 1], angle: 0)
        let fullFrame = try await rendered([jpeg], prefix: "fullFrame")
        let fullPair = try await rendered([jpeg, edited], prefix: "fullPair")
        try expect(jpeg.edits.framing != nil && fullFrame == unchanged && fullPair == direct,
                   "full-frame imported JPEG crop leaves the edited RAW in paired delivery")

        guard let framing = CropFraming(rect: [0.1, 0.2, 0.8, 0.9], angle: 0) else {
            throw Failure("Invalid paired crop.")
        }
        var framed = Edits(), rotated = Edits()
        framed.framing = framing
        rotated.turns = 1
        for (label, edits) in [("square", square), ("framed", framed), ("rotated", rotated)] {
            jpeg.edits = edits
            let expected = try await rendered([jpeg], prefix: label)
            let result = try await rendered([jpeg, edited], prefix: label + "pair")
            try expect(result == expected && result != direct, "paired delivery preserves the \(label) JPEG")
        }

        for (label, width, orientation, ratio) in [("exact", 300, 1, Crop.classic),
                                                   ("portrait", 300, 6, .classicPortrait),
                                                   ("trim", 301, 1, .classic)] {
            try FileManager.default.removeItem(at: sibling)
            guard let image = thumbnail.cropping(to: CGRect(x: 0, y: 0, width: width, height: 200)),
                  let destination = CGImageDestinationCreateWithURL(sibling as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw Failure("Cannot create paired crop fixture.") }
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw Failure("Cannot write paired crop fixture.") }
            jpeg = try await engine.ingest(sibling)
            let original = try await rendered([jpeg], prefix: label + "original")
            jpeg.edits.crop = ratio
            let cropped = try await rendered([jpeg], prefix: label + "crop")
            let pair = try await rendered([edited, jpeg], prefix: label + "pair")
            if width == 300 {
                try expect(cropped == original && pair == direct, "matching \(label) JPEG ratio keeps the edited RAW")
            } else {
                try expect(cropped != original && pair == cropped, "a one-pixel JPEG crop wins paired delivery")
            }
        }
    }

    private static func rawPreviewChecks(input: URL, folder: URL) async throws {
        let manager = FileManager.default
        let cache = folder.appending(path: "RawCache")
        try manager.createDirectory(at: cache, withIntermediateDirectories: false)
        let source = folder.appending(path: "Chart.dng")
        let bytes = try Data(contentsOf: input)
        try bytes.write(to: source, options: .withoutOverwriting)
        let engine = Imaging(previews: cache)
        let neutral = try await engine.ingest(source)
        guard neutral.camera == "Silvergrain Synthetic Bayer 1" else {
            throw Failure("Use a chart from Scripts/synthetic_dng.py.")
        }

        try await checkPairedExposure(neutral, folder: folder)
        try checkDetailSupport(neutral, folder: folder)

        func proxies() throws -> [String: Data] {
            let files = try manager.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
            return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        }
        let initial = try proxies()
        try expect(initial.count == 1, "RAW import creates one neutral proxy")
        let baseline = Imaging(previews: cache)
        let xmp = folder.appending(path: "Detail.xmp")
        let xml = """
        <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/" c:Sharpness="0"/>
        </r:RDF>
        """
        try Data(xml.utf8).write(to: xmp)
        guard let zero = Preset.discover(in: [xmp]).presets.first else { throw Failure("Missing detail preset.") }
        var unsharpened = neutral
        zero.apply(to: &unsharpened)
        for edge in [2048, 512] {
            let expected = try await rawReference(engine: engine, photo: unsharpened, edge: edge, disableSharpening: true)
            let actual = try await engine.preview(unsharpened, edge: edge)
            let before = try await engine.preview(unsharpened, edge: edge, original: true)
            let untouched = try await baseline.preview(neutral, edge: edge)
            try expect(try matches(actual, expected) && pixels(before) == pixels(untouched),
                       "XMP zero uses direct RAW preview and preserves Before at edge \(edge)")
        }
        var exposed = unsharpened
        exposed.edits.exposure = 1
        let expected = try await rawReference(engine: engine, photo: exposed, edge: 2048, disableSharpening: true)
        let actual = try await engine.preview(exposed, edge: 2048)
        try expect(try matches(actual, expected), "RAW exposure keeps explicit zero sharpening")
        let colorXML = xml.replacingOccurrences(of: "Sharpness", with: "ColorNoiseReduction")
        try Data(colorXML.utf8).write(to: xmp)
        guard let color = Preset.discover(in: [xmp]).presets.first else { throw Failure("Missing colour noise preset.") }
        var noColorNoise = neutral
        color.apply(to: &noColorNoise)
        var both = noColorNoise
        zero.apply(to: &both)
        for edge in [2048, 512] {
            for (frame, sharp) in [(noColorNoise, false), (both, true)] {
                let fresh = try await rawReference(engine: engine, photo: frame, edge: edge,
                                                   disableSharpening: sharp, disableColorNoiseReduction: true)
                let preview = try await engine.preview(frame, edge: edge)
                try expect(try matches(preview, fresh), "zero RAW colour noise at edge \(edge), zero sharpening \(sharp)")
            }
        }
        let lumaXML = xml.replacingOccurrences(of: "Sharpness", with: "LuminanceSmoothing")
        try Data(lumaXML.utf8).write(to: xmp)
        guard let luma = Preset.discover(in: [xmp]).presets.first else { throw Failure("Missing luminance preset.") }
        var allDetail = both
        luma.apply(to: &allDetail)
        for edge in [2048, 512] {
            try expect(engine.cachedPreview(allDetail, edge: edge) == nil, "luminance override invalidates display cache")
            let reference = try await rawReference(engine: engine, photo: allDetail, edge: edge,
                                                   disableSharpening: true, disableColorNoiseReduction: true,
                                                   disableLuminanceNoiseReduction: true)
            let preview = try await engine.preview(allDetail, edge: edge)
            let before = try await engine.preview(allDetail, edge: edge, original: true)
            let untouched = try await baseline.preview(neutral, edge: edge)
            try expect(try matches(preview, reference) && pixels(before) == pixels(untouched),
                       "RAW detail overrides preserve Before at edge \(edge)")
        }
        both.edits.exposure = 1
        let fresh = try await rawReference(engine: engine, photo: both, edge: 2048,
                                           disableSharpening: true, disableColorNoiseReduction: true)
        let combined = try await engine.preview(both, edge: 2048)
        try expect(try matches(combined, fresh), "RAW exposure preserves both detail overrides")
        let geometry = try await engine.preview(both, edge: 512, geometryOnly: true)
        let normal = try await rawReference(engine: engine, photo: both, edge: 512)
        try expect(try matches(geometry, normal), "geometry preview skips both RAW detail overrides")
        var edited = neutral
        for ev in [-0.01, 0, 0.01] {
            edited.edits.exposure = ev
            for edge in [2048, 512] {
                let expected = try await rawReference(engine: engine, photo: edited, edge: edge)
                let actual = try await engine.preview(edited, edge: edge)
                try expect(try matches(actual, expected), "continuous RAW preview at \(ev) EV and edge \(edge)")
            }
        }
        for ev in [1.0, -1.0] {
            edited.edits.exposure = ev
            for edge in [2048, 512] {
                let expected = try await rawReference(engine: engine, photo: edited, edge: edge)
                let actual = try await engine.preview(edited, edge: edge)
                try expect(try matches(actual, expected),
                           "RAW preview applies \(ev) EV once at decode for edge \(edge)")
                var contrast = edited
                contrast.edits.contrast = 1.25
                let adjusted = try await engine.preview(contrast, edge: edge)
                let fresh = try await rawReference(engine: engine, photo: contrast, edge: edge)
                try expect(try matches(adjusted, fresh) && pixels(adjusted) != pixels(actual),
                           "downstream edits reuse the correct RAW exposure at edge \(edge)")
                let before = try await engine.preview(edited, edge: edge, original: true)
                let reset = try await baseline.preview(neutral, edge: edge)
                try expect(try pixels(before) == pixels(reset) && pixels(before) != pixels(actual),
                           "Before stays neutral at edge \(edge)")
            }
        }
        try expect(try proxies() == initial, "exposed RAW previews leave the neutral JPEG cache untouched")

        try manager.removeItem(at: source)
        let broken = folder.appending(path: "BrokenGrid")
        try manager.createDirectory(at: broken, withIntermediateDirectories: false)
        let grid = Imaging(previews: broken)
        let damaged = broken.appending(path: previewFile(neutral, "1"))
        try Data().write(to: damaged)
        try await expectError("a damaged grid preview needs the original") {
            _ = try await grid.preview(neutral, edge: 640)
        }
        // Simulate an older RAW record without a versioned proxy.
        var lensOff = try cameraRecord(neutral, camera: neutral.camera, url: source, correctable: false)
        lensOff.edits.lens = false
        lensOff.requiresLensWarp = false
        let borrowed = Imaging(previews: cache)
        _ = try await borrowed.preview(lensOff, edge: 640)
        try expect(lensOff.retryPreviewOnReconnect(edge: 640) && borrowed.cachedPreview(lensOff, edge: 640) == nil,
                   "an unversioned import proxy is temporary when the lens switch is unavailable")
        let migrated = try cameraRecord(neutral, camera: "LEICA Q3", url: source)
        let optics = Imaging(previews: cache)
        let offline = try await optics.preview(migrated, edge: 640)
        try expect(offline.width > 0 && optics.cachedPreview(migrated, edge: 640) == nil &&
                   migrated.retryPreviewOnReconnect(edge: 640) && migrated.retryPreviewOnReconnect(edge: 2048, original: true),
                   "offline Q3 proxy stays visible and retries when reconnected")

        let cold = Imaging(previews: cache)
        try expect(neutral.retryPreviewOnReconnect(edge: 512) && neutral.retryPreviewOnReconnect(edge: 2048, original: true) &&
                   !neutral.retryPreviewOnReconnect(edge: 640), "neutral Develop and Before retry the RAW on reconnect")
        for edge in [2048, 512] {
            _ = try await cold.preview(neutral, edge: edge)
            try expect(cold.cachedPreview(neutral, edge: edge) == nil, "offline neutral proxy is temporary at edge \(edge)")
        }
        _ = try await cold.preview(unsharpened, edge: 2048)
        try expect(cold.cachedPreview(unsharpened, edge: 2048) == nil, "offline sharpening fallback stays uncached")
        _ = try await cold.preview(noColorNoise, edge: 512)
        try expect(cold.cachedPreview(noColorNoise, edge: 512) == nil, "offline colour noise fallback stays uncached")
        for edge in [2048, 512] {
            let fallback = try await cold.preview(edited, edge: edge)
            let before = try await cold.preview(edited, edge: edge, original: true)
            try expect(try pixels(fallback) != pixels(before) && cold.cachedPreview(edited, edge: edge) == nil,
                       "offline RAW exposure remains visible without caching a substitute at edge \(edge)")
        }
        try bytes.write(to: source, options: .withoutOverwriting)
        let recovered = try await grid.preview(neutral, edge: 640)
        let originalGrid = try await engine.preview(neutral, edge: 640)
        try expect(try matches(recovered, originalGrid) && grid.cachedPreview(neutral, edge: 640) === recovered &&
                   !Data(contentsOf: damaged).isEmpty, "reconnected RAW restores a damaged grid preview")
        for (frame, edge) in [(unsharpened, 2048), (noColorNoise, 512)] {
            let restored = try await cold.preview(frame, edge: edge)
            let expected = try await engine.preview(frame, edge: edge)
            try expect(try matches(restored, expected), "reconnected RAW restores zero-EV detail at edge \(edge)")
        }
        for edge in [2048, 512] {
            let restored = try await cold.preview(edited, edge: edge)
            let expected = try await rawReference(engine: cold, photo: edited, edge: edge)
            try expect(try matches(restored, expected) && cold.cachedPreview(edited, edge: edge) === restored,
                       "reconnected RAW replaces the offline approximation at edge \(edge)")
        }
        try expect(try proxies() == initial, "reconnecting preserves the neutral RAW proxy")
        let regenerated = try await borrowed.preview(lensOff, edge: 640)
        try expect(borrowed.cachedPreview(lensOff, edge: 640) === regenerated &&
                   manager.fileExists(atPath: cache.appending(path: previewFile(neutral, "0")).path),
                   "reconnected RAW regenerates a matching lens-off proxy")
        let updated = try await optics.preview(migrated, edge: 640)
        try expect(optics.cachedPreview(migrated, edge: 640) === updated &&
                   manager.fileExists(atPath: cache.appending(path: previewFile(migrated, "optics")).path),
                   "reconnected Q3 regenerates its corrected preview under a separate key")

        // Only the previous lens-corrected proxy is available offline.
        let nikon = try cameraRecord(neutral, camera: "NIKON ZR", url: folder.appending(path: "Offline.NEF"))
        let previous = folder.appending(path: "Previous")
        try manager.createDirectory(at: previous, withIntermediateDirectories: false)
        let key = previewFile(nikon, "optics")
        try manager.copyItem(at: cache.appending(path: key), to: previous.appending(path: key))
        let disconnected = Imaging(previews: previous)
        let tile = try await disconnected.preview(nikon, edge: 640)
        try expect(tile.width > 0 && disconnected.cachedPreview(nikon, edge: 640) == nil &&
                   nikon.retryPreviewOnReconnect(edge: 640),
                   "offline ZR retains its optics proxy without caching it as the new correction")
    }

    private static func rawReference(engine: isolated Imaging, photo: Photo, edge: Int,
                                     disableSharpening: Bool = false, disableColorNoiseReduction: Bool = false,
                                     disableLuminanceNoiseReduction: Bool = false) throws -> CGImage {
        guard let filter = CIRAWFilter(imageURL: photo.url) else { throw Failure("Cannot open test DNG.") }
        filter.exposure += Float(photo.edits.exposure)
        if filter.isLensCorrectionSupported { filter.isLensCorrectionEnabled = photo.edits.lens }
        if disableSharpening, filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        if disableLuminanceNoiseReduction, filter.isLuminanceNoiseReductionSupported {
            filter.luminanceNoiseReductionAmount = 0
        }
        if disableColorNoiseReduction, filter.isColorNoiseReductionSupported { filter.colorNoiseReductionAmount = 0 }
        guard let output = filter.outputImage else { throw Failure("Cannot develop test DNG.") }
        // Scale only after decoding, as in a full-size export.
        var remaining = photo.edits
        remaining.exposure = 0
        return try engine.render(output, edits: remaining, edge: edge)
    }
}
