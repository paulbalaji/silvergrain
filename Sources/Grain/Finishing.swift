import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import GrainZig

package struct FinishingEdits: Codable, Hashable, Sendable {
    // Older records stored zero amounts even without an explicit RAW request.
    // Editing an amount restores its decoder default. Detail bypass resets all three.
    var disableRawSharpening: Bool?
    package var sharpen = 0.0 {
        didSet { disableRawSharpening = nil }
    }
    package var radius = 1.0
    package var detail = 25.0
    package var masking = 0.0

    var disableRawLuminanceNoiseReduction: Bool?
    package var luminance = 0.0 {
        didSet { disableRawLuminanceNoiseReduction = nil }
    }
    package var lumaDetail = 50.0
    package var lumaContrast = 0.0

    var disableRawColorNoiseReduction: Bool?
    package var chroma = 0.0 {
        didSet { disableRawColorNoiseReduction = nil }
    }
    package var chromaDetail = 50.0
    package var smoothness = 50.0

    package var distortion = 0.0
    package var lensAmount = 0.0
    package var lensMidpoint = 50.0

    package var vertical = 0.0
    package var horizontal = 0.0
    package var rotation = 0.0
    package var aspect = 0.0
    package var scale = 100.0
    package var offsetX = 0.0
    package var offsetY = 0.0

    package var amount = 0.0
    package var midpoint = 50.0
    package var roundness = 0.0
    package var feather = 50.0
    package var highlights = 0.0

    package var grain = 0.0
    package var size = 25.0
    package var roughness = 50.0

    package init() {}

    package mutating func setXMP(_ key: String, value: Double) -> Bool {
        switch key {
        case "Sharpness" where (0...150).contains(value): sharpen = value
        case "SharpenRadius" where (0.5...3).contains(value): radius = value
        case "SharpenDetail" where (0...100).contains(value): detail = value
        case "SharpenEdgeMasking" where (0...100).contains(value): masking = value
        case "LuminanceSmoothing" where (0...100).contains(value): luminance = value
        case "LuminanceNoiseReductionDetail" where (0...100).contains(value): lumaDetail = value
        case "LuminanceNoiseReductionContrast" where (0...100).contains(value): lumaContrast = value
        case "ColorNoiseReduction" where (0...100).contains(value): chroma = value
        case "ColorNoiseReductionDetail" where (0...100).contains(value): chromaDetail = value
        case "ColorNoiseReductionSmoothness" where (0...100).contains(value): smoothness = value
        case "LensManualDistortionAmount" where (-100...100).contains(value): distortion = value
        case "VignetteAmount" where (-100...100).contains(value): lensAmount = value
        case "VignetteMidpoint" where (0...100).contains(value): lensMidpoint = value
        case "PerspectiveVertical" where (-100...100).contains(value): vertical = value
        case "PerspectiveHorizontal" where (-100...100).contains(value): horizontal = value
        case "PerspectiveRotate" where (-10...10).contains(value): rotation = value
        case "PerspectiveAspect" where (-100...100).contains(value): aspect = value
        case "PerspectiveScale" where (50...150).contains(value): scale = value
        case "PerspectiveX" where (-100...100).contains(value): offsetX = value
        case "PerspectiveY" where (-100...100).contains(value): offsetY = value
        case "PostCropVignetteAmount" where (-100...100).contains(value): amount = value
        case "PostCropVignetteMidpoint" where (0...100).contains(value): midpoint = value
        case "PostCropVignetteRoundness" where (-100...100).contains(value): roundness = value
        case "PostCropVignetteFeather" where (0...100).contains(value): feather = value
        case "PostCropVignetteHighlightContrast" where (0...100).contains(value): highlights = value
        case "GrainAmount" where (0...100).contains(value): grain = value
        case "GrainSize" where (0...100).contains(value): size = value
        case "GrainFrequency" where (0...100).contains(value): roughness = value
        default: return false
        }
        return true
    }

    // Lens corrections use the optical centre of the uncropped frame.
    package func optics(_ input: CIImage) -> CIImage {
        let r = input.extent
        var image = input
        if lensAmount != 0 {
            image = vignette(image, strength: lensAmount, midpoint: lensMidpoint, feather: 65, roundness: 100, protect: 0)
        }
        if distortion != 0 {
            image = image.applyingFilter("CIBumpDistortion", parameters: [
                kCIInputCenterKey: CIVector(x: r.midX, y: r.midY),
                kCIInputRadiusKey: hypot(r.width, r.height) * 0.5,
                kCIInputScaleKey: -distortion / 180
            ]).cropped(to: r)
        }
        return image
    }

    package func projection(_ input: CIImage) -> CIImage {
        let r = input.extent
        var image = input
        if vertical != 0 || horizontal != 0 {
            // Expand one side of the frame per axis so the corrected image still covers the crop.
            let top = r.width * max(0, vertical) / 300
            let bottom = r.width * max(0, -vertical) / 300
            let left = r.height * max(0, horizontal) / 300
            let right = r.height * max(0, -horizontal) / 300
            image = image.applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": CIVector(x: r.minX - top, y: r.maxY + left),
                "inputTopRight": CIVector(x: r.maxX + top, y: r.maxY + right),
                "inputBottomRight": CIVector(x: r.maxX + bottom, y: r.minY - right),
                "inputBottomLeft": CIVector(x: r.minX - bottom, y: r.minY - left)
            ])
        }
        if rotation != 0 || scale != 100 || aspect != 0 || offsetX != 0 || offsetY != 0 {
            let zoom = scale / 100
            let transform = CGAffineTransform(translationX: r.midX + r.width * offsetX / 100,
                                              y: r.midY - r.height * offsetY / 100)
                .rotated(by: -rotation * .pi / 180)
                .scaledBy(x: zoom * (1 + max(0, aspect) / 100), y: zoom * (1 + max(0, -aspect) / 100))
                .translatedBy(x: -r.midX, y: -r.midY)
            image = image.transformed(by: transform)
                .composited(over: CIImage(color: .black).cropped(to: r))
        }
        return image.cropped(to: r)
    }

    package func apply(_ input: CIImage, nativeEdge: Double = 0, decodedEdge: Double = 0) -> CIImage {
        let r = input.extent
        var image = input
        if chroma > 0 {
            // Transfer smoothed chroma while keeping original luminance edges.
            let smooth = image.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.75 + smoothness * 0.05])
                .cropped(to: r)
                .applyingFilter("CIColorBlendMode", parameters: [kCIInputBackgroundImageKey: image])
            let masked = preserveEdges(in: image, adjusted: smooth, amount: chromaDetail)
            image = image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: masked, kCIInputTimeKey: chroma / 100
            ])
        }
        if luminance > 0 {
            let smooth = image.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": luminance / 1000, kCIInputSharpnessKey: lumaDetail / 150
            ]).cropped(to: r)
            image = smooth.applyingFilter("CILuminosityBlendMode", parameters: [kCIInputBackgroundImageKey: image])
            if lumaContrast > 0 {
                image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputIntensityKey: lumaContrast / 200, kCIInputRadiusKey: 4
                ]).cropped(to: r)
            }
        }
        if sharpen > 0 {
            let sharp = image.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: sharpen / 100, kCIInputRadiusKey: radius
            ]).cropped(to: r)
            let textured = sharp.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputIntensityKey: detail * sharpen / 15000, kCIInputRadiusKey: 0.75
            ]).cropped(to: r)
            image = preserveEdges(in: textured, adjusted: image, amount: masking, sharpening: true)
        }
        if amount != 0 {
            image = vignette(image, strength: amount, midpoint: midpoint, feather: feather,
                             roundness: roundness, protect: highlights)
        }
        if grain > 0 {
            let plan = sg_render_grain(nativeEdge, decodedEdge, max(r.width, r.height), size, roughness / 100)
            image = addGrain(image, plan: plan)
        }
        return image.cropped(to: r)
    }

    private func preserveEdges(in original: CIImage, adjusted: CIImage, amount: Double,
                               sharpening: Bool = false) -> CIImage {
        guard amount > 0 else { return sharpening ? original : adjusted }
        let edges = original.clampedToExtent().applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 5])
            .cropped(to: original.extent)
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0,
                kCIInputBrightnessKey: sharpening ? (100 - amount) / 100 : (amount - 100) / 100
            ]).applyingFilter("CIColorClamp")
        return original.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: adjusted, kCIInputMaskImageKey: edges
        ])
    }

    private func vignette(_ image: CIImage, strength: Double, midpoint: Double, feather: Double,
                          roundness: Double, protect: Double) -> CIImage {
        let r = image.extent
        let gradient = CIFilter.radialGradient()
        let radius = 350 + midpoint * 8
        let spread = 1 + feather * 4
        gradient.radius0 = Float(max(0, radius - spread))
        gradient.radius1 = Float(radius + spread)
        gradient.center = .zero
        gradient.color0 = .black
        gradient.color1 = .white
        guard let radial = gradient.outputImage else { return image }
        let side = min(r.width, r.height)
        let width = r.width + (side - r.width) * max(0, roundness) / 100
        let height = r.height + (side - r.height) * max(0, roundness) / 100
        let shape = CGAffineTransform(translationX: r.midX, y: r.midY).scaledBy(x: width / 2000, y: height / 2000)
        var mask = radial.transformed(by: shape).cropped(to: r)
        if roundness < 0 {
            // Feather a small rectangular mask rather than blurring the full-size photo.
            let rectangle = CIFilter.roundedRectangleGenerator()
            let half = radius / 8
            rectangle.extent = CGRect(x: -half, y: -half, width: half * 2, height: half * 2)
            rectangle.radius = Float(half * 0.1)
            rectangle.color = .black
            if let center = rectangle.outputImage {
                let square = center.composited(over: CIImage(color: .white))
                    .applyingGaussianBlur(sigma: spread / 14)
                    .transformed(by: shape.scaledBy(x: 8, y: 8)).cropped(to: r)
                mask = mask.applyingFilter("CIDissolveTransition", parameters: [
                    kCIInputTargetImageKey: square, kCIInputTimeKey: -roundness / 100
                ])
            }
        }
        if strength < 0, protect > 0 {
            let darks = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
                .applyingFilter("CIColorClamp")
                .applyingFilter("CIColorInvert")
            let protected = mask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: darks])
            mask = mask.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: protected, kCIInputTimeKey: protect / 100
            ])
        }
        return image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: strength / 40])
            .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask])
    }

    // Fixed, monochrome noise is stable across preview redraws and repeat exports.
    private static let noiseSide = 512
    private static let noise: Data = {
        let side = noiseSide
        var seed: UInt32 = 0x73696c76
        var bytes = Data(count: side * side)
        for i in bytes.indices {
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            bytes[i] = UInt8(seed >> 24)
        }
        return bytes
    }()

    private func addGrain(_ image: CIImage, plan: sg_grain) -> CIImage {
        let r = image.extent
        let tile = CIFilter.affineTile()
        let side = Self.noiseSide
        tile.inputImage = CIImage(bitmapData: Self.noise, bytesPerRow: side, size: CGSize(width: side, height: side),
                                  format: .L8, colorSpace: nil)
        guard let pattern = tile.outputImage else { return image }
        let smooth = pattern.transformed(by: CGAffineTransform(scaleX: plan.smooth, y: plan.smooth))
        let rough = pattern.transformed(by: CGAffineTransform(scaleX: plan.rough, y: plan.rough))
        let amplitude = grain / 100 * plan.gain
        let bias = 0.5 * (1 - amplitude)
        let channel = CIVector(x: amplitude, y: 0, z: 0, w: 0)
        // Ratio crops keep their source offset. Anchor grain to the finished frame.
        let origin = CGAffineTransform(translationX: r.minX, y: r.minY)
        let texture = smooth.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: rough, kCIInputTimeKey: roughness / 100
        ]).transformed(by: origin).cropped(to: r).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": channel, "inputGVector": channel, "inputBVector": channel,
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ])
        return texture.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: image])
    }
}
