import CoreGraphics
import Foundation
import Grain
import ImageIO
import UniformTypeIdentifiers

@main struct Checks {
    static func expect(_ ok: Bool, _ label: String) throws {
        guard ok else { throw Failure("FAIL \(label)") }
        print("PASS", label)
    }

    static func expectError(_ label: String, isolation: isolated (any Actor)? = #isolation,
                            _ operation: () async throws -> Void) async throws {
        do { try await operation() }
        catch { print("PASS", label); return }
        throw Failure("FAIL \(label)")
    }

    static func fixture(at url: URL, stripes: Bool) throws {
        let context = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.3, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        if stripes {
            context.setFillColor(gray: 0.1, alpha: 1)
            for x in stride(from: 0, to: 900, by: 20) {
                context.fill(CGRect(x: x, y: 0, width: 10, height: 600))
            }
        }
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let metadata: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.01,
                                            kCGImagePropertyExifDateTimeOriginal: "2026:04:20 05:12:09"]
        ]
        CGImageDestinationAddImage(destination, context.makeImage()!, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("Fixture creation failed") }
    }

    static func run() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let card = root.appending(path: "DCIM")
        let out = root.appending(path: "Output")
        for dir in [card, out] { try manager.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: root) }
        let library = try Catalogue(at: root.appending(path: ".library"))
        let engine = Imaging(previews: library.previews)
        let input = card.appending(path: "sample.JPG")
        let flat = card.appending(path: "plain.jpg")
        try fixture(at: input, stripes: true)
        try fixture(at: flat, stripes: false)
        // Simulate a Lightroom JPEG with a Camera Raw packet in APP1.
        let packet = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+1.23"/>
        </rdf:RDF></x:xmpmeta>
        """
        let payload = Data(("http://ns.adobe.com/xap/1.0/\0" + packet).utf8)
        var original = try Data(contentsOf: input)
        let header = Data([0xff, 0xe1, UInt8((payload.count + 2) >> 8), UInt8(truncatingIfNeeded: payload.count + 2)])
        original.insert(contentsOf: header + payload, at: 2)
        try original.write(to: input)
        let tagged = CGImageSourceCreateWithURL(input as CFURL, nil)!
        try expect(CGImageSourceCopyMetadataAtIndex(tagged, 0, nil).flatMap {
            CGImageMetadataCopyStringValueWithPath($0, nil, "crs:Exposure2012" as CFString)
        } != nil, "fixture contains readable Develop metadata")
        for path in CommandLine.arguments.dropFirst() {
            let sample = try await engine.ingest(URL(fileURLWithPath: path))
            print("Sample", sample.format, sample.width, sample.height, sample.tags)
        }
        try Data([0, 1]).write(to: card.appending(path: "file.txt"))
        let files = try await engine.files(in: [root, input])
        try expect(files.count == 2, "recursive scan ignores unrelated files and overlapping paths")
        var photo = try await engine.ingest(input)
        try timeChecks(photo)
        try await cardChecks()
        try await filterChecks(photo, engine: engine)
        try await projectChecks(photo, root: root)
        try await backupChecks(root: root)
        try await presetChecks(photo, engine: engine)
        try curveChecks()
        try colourChecks()
        try await grayMixerPixelChecks(engine: engine)
        try await finishingChecks(engine: engine)
        try syncChecks()
        try sliderChecks()
        try layoutChecks()
        try await shortcutChecks()
        try await previewIdentityChecks(root: root)
        try await renderingChecks(root: root)
        try await comparisonTIFFChecks(photo, engine: engine, root: root)
        try await proRAWChecks(photo, engine: engine, root: root)
        try await profileTIFFChecks(photo, engine: engine, root: root)
        try await matchedExportChecks(photo, engine: engine, root: root)
        try await identityReplayChecks(root: root)
        try await originalAuditChecks(root: root)
        try await discoveryChecks(root: root)
        try await folderRecoveryChecks(photo, root: root)
        try await moveReviewChecks(photo, root: root)
        try await relocationChecks(photo, root: root)
        try await shootReplayChecks(root: root)
        try await basicChecks(photo, engine: engine)
        try await importChecks(root: root, engine: engine)
        let plain = try await engine.ingest(flat)
        let person = out.appending(path: "Photographer")
        try manager.createDirectory(at: person, withIntermediateDirectories: true)
        let batch = try await ImportBatch(engine: engine, destination: person, photographer: "Alex", library: [])
        let credited = try await batch.add(input)
        try expect(credited?.photographer == "Alex" && credited?.matches("Alex") == true, "assign and search photographer")
        try expect(try await batch.add(input) == nil, "repeated source in same batch")
        let renamed = card.appending(path: "renamed.jpg")
        try manager.copyItem(at: input, to: renamed)
        let next = try await ImportBatch(engine: engine, destination: person, photographer: "", library: [])
        try expect(try await next.add(renamed) == nil, "renamed duplicate in uncatalogued destination")
        let other = root.appending(path: "Other")
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        let conflict = other.appending(path: input.lastPathComponent)
        try manager.copyItem(at: flat, to: conflict)
        try await expectError("different image with same name") { _ = try await next.add(conflict) }
        try expect(try Data(contentsOf: person.appending(path: input.lastPathComponent)) == original, "destination unchanged on conflict")
        let reference = try await ImportBatch(engine: engine, destination: nil, photographer: "", library: [photo])
        try expect(try await reference.add(input) == nil, "repeated in-place import")
        try expect(try await reference.add(renamed)?.digest == photo.digest, "different in-place paths remain reviewable")
        let copy = try await engine.ingest(input, copyTo: root)
        try expect(try Data(contentsOf: copy.url) == original && copy.digest == photo.digest && plain.digest != photo.digest,
                   "copy from card and exact duplicate detection")
        try await expectError("copy collision") { _ = try await engine.ingest(input, copyTo: root) }
        try expect(photo.focus > plain.focus, "edge detail ranks above a flat frame")
        try expect(photo.camera == "Test Camera" && photo.matches("camera sample") && photo.settings.contains("1/100"), "EXIF and search")
        print("Vision labels for synthetic stripes", photo.tags)
        try library.save([photo, plain, copy])
        photo.edits.exposure = 0.7
        photo.edits.warmth = 300
        photo.edits.saturation = 0.8
        photo.edits.contrast = 1.1
        photo.edits.crop = .square
        photo.rating = 4
        photo.flag = .pick
        photo.albums.insert("Trip")
        try library.save([photo])
        let reopened = try Catalogue(at: root.appending(path: ".library")).load()
        try expect(reopened.count == 3 && reopened.first?.edits == photo.edits && reopened.first?.rating == 4
                   && reopened.first?.flag == .pick && reopened.first?.matches("trip") == true, "catalogue round trip and upsert")
        let preview = try await engine.preview(photo, edge: 500)
        try expect(preview.width == preview.height, "edited preview crop")
        let before = try await engine.preview(photo, edge: 500, original: true)
        try expect(before.width == 500 && before.height == 333, "original preview bypasses edits")
        var options = ExportOptions()
        options.prefix = "trip"
        options.longEdge = 300
        func deliver(_ item: Photo, _ settings: ExportOptions) async throws -> DeliveryReport {
            let plan = try settings.plan([item])
            return try await engine.deliver(plan[0], folder: out, options: settings)
        }
        let initial = try await deliver(photo, options)
        guard let result = initial.written.first else { throw Failure("Expected JPEG output") }
        let rendered = try await engine.ingest(result)
        try expect(result.lastPathComponent == "trip-0001.jpg" && rendered.width == 300 && rendered.height == 300,
                   "JPEG resize and numbered filename")
        try expect(rendered.camera.isEmpty, "export drops source metadata")
        let encoded = try Data(contentsOf: result)
        try expect(encoded.range(of: Data("camera-raw-settings".utf8)) == nil &&
                   encoded.range(of: Data("Exposure2012".utf8)) == nil, "JPEG omits embedded Develop settings")
        let siblings = try manager.contentsOfDirectory(at: card, includingPropertiesForKeys: nil)
        try expect(!siblings.contains { ["xmp", "acr"].contains($0.pathExtension.lowercased()) },
                   "catalogue edits create no sidecars")
        try expect(try await deliver(photo, options).skipped.count == 1, "no overwrite")
        var curved = photo
        var curve = CurveEdits()
        curve.composite.place(CurvePoint(0.5, 0.85))
        curved.edits.curves = curve
        try expect(try await engine.preview(curved, edge: 500).dataProvider?.data != preview.dataProvider?.data,
                   "point curve changes preview")
        var curveOptions = options
        curveOptions.prefix = "curve"
        guard let curveFile = try await deliver(curved, curveOptions).written.first else {
            throw Failure("Expected curve export")
        }
        try expect(try Data(contentsOf: curveFile) != encoded, "point curve changes JPEG export")
        options.prefix = "../escape"
        try await expectError("no path traversal") { _ = try options.plan([photo]) }
        try expect(try Data(contentsOf: input) == original, "original bytes preserved")
        options = ExportOptions()
        photo.edits = Edits()
        photo.edits.turns = 1
        guard let rotated = try await deliver(photo, options).written.first else { throw Failure("Expected rotated JPEG") }
        let rotatedPhoto = try await engine.ingest(rotated)
        try expect(rotatedPhoto.width == 600 && rotatedPhoto.height == 900, "full-size rotation")
        try await checkDelivery(engine: engine, jpeg: photo, plain: plain, folder: out, other: other)
        try Data([1, 2]).write(to: flat)
        try expect(try await deliver(plain, options).failed.count == 1, "changed source")
        try await expectError("invalid source") { _ = try await engine.ingest(flat) }
        try manager.removeItem(at: input)
        let cached = try await engine.preview(photo, edge: 300)
        try expect(cached.height == 300, "cached preview survives disconnected source")
        options.prefix = "offline"
        try expect(try await deliver(photo, options).failed.count == 1, "missing original")
    }

    // Use opaque bytes under RAW extensions to exercise copying without claiming a RAW decode.
    static func checkDelivery(engine: Imaging, jpeg: Photo, plain: Photo, folder: URL, other: URL) async throws {
        func standIn(_ source: Photo, at url: URL) throws -> Photo {
            try FileManager.default.copyItem(at: source.url, to: url)
            let data = try JSONEncoder().encode(source)
            guard var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure("Expected a photo record")
            }
            fields["url"] = url.absoluteString
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fields))
        }

        let dng = try standIn(jpeg, at: jpeg.url.deletingPathExtension().appendingPathExtension("DNG"))
        let cr3 = try standIn(plain, at: other.appending(path: "sample.CR3"))
        try await checkJPEGSize(engine: engine, jpeg: jpeg, dng: dng, folder: folder)
        try await checkResizeBorders(engine: engine, flat: plain, folder: folder)
        var options = ExportOptions()
        options.format = .raw
        let rawPlan = try options.plan([plain, dng, cr3])
        try expect(rawPlan.map(\.filenames) == [[], ["sample.DNG"], ["sample-2.CR3"]], "duplicate stems on two cards")
        let skipped = try await engine.deliver(rawPlan[0], folder: folder, options: options)
        try expect(skipped.skipped.count == 1 && skipped.written.isEmpty, "JPEG-only frame skipped in RAW mode")
        let raw = try await engine.deliver(rawPlan[2], folder: folder, options: options)
        try expect(try raw.written.count == 1 && Data(contentsOf: raw.written[0]) == Data(contentsOf: cr3.url),
                   "unchanged CR3 stand-in")
        options.format = .both
        options.prefix = "pair"
        options.longEdge = 360
        let plan = try options.plan([dng, jpeg, plain])
        try expect(plan.map(\.filenames) == [["pair-0001.jpg", "pair-0001.DNG"], ["pair-0002.jpg"]], "pair selected siblings once")
        var numbering = options
        numbering.padSequence = false
        numbering.startNumber = 9
        try expect(try numbering.plan([dng, jpeg, plain]).map(\.filenames) ==
                   [["pair-9.jpg", "pair-9.DNG"], ["pair-10.jpg"]], "custom sequence advances once per delivery")
        numbering.startNumber = 0
        try await expectError("reject zero start number") { _ = try numbering.plan([plain]) }
        numbering.startNumber = .max
        try await expectError("reject batch sequence overflow") { _ = try numbering.plan([jpeg, plain]) }
        let pair = try await engine.deliver(plan[0], folder: folder, options: options)
        try expect(try raw.renderedJPEG == nil && pair.renderedJPEG?.verifiedURL() == pair.written[0],
                   "only the rendered JPEG in a pair can be opened after export")
        try expect(try pair.written.count == 2 && Data(contentsOf: pair.written[1]) == Data(contentsOf: dng.url),
                   "paired DNG stand-in unchanged")
        let made = try await engine.ingest(pair.written[0])
        try expect(made.width == 240 && made.height == 360, "paired JPEG retains rotation and resize")
        let repeated = try await engine.deliver(plan[0], folder: folder, options: options)
        try expect(repeated.skipped.count == 2 && repeated.written.isEmpty && repeated.renderedJPEG == nil,
                   "existing pairs stay out of post-processing")
        let single = try await engine.deliver(plan[1], folder: folder, options: options)
        try expect(single.written.count == 1 && single.skipped.count == 1, "JPEG-only capture in both mode")
        guard let rendered = single.renderedJPEG else { throw Failure("Missing rendered JPEG") }
        try Data([5]).write(to: single.written[0], options: .atomic)
        try await expectError("a replaced JPEG is never sent to a post-processor") { _ = try rendered.verifiedURL() }
        options.prefix = "changed"
        try Data([9]).write(to: dng.url)
        // The changed RAW gives a deterministic failure if pairing correctly
        // chooses the only edited sibling, regardless of selection order.
        let xmp = folder.appending(path: "Pair.xmp")
        let xml = """
        <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/" c:ColorNoiseReduction="0"/>
        </r:RDF>
        """
        try Data(xml.utf8).write(to: xmp)
        guard let preset = Preset.discover(in: [xmp]).presets.first else { throw Failure("Missing paired preset.") }
        var negative = dng, renderedSibling = jpeg
        negative.edits = Edits()
        renderedSibling.edits = Edits()
        preset.apply(to: &negative)
        preset.apply(to: &renderedSibling)
        try expect(renderedSibling.edits == Edits() && negative.edits != Edits(), "only the RAW has a detail edit")
        var paired = ExportOptions()
        paired.prefix = "detail"
        for pair in [[negative, renderedSibling], [renderedSibling, negative]] {
            let planned = try paired.plan(pair)
            let report = try await engine.deliver(planned[0], folder: folder, options: paired)
            try expect(planned.count == 1 && report.failed.count == 1 && report.written.isEmpty,
                       "zero detail preset keeps edited RAW as the paired render source")
        }
        // Radius is shared, but an explicit zero sharpness only changes RAW decoding.
        // Presets often retain subordinate controls even when the effect is off.
        let inactive = """
        <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"
            c:Sharpness="0" c:SharpenRadius="2" c:LuminanceNoiseReductionDetail="75"
            c:ColorNoiseReductionSmoothness="30" c:ColorGradeShadowHue="120"
            c:ParametricShadowSplit="20" c:VignetteMidpoint="60"
            c:PostCropVignetteFeather="25" c:GrainSize="55"/>
        </r:RDF>
        """
        try Data(inactive.utf8).write(to: xmp)
        guard let dormant = Preset.discover(in: [xmp]).presets.first else { throw Failure("Missing preset.") }
        negative.edits = Edits()
        dormant.apply(to: &negative)
        dormant.apply(to: &renderedSibling)
        try expect(renderedSibling.edits.modifiedGroups == [.sharpening, .luminanceNoise, .colorNoise,
                    .grading, .parametricCurve, .lensVignette, .vignette, .grain],
                   "inactive controls stay available for sync")
        for pair in [[negative, renderedSibling], [renderedSibling, negative]] {
            let item = try paired.plan(pair)
            let report = try await engine.deliver(item[0], folder: folder, options: paired)
            try expect(item.count == 1 && report.failed.count == 1 && report.written.isEmpty,
                       "inactive JPEG controls preserve the RAW decoder edit")
        }
        renderedSibling.edits.colour?.grading["Shadows"]?.saturation = 20
        paired.prefix = "graded"
        let graded = try paired.plan([negative, renderedSibling])
        let delivered = try await engine.deliver(graded[0], folder: folder, options: paired)
        try expect(delivered.failed.isEmpty && delivered.written.count == 1, "active grading gives the JPEG priority")
        renderedSibling.edits = Edits()
        paired.prefix = "reset"
        let recipe = """
        <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"
            c:Exposure2012="0" c:Contrast2012="0" c:Highlights2012="0" c:Shadows2012="0"
            c:Whites2012="0" c:Blacks2012="0" c:Clarity2012="0" c:Texture="0" c:Dehaze="0"
            c:Vibrance="0" c:Saturation="0" c:Sharpness="0" c:LuminanceSmoothing="0"
            c:ColorNoiseReduction="0" c:LensProfileEnable="0" c:AutoLateralCA="0"
            c:ProcessVersion="15.4" c:CameraProfile="Adobe Standard" c:WhiteBalance="As Shot"/>
        </r:RDF>
        """
        try Data(recipe.utf8).write(to: xmp)
        guard let reset = Preset.discover(in: [xmp]).presets.first else { throw Failure("Missing neutral preset.") }
        negative.edits = Edits()
        reset.apply(to: &negative)
        reset.apply(to: &renderedSibling)
        for pair in [[negative, renderedSibling], [renderedSibling, negative]] {
            let planned = try paired.plan(pair)
            let report = try await engine.deliver(planned[0], folder: folder, options: paired)
            try expect(planned.count == 1 && report.failed.count == 1 && report.written.isEmpty,
                       "full neutral recipe keeps edited RAW as the paired render source")
        }
        renderedSibling.edits.exposure = 1
        let editedPair = try paired.plan([negative, renderedSibling])
        let preferred = try await engine.deliver(editedPair[0], folder: folder, options: paired)
        try expect(preferred.failed.isEmpty && preferred.written.count == 1, "edited JPEG retains priority")
        negative.edits = Edits()
        negative.edits.lens = false
        negative.edits.vibrance = 0
        renderedSibling.edits = Edits()
        paired.prefix = "inert"
        let inertPair = try paired.plan([negative, renderedSibling])
        let inert = try await engine.deliver(inertPair[0], folder: folder, options: paired)
        try expect(inert.failed.isEmpty && inert.written.count == 1, "inert RAW settings preserve the JPEG preference")
        var mix = ColourEdits()
        mix.setGrayMixer("Blue", value: -35)
        negative.edits = Edits()
        negative.edits.colour = mix
        paired.prefix = "colour-mix"
        let colourPair = try paired.plan([negative, renderedSibling])
        let colour = try await engine.deliver(colourPair[0], folder: folder, options: paired)
        try expect(colour.failed.isEmpty && colour.written.count == 1, "dormant B&W Mix on RAW keeps the colour JPEG")
        negative.edits.basic = BasicEdits()
        negative.edits.basic?.profile = .mono
        renderedSibling.edits.colour = mix
        paired.prefix = "mono-mix"
        let monoPair = try paired.plan([renderedSibling, negative])
        let mono = try await engine.deliver(monoPair[0], folder: folder, options: paired)
        try expect(mono.failed.count == 1 && mono.written.isEmpty, "dormant B&W Mix on JPEG keeps the Monochrome RAW")
        let changed = try options.plan([jpeg, dng])
        let partial = try await engine.deliver(changed[0], folder: folder, options: options)
        try expect(try partial.renderedJPEG?.verifiedURL() == partial.written.first && partial.written.count == 1 && partial.failed.count == 1 &&
                   !FileManager.default.fileExists(atPath: folder.appending(path: "changed-0001.DNG").path),
                   "changed RAW fails independently without publishing bad bytes")
        try FileManager.default.removeItem(at: cr3.url)
        options.prefix = "missing"
        let missing = try await engine.deliver(options.plan([cr3])[0], folder: folder, options: options)
        try expect(missing.failed.count == 2 && missing.written.isEmpty && missing.renderedJPEG == nil, "missing RAW fails both outputs")
    }

    static func checkResizeBorders(engine: Imaging, flat: Photo, folder: URL) async throws {
        var options = ExportOptions()
        var level: Int?
        for edge in [900, 512, 1] {
            options.prefix = "flat-\(edge)"
            options.longEdge = edge
            let report = try await engine.deliver(options.plan([flat])[0], folder: folder, options: options)
            guard let url = report.written.first,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw Failure("Expected a flat JPEG.")
            }
            let w = image.width, h = image.height
            var pixels = [UInt8](repeating: 0, count: w * h)
            try pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else {
                    throw Failure("Cannot sample JPEG brightness.")
                }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            let reference = level ?? Int(pixels[(h / 2) * w + w / 2])
            level = reference
            try expect(max(w, h) == edge && pixels.allSatisfy { abs(Int($0) - reference) <= 4 },
                       "flat JPEG has no bright border at \(edge) px")
        }
    }

    static func checkJPEGSize(engine: Imaging, jpeg: Photo, dng: Photo, folder: URL) async throws {
        let largest = Int.max / 1000
        try expect(ExportOptions.byteLimit(kilobytes: 1) == 1000 &&
                   ExportOptions.byteLimit(kilobytes: largest) == largest * 1000 &&
                   ExportOptions.byteLimit(kilobytes: largest + 1) == nil &&
                   ExportOptions.byteLimit(kilobytes: 0) == nil &&
                   ExportOptions.byteLimit(kilobytes: -1) == nil, "decimal JPEG limits reject invalid and overflowing sizes")

        func encode(_ prefix: String, _ settings: ExportOptions) async throws -> Data {
            var options = settings
            options.prefix = prefix
            let report = try await engine.deliver(options.plan([jpeg])[0], folder: folder, options: options)
            guard report.failed.isEmpty, let url = try report.renderedJPEG?.verifiedURL(), report.written == [url] else {
                throw Failure("Expected a rendered JPEG for \(prefix).")
            }
            return try Data(contentsOf: url)
        }

        var options = ExportOptions()
        options.longEdge = 513
        let normal = try await encode("normal", options)
        options.maxJPEGBytes = normal.count
        try expect(try await encode("exact", options) == normal, "exact byte limit preserves the requested JPEG quality")
        options.maxJPEGBytes = normal.count * 2
        try expect(try await encode("ample", options) == normal, "ample byte limit does not raise JPEG quality")

        // Derive the budget from this platform's encoder, independent of ImageIO version.
        var minimum = options
        minimum.maxJPEGBytes = nil
        minimum.quality = 0.1
        let smallest = try await encode("minimum", minimum)
        minimum.maxJPEGBytes = smallest.count - 1
        minimum.prefix = "below-floor"
        let floor = try await engine.deliver(minimum.plan([jpeg])[0], folder: folder, options: minimum)
        try expect(floor.failed.count == 1 && floor.written.isEmpty && floor.renderedJPEG == nil,
                   "JPEG size limit never lowers quality below ten percent")
        let limit = (normal.count + smallest.count) / 2
        options.maxJPEGBytes = limit
        let data = try await encode("limited", options)
        try expect(data.count <= limit && limit < normal.count, "tight JPEG limit reduces encoded size")
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure("Invalid limited JPEG.") }
        try expect(image.width == 342 && image.height == 513, "limited JPEG retains rotation and custom long edge")
        try expect(data.range(of: Data("Test Camera".utf8)) == nil &&
                   data.range(of: Data("Exposure2012".utf8)) == nil, "limited JPEG omits source camera and Develop settings")

        options.format = .both
        options.prefix = "impossible"
        options.maxJPEGBytes = 1
        let report = try await engine.deliver(options.plan([jpeg, dng])[0], folder: folder, options: options)
        try expect(report.failed.count == 1 && report.renderedJPEG == nil &&
                   !FileManager.default.fileExists(atPath: folder.appending(path: "impossible-0001.jpg").path),
                   "unattainable JPEG limit leaves no output or handoff")
        try expect(try report.written == [folder.appending(path: "impossible-0001.DNG")] &&
                   Data(contentsOf: report.written[0]) == Data(contentsOf: dng.url),
                   "paired RAW copy remains byte-identical when JPEG cannot fit")
    }

    static func main() async {
        do { try await run() }
        catch { print(error.localizedDescription); exit(1) }
    }
}
