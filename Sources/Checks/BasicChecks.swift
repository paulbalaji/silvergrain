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
        tone.profile = .mono
        edit.edits.basic = tone
        let mono = try await pixels(edit)
        try expect(mono != presence && abs(Int(mono[0]) - Int(mono[2])) < 2, "monochrome output")
        try await framingChecks(photo, engine: engine)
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
        let options = ExportOptions()
        let output = try await engine.deliver(options.plan([framed])[0], folder: folder, options: options)
        guard let url = output.written.first, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure("Missing framed JPEG.") }
        try expect(image.width == 300 && image.height == 400, "export rotates the already straightened framing")
    }
}
