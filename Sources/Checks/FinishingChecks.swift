import CoreImage
import Foundation
import Grain

extension Checks {
    static func finishingChecks(engine: isolated Imaging) throws {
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
        let ramp = Data((0..<height * width).flatMap { i -> [UInt8] in
            let gray = UInt8(48 + i % width)
            return [gray, gray, gray, 255]
        })
        let gray = CIImage(bitmapData: ramp, bytesPerRow: width * 4, size: bounds.size, format: .RGBA8, colorSpace: space)
        var falloff = FinishingEdits(), optical = FinishingEdits()
        falloff.lensAmount = 40
        optical.distortion = 60
        for (input, correction, label) in [(gray, falloff, "Lens falloff"), (source, optical, "Manual distortion")] {
            var settings = Edits()
            settings.finishing = correction
            let full = try engine.render(input, edits: settings, edge: 0)
            guard let region = full.cropping(to: CGRect(x: 16, y: 8, width: 48, height: 32)) else {
                throw Failure("Missing optics reference crop")
            }
            settings.framing = framing
            let crop = try engine.render(input, edits: settings, edge: 0)
            try expect(crop.width == 48 && crop.height == 32 &&
                       pixels(CIImage(cgImage: crop)) == pixels(CIImage(cgImage: region)),
                       "\(label) stays centred on the full frame after imported cropping")
        }

        // Quarter turns still precede manual optics without imported framing.
        optical.lensAmount = 25
        optical.vertical = 35
        var settings = Edits()
        settings.turns = 1
        settings.finishing = optical
        let rotated = source.oriented(.right)
        let reference = optical.projection(optical.optics(rotated))
        let expected = try engine.render(reference, edits: Edits(), edge: 0)
        let uncropped = try engine.render(source, edits: settings, edge: 0)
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

        // The same 80×80 square starts at zero for imported framing, x=24
        // for a landscape ratio crop and y=24 for its portrait counterpart.
        let flat = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: bounds)
        guard let square = CropFraming(rect: [0.1875, 0, 0.8125, 1], angle: 0) else {
            throw Failure("Invalid grain test crop")
        }
        var framed = Edits()
        framed.finishing = edits
        framed.framing = square
        let framedGrain = try engine.render(flat, edits: framed, edge: 0)
        var ratio = Edits()
        ratio.finishing = edits
        ratio.crop = .square
        for input in [flat, flat.oriented(.right)] {
            let crop = try engine.render(input, edits: ratio, edge: 0)
            try expect(crop.width == 80 && crop.height == 80 &&
                       pixels(CIImage(cgImage: crop)) == pixels(CIImage(cgImage: framedGrain)),
                       "grain stays aligned to the crop regardless of source offset")
        }

        // Compare the centre of a square export with a half-size RAW decode.
        // The latter would double the grain size if treated as a smaller original.
        let field = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
        let full = field.cropped(to: CGRect(x: 0, y: 0, width: 3072, height: 2048))
        let reduced = field.cropped(to: CGRect(x: 0, y: 0, width: 1536, height: 1024))
        let export = try engine.render(full, edits: ratio, edge: 1024)
        let preview = try engine.render(reduced, edits: ratio, edge: 1024, nativeEdge: 3072)
        let control = try engine.render(reduced, edits: ratio, edge: 1024)
        let region = CGRect(x: 256, y: 256, width: 512, height: 512)
        let target = pixels(CIImage(cgImage: export).cropped(to: region))
        func grainError(_ image: CGImage) -> Int {
            let sample = pixels(CIImage(cgImage: image).cropped(to: region))
            var error = 0
            for i in stride(from: 0, to: target.count, by: 4) {
                error += abs(Int(target[i]) - Int(sample[i]))
            }
            return error
        }
        try expect(grainError(preview) * 2 < grainError(control),
                   "RAW preview grain follows the cropped export scale")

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
