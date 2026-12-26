import CoreImage
import os
import GrainZig

package struct ColourControl: Codable, Sendable, Hashable {
    package var hue = 0.0
    package var saturation = 0.0
    package var luminance = 0.0
    package init() {}
}

package struct ColourEdits: Codable, Sendable, Hashable {
    package static let names = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
    package static let hues: [Double] = [0, 30, 60, 120, 180, 240, 270, 300]
    package static let primaryNames = ["Red", "Green", "Blue"]
    package static let zones = ["Shadows", "Midtones", "Highlights", "Global"]
    package var mixer = [String: ColourControl]()
    package var grayMixer: [String: Double]?
    package var grading = [String: ColourControl]()
    package var primaries = [String: ColourControl]()
    package var blending = 50.0
    package var balance = 0.0
    package var shadowTint = 0.0
    package init() {}

    package mutating func setGrayMixer(_ name: String, value: Double) {
        guard Self.names.contains(name), (-100...100).contains(value) else { return }
        var bands = grayMixer ?? [:]
        bands[name] = value == 0 ? nil : value
        grayMixer = bands.isEmpty ? nil : bands
    }

    package mutating func setXMP(_ key: String, value: Double) -> Bool {
        guard value.isFinite else { return false }
        let signed = (-100...100).contains(value)
        let positive = (0...100).contains(value)
        switch key {
        case "ShadowTint" where signed: shadowTint = value
        case "ColorGradeBlending" where positive: blending = value
        case "SplitToningBalance" where signed, "ColorGradeBalance" where signed: balance = value
        default:
            if signed {
                for name in Self.names {
                    switch key {
                    case "HueAdjustment" + name: mixer[name, default: .init()].hue = value
                    case "SaturationAdjustment" + name: mixer[name, default: .init()].saturation = value
                    case "LuminanceAdjustment" + name: mixer[name, default: .init()].luminance = value
                    case "GrayMixer" + name: setGrayMixer(name, value: value)
                    case name + "Hue" where Self.primaryNames.contains(name):
                        primaries[name, default: .init()].hue = value
                    case name + "Saturation" where Self.primaryNames.contains(name):
                        primaries[name, default: .init()].saturation = value
                    default: continue
                    }
                    return true
                }
            }
            for name in Self.zones {
                let channel = name == "Global" ? name : String(name.dropLast())
                let prefix = "ColorGrade" + channel
                let split = name == "Shadows" || name == "Highlights"
                switch key {
                case prefix + "Hue" where (0...360).contains(value),
                     "SplitToning" + channel + "Hue" where split && (0...360).contains(value):
                    grading[name, default: .init()].hue = value
                case prefix + "Sat" where positive,
                     "SplitToning" + channel + "Saturation" where split && positive:
                    grading[name, default: .init()].saturation = value
                case prefix + "Lum" where signed: grading[name, default: .init()].luminance = value
                default: continue
                }
                return true
            }
            return false
        }
        return true
    }

    var hasGrading: Bool {
        grading.values.contains { $0.saturation != 0 || $0.luminance != 0 }
    }

    // A single LUT combines all three panels. Share the most recent cube across preview,
    // histogram and export. Build outside the lock so large exports cannot block a drag.
    private static let cache = OSAllocatedUnfairLock<(ColourEdits, Data)?>(initialState: nil)
    static let dimension = 33

    package func apply(_ image: CIImage) throws -> CIImage {
        guard shadowTint != 0 || mixer.values.contains(where: { $0 != ColourControl() }) ||
                primaries.values.contains(where: { $0 != ColourControl() }) || hasGrading else { return image }
        let cube: Data
        if let stored = Self.cache.withLock({ $0?.0 == self ? $0?.1 : nil }) {
            cube = stored
        } else {
            cube = try zigCube()
            Self.cache.withLock { $0 = (self, cube) }
        }
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Self.dimension, "inputCubeData": cube, "inputColorSpace": Imaging.rgb,
            "inputExtrapolate": true
        ])
    }

    private static let grayCache = OSAllocatedUnfairLock<([Double], Data)?>(initialState: nil)

    // The mix needs source hue. Apply before desaturation, leaving grading
    // and curves in their usual positions after monochrome conversion.
    static func mixGray(_ image: CIImage, bands: [String: Double]) throws -> CIImage {
        let values = names.map { bands[$0] ?? 0 }
        guard values.contains(where: { $0 != 0 }) else { return image }
        if let cube = grayCache.withLock({ $0?.0 == values ? $0?.1 : nil }) {
            return applyGain(cube, to: image)
        }
        let count = dimension * dimension * dimension * 4
        let samples = try [Float](unsafeUninitializedCapacity: count) { output, initialized in
            let status = values.withUnsafeBufferPointer {
                sg_gray_mix_cube($0.baseAddress, $0.count, output.baseAddress, count)
            }
            guard status == 0 else { throw Failure("Could not apply the B&W Mix.") }
            initialized = count
        }
        let cube = samples.withUnsafeBytes { Data($0) }
        grayCache.withLock { $0 = (values, cube) }
        return applyGain(cube, to: image)
    }

    private static func applyGain(_ cube: Data, to image: CIImage) -> CIImage {
        // Apply a scalar gain to the original extended-range colour. Replacing
        // it with cube-interpolated RGB would alter out-of-gamut pixels even
        // where the selected band contributes nothing.
        // B is unity. The two signed ranges cover gains from 0 to 4.
        let channel = CIVector(x: 3, y: -1, z: 1, w: 0)
        let gain = image.applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": Self.dimension, "inputCubeData": cube
            ])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": channel, "inputGVector": channel, "inputBVector": channel
            ])
        return image.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: gain])
    }
}
