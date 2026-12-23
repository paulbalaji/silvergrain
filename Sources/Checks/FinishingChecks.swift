import CoreImage
import Foundation
import Grain

extension Checks {
    static func finishingChecks() throws {
        let context = CIContext()
        let width = 128, height = 80
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let space = CGColorSpaceCreateDeviceRGB()
        var data = Data()
        for y in 0..<height {
            for x in 0..<width {
                let tone = UInt8((x / 8 + y / 6).isMultiple(of: 2) ? 120 : 150)
                let noise = UInt8((x * 29 + y * 23) % 13)
                data.append(contentsOf: [tone + noise, tone, tone - noise, 255])
            }
        }
        let source = CIImage(bitmapData: data, bytesPerRow: width * 4, size: bounds.size, format: .RGBA8, colorSpace: space)
        func pixels(_ input: CIImage) -> [UInt8] {
            var output = [UInt8](repeating: 0, count: width * height * 4)
            context.render(input, toBitmap: &output, rowBytes: width * 4, bounds: bounds, format: .RGBA8, colorSpace: space)
            return output
        }

        let original = pixels(source)
        var edits = FinishingEdits()
        try expect(pixels(edits.apply(edits.geometry(source))) == original, "neutral finishing preserves pixels")
        for (label, key) in [("sharpening", \FinishingEdits.sharpen), ("luminance smoothing", \.luminance),
                             ("colour smoothing", \.chroma), ("lens distortion", \.distortion),
                             ("vertical perspective", \.vertical), ("horizontal perspective", \.horizontal),
                             ("rotation", \.rotation), ("scale", \.scale)] {
            edits = FinishingEdits()
            edits[keyPath: key] = key == \.rotation ? 4 : 70
            let result = edits.apply(edits.geometry(source))
            try expect(result.extent == bounds && pixels(result) != original, "\(label) changes the frame within original bounds")
        }
        edits = FinishingEdits()
        edits.lensAmount = 50
        let lifted = pixels(edits.geometry(source))
        let center = 4 * (height / 2 * width + width / 2)
        try expect(lifted[0] > original[0] && lifted[center] == original[center], "lens falloff correction lifts corners")
        edits.amount = -60
        let darkened = pixels(edits.apply(source))
        try expect(darkened[0] < original[0] && darkened[center] == original[center], "post-crop vignette preserves centre")
        edits.roundness = -90
        try expect(pixels(edits.apply(source)) != darkened, "rectangular vignette shape")
        edits.roundness = 0
        edits.highlights = 100
        try expect(pixels(edits.apply(source))[0] > darkened[0], "vignette highlight protection")
        edits = FinishingEdits()
        edits.sharpen = 85
        let sharp = pixels(edits.apply(source))
        edits.masking = 90
        try expect(pixels(edits.apply(source)) != sharp, "sharpening edge mask")
        edits = FinishingEdits()
        edits.grain = 50
        let grain = pixels(edits.apply(source))
        try expect(grain != original && grain == pixels(edits.apply(source)), "deterministic film grain")
        edits.size = 85
        let large = pixels(edits.apply(source))
        edits.roughness = 100
        try expect(large != grain && large != pixels(edits.apply(source)), "independent grain size and roughness")
        try expect(edits.setXMP("GrainFrequency", value: 40) && edits.roughness == 40 &&
                   !edits.setXMP("GrainAmount", value: 101) && !edits.setXMP("Unrelated", value: 0), "finishing XMP validation")
        try expect(try JSONDecoder().decode(FinishingEdits.self, from: JSONEncoder().encode(edits)) == edits,
                   "finishing values persist")
    }
}
