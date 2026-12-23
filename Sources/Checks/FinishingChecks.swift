import CoreImage
import Foundation
import Grain

extension Checks {
    static func finishingChecks(engine: Imaging) async throws {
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
            let bounds = input.extent
            let width = Int(bounds.width), height = Int(bounds.height)
            var output = [UInt8](repeating: 0, count: width * height * 4)
            context.render(input, toBitmap: &output, rowBytes: width * 4, bounds: bounds, format: .RGBA8, colorSpace: space)
            return output
        }

        // Compare an off-axis imported crop to the same pixels in a full-frame
        // render. The grid exposes geometric shifts and the ramp exposes falloff.
        guard let framing = CropFraming(rect: [0.125, 0.1, 0.5, 0.5], angle: 0) else {
            throw Failure("Invalid optics test crop")
        }
        func checkCrop(_ input: CIImage, _ optical: FinishingEdits, _ label: String) async throws {
            var settings = Edits()
            settings.finishing = optical
            let full = try await engine.render(input, edits: settings, edge: 0)
            guard let region = full.cropping(to: CGRect(x: 16, y: 8, width: 48, height: 32)) else {
                throw Failure("Missing optics reference crop")
            }
            settings.framing = framing
            let crop = try await engine.render(input, edits: settings, edge: 0)
            try expect(crop.width == 48 && crop.height == 32 &&
                       pixels(CIImage(cgImage: crop)) == pixels(CIImage(cgImage: region)),
                       "\(label) stays centred on the full frame after imported cropping")
        }
        let ramp = Data((0..<height * width).flatMap { i -> [UInt8] in
            let gray = UInt8(48 + i % width)
            return [gray, gray, gray, 255]
        })
        let gray = CIImage(bitmapData: ramp, bytesPerRow: width * 4, size: bounds.size, format: .RGBA8, colorSpace: space)
        var optical = FinishingEdits()
        optical.lensAmount = 40
        try await checkCrop(gray, optical, "Lens falloff")
        optical = FinishingEdits()
        optical.distortion = 60
        try await checkCrop(source, optical, "Manual distortion")

        // Quarter turns still precede manual optics without imported framing.
        optical.lensAmount = 25
        optical.vertical = 35
        var settings = Edits()
        settings.turns = 1
        settings.finishing = optical
        let rotated = source.oriented(.right)
        let reference = optical.projection(optical.optics(rotated))
        let expected = try await engine.render(reference, edits: Edits(), edge: 0)
        let uncropped = try await engine.render(source, edits: settings, edge: 0)
        try expect(pixels(CIImage(cgImage: uncropped)) == pixels(CIImage(cgImage: expected)),
                   "uncropped optics retain rotation and perspective order")

        let original = pixels(source)
        var edits = FinishingEdits()
        try expect(pixels(edits.apply(edits.projection(edits.optics(source)))) == original, "neutral finishing preserves pixels")
        for (label, key) in [("sharpening", \FinishingEdits.sharpen), ("luminance smoothing", \.luminance),
                             ("colour smoothing", \.chroma), ("lens distortion", \.distortion),
                             ("vertical perspective", \.vertical), ("horizontal perspective", \.horizontal),
                             ("rotation", \.rotation), ("scale", \.scale)] {
            edits = FinishingEdits()
            edits[keyPath: key] = key == \.rotation ? 4 : 70
            let result = edits.apply(edits.projection(edits.optics(source)))
            try expect(result.extent == bounds && pixels(result) != original, "\(label) changes the frame within original bounds")
        }
        edits = FinishingEdits()
        edits.lensAmount = 50
        let lifted = pixels(edits.optics(source))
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
