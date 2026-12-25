import CoreImage
import Foundation
import Grain
import CoreGraphics
import ImageIO

extension Checks {
    static func basicChecks(_ photo: Photo, engine: Imaging) async throws {
        func pixels(_ photo: Photo) async throws -> Data {
            let frame = try await engine.preview(photo, edge: 512)
            guard let data = frame.dataProvider?.data else { throw Failure("Empty image.") }
            return data as Data
        }
        let reading = try await engine.meter(photo)
        try expect(reading.exposure.isFinite && reading.warmth.isFinite && reading.tint.isFinite, "scene metering")
        let sample = try await engine.meter(photo, point: CGPoint(x: 0.5, y: 0.5))
        try expect(sample.warmth.isFinite && abs(sample.tint) <= 150, "neutral sampler produces bounded controls")

        var edit = photo
        let original = try await pixels(edit)
        edit.edits.basic = BasicEdits()
        try expect(try await pixels(edit) == original, "neutral Basic settings leave pixels unchanged")
        var tone = BasicEdits()
        tone.shadows = 49
        tone.highlights = -45
        tone.whites = -10
        tone.blacks = 5
        edit.edits.basic = tone
        let adjusted = try await pixels(edit)
        try expect(adjusted != original, "tone controls affect pixels")
        tone.texture = 20
        tone.clarity = -10
        tone.dehaze = -10
        edit.edits.basic = tone
        let presence = try await pixels(edit)
        try expect(presence != adjusted, "presence controls render with tone adjustments")
        var reset = edit
        reset.edits.reset(.presence)
        try expect(try await pixels(reset) == adjusted, "reset Presence restores the tone-only preview")
        reset.edits.reset(.tone)
        try expect(reset.edits == Edits(), "resetting both groups clears empty Basic settings")
        try expect(try await pixels(reset) == original, "resetting both groups restores the original preview")
        try basicGroupChecks(tone)
        tone.profile = .mono
        edit.edits.basic = tone
        let mono = try await pixels(edit)
        try expect(mono != presence && abs(Int(mono[0]) - Int(mono[2])) < 2, "monochrome output")
        edit.edits.contrast = 1.15
        let contrast = try await pixels(edit)
        try expect(contrast != mono, "Monochrome retains contrast")
        edit.edits.vibrance = 1
        edit.edits.saturation = 0
        let mixed = try await pixels(edit)
        try expect(mixed == contrast, "Monochrome ignores global vibrance and saturation before tone edits")
        for profile in Profile.allCases where profile != .mono {
            var colour = edit
            colour.edits.basic?.profile = profile
            colour.edits.saturation = 1
            let vibrant = try await pixels(colour)
            colour.edits.vibrance = nil
            let plain = try await pixels(colour)
            colour.edits.saturation = 0
            let desaturated = try await pixels(colour)
            try expect(vibrant != plain, "colour profiles retain global vibrance")
            try expect(desaturated != plain, "colour profiles retain global saturation")
        }
        try await framingChecks(photo, engine: engine)
    }

    private static func basicGroupChecks(_ settings: BasicEdits) throws {
        var edits = Edits()
        edits.basic = settings
        edits.basic?.profile = .vivid
        edits.exposure = -0.1
        edits.contrast = 1.05
        edits.saturation = 0.95
        edits.vibrance = 0.2
        edits.warmth = 1000
        edits.tint = 20
        edits.crop = .square
        edits.curves = CurveEdits()
        edits.curves?.highlights = -50

        var expected = edits
        expected.exposure = 0
        expected.contrast = 1
        expected.basic?.highlights = 0
        expected.basic?.shadows = 0
        expected.basic?.whites = 0
        expected.basic?.blacks = 0
        var result = edits
        result.reset(.tone)
        try expect(result == expected, "Tone reset preserves Presence, WB, profile, crop and curve highlights")
        result.reset(.tone)
        try expect(result == expected, "repeated Tone reset is a no-op")

        expected = edits
        expected.saturation = 1
        expected.vibrance = nil
        expected.basic?.texture = 0
        expected.basic?.clarity = 0
        expected.basic?.dehaze = 0
        result = edits
        result.reset(.presence)
        try expect(result == expected, "Presence reset clears optional vibrance and preserves Tone and unrelated edits")
        result.reset(.presence)
        try expect(result == expected, "repeated Presence reset is a no-op")
        result.reset(.tone)
        var profile = BasicEdits()
        profile.profile = .vivid
        try expect(result.basic == profile, "resetting both groups retains a nonstandard profile")

        var pristine = Edits()
        pristine.reset(.tone)
        try expect(pristine == Edits(), "Tone reset leaves pristine edits empty")
        pristine.reset(.presence)
        try expect(pristine == Edits(), "Presence reset leaves pristine edits empty")
        var imported = Edits()
        imported.basic = BasicEdits()
        imported.vibrance = 0
        let original = imported
        imported.reset(.tone)
        imported.reset(.presence)
        try expect(imported == original, "explicit zero settings in presets do not create reset history")
        var sparse = Edits()
        sparse.exposure = 1
        sparse.vibrance = -0.15
        sparse.reset(.tone)
        sparse.reset(.presence)
        try expect(sparse == Edits(), "group resets also work without a nested Basic record")
    }

    private static func framingChecks(_ photo: Photo, engine: Imaging) async throws {
        // A 400 × 300 rectangle rotated by atan(3/4) has a 140 × 480
        // diagonal in the synthetic 900 × 600 source.
        let diagonal = [380.0 / 900, 0.1, 520.0 / 900, 0.9]
        guard let crop = CropFraming.fromSensor(rect: diagonal, angle: atan(0.75) * 180 / .pi,
                                                width: 900, height: 600, orientation: 1) else {
            throw Failure("Missing rotated crop.")
        }
        let portrait = CropFraming.fromSensor(rect: [0, 0.25, 0.5, 1], angle: 0,
                                              width: 900, height: 600, orientation: 8)
        try expect(portrait?.rect == [0.25, 0.5, 1, 1], "sensor framing follows EXIF left rotation")
        try expect(CropFraming(rect: [0, 1], angle: 0) == nil &&
                   CropFraming.fromSensor(rect: [0, 0, 1, 1], angle: 5, width: 900, height: 600, orientation: 1) == nil &&
                   CropFraming.fromSensor(rect: diagonal, angle: 0, width: 900, height: 600, orientation: 7) == nil,
                   "reject malformed, out-of-frame and unverified crop orientations")
        // The clockwise portrait is decoded upright before the imported crop.
        guard let clockwise = CropFraming.fromSensor(rect: [0.211, 0.121, 0.541, 0.742], angle: -4.25,
                                                      width: 6000, height: 4000, orientation: 6) else {
            throw Failure("Missing clockwise crop.")
        }
        let upright = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 4000, height: 6000))
        var portraitEdits = Edits()
        portraitEdits.framing = clockwise
        let portraitCrop = try await engine.render(upright, edits: portraitEdits, edge: 0)
        try expect(portraitCrop.width == 2624 && portraitCrop.height == 1791 && clockwise.angle == -4.25,
                   "clockwise sensor crop preserves the signed angle and Classic dimensions")
        // The long-edge rule enlarges a nine-pixel region to ten pixels.
        let small = CropFraming.fromSensor(rect: [0, 0, 0.094, 0.106], angle: 0,
                                           width: 100, height: 100, orientation: 1)
        let saved = try JSONDecoder().decode(CropFraming.self, from: JSONEncoder().encode(small))
        portraitEdits.framing = saved
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let enlarged = try await engine.render(white, edits: portraitEdits, edge: 0)
        guard let bytes = enlarged.dataProvider?.data else { throw Failure("Missing crop pixels.") }
        let data = bytes as Data
        try expect(saved == small && enlarged.width == 10 && enlarged.height == 11 &&
                   enlarged.bitsPerPixel == 32 && (0..<11).allSatisfy { row in
                       data[(row * enlarged.bytesPerRow)..<(row * enlarged.bytesPerRow + 40)].allSatisfy { $0 >= 254 }
                   }, "fractional imported crop preserves opaque edges after project reload")
        var framed = photo
        framed.edits.framing = crop
        let reloaded = try JSONDecoder().decode(Photo.self, from: JSONEncoder().encode(framed))
        let preview = try await engine.preview(reloaded, edge: 2048)
        let before = try await engine.preview(reloaded, edge: 2048, original: true)
        try expect(reloaded.edits.framing == crop && preview.width == 400 && preview.height == 300 &&
                   before.width == 900 && before.height == 600, "saved framing straightens only the developed preview")
        framed.edits.turns = 1
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        func export(_ item: Photo, prefix: String) async throws -> CGImage {
            var options = ExportOptions()
            options.prefix = prefix
            let output = try await engine.deliver(options.plan([item])[0], folder: folder, options: options)
            guard let url = output.written.first, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure("Missing framed JPEG.") }
            return image
        }
        let image = try await export(framed, prefix: "straightened")
        try expect(image.width == 300 && image.height == 400, "export rotates the already straightened framing")

        try expect(Crop.original.swapped == .original && Crop.square.swapped == .square,
                   "original and square keep their aspect")
        let pairs: [(Crop, Crop, Int, Int)] = [
            (.classic, .classicPortrait, 400, 600), (.portrait, .landscape, 750, 600), (.wide, .tall, 337, 600)
        ]
        for (preset, swapped, width, height) in pairs {
            var item = photo
            item.edits.crop = preset.swapped
            let saved = try JSONDecoder().decode(Photo.self, from: JSONEncoder().encode(item))
            try expect(saved.edits.crop == swapped && swapped.swapped == preset, "save and swap back \(swapped.rawValue)")
            let preview = try await engine.preview(saved, edge: 2048)
            let rendered = try await export(saved, prefix: "crop-\(width)")
            try expect(preview.width == width && preview.height == height && rendered.width == width && rendered.height == height,
                       "preview and export \(swapped.rawValue) on a 900 × 600 frame")
        }
    }
}
