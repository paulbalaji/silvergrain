import Foundation
import Grain
import CoreGraphics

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
    }
}
