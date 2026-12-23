import CoreImage
import os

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
    package var grading = [String: ColourControl]()
    package var primaries = [String: ColourControl]()
    package var blending = 50.0
    package var balance = 0.0
    package var shadowTint = 0.0
    package init() {}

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

    // A single LUT combines all three panels. Share the most recent cube across preview,
    // histogram and export. Build outside the lock so large exports cannot block a drag.
    private static let cache = OSAllocatedUnfairLock<(ColourEdits, Data)?>(initialState: nil)
    static let dimension = 33

    package func apply(_ image: CIImage) -> CIImage {
        guard shadowTint != 0 || mixer.values.contains(where: { $0 != ColourControl() }) ||
                primaries.values.contains(where: { $0 != ColourControl() }) ||
                grading.values.contains(where: { $0.saturation != 0 || $0.luminance != 0 }) else { return image }
        let cube: Data
        if let stored = Self.cache.withLock({ $0?.0 == self ? $0?.1 : nil }) {
            cube = stored
        } else {
            #if SILVERGRAIN_ZIG
            cube = (try? zigCube()) ?? swiftCube()
            #else
            cube = swiftCube()
            #endif
            Self.cache.withLock { $0 = (self, cube) }
        }
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Self.dimension, "inputCubeData": cube, "inputColorSpace": Imaging.rgb,
            "inputExtrapolate": true
        ])
    }

    package func swiftCube() -> Data { makeCube(precompute: false) }

    #if SILVERGRAIN_ZIG
    package func optimizedCube() -> Data { makeCube(precompute: true) }
    #endif

    private func makeCube(precompute: Bool) -> Data {
        let mixerStops = Self.names.map { mixer[$0] ?? .init() }
        let primaryStops = Self.primaryNames.map { primaries[$0] ?? .init() }
        let wheel = Self.zones.map { name -> RGB in
            let control = grading[name] ?? .init()
            let tint = hueVector(control.hue)
            let mean = tint.x * 0.2126 + tint.y * 0.7152 + tint.z * 0.0722
            return (tint - mean) * (control.saturation / 200) + control.luminance / 200
        }
        let width = 0.33 + blending * 0.004
        let size = Self.dimension
        func grade(_ lightness: Double) -> RGB {
            let position = clamp(lightness + balance * 0.014 * lightness * (1 - lightness))
            let dark = smooth(1 - position / width)
            let bright = smooth(1 - (1 - position) / width)
            let middle = smooth(1 - abs(position - 0.5) / width)
            let tint = (wheel[0] * dark + wheel[1] * middle + wheel[2] * bright) / (dark + middle + bright)
            return tint + wheel[3] + RGB(0.5, -0.5, 0.5) * (shadowTint * dark / 350)
        }
        // A 33-point axis gives only 65 possible values of (min + max) / 2.
        let steps = 2 * (size - 1)
        let tints = precompute ? (0...steps).map { grade(Double($0) / Double(steps)) } : []
        var result = [SIMD4<Float>]()
        result.reserveCapacity(size * size * size)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    var rgb = RGB(Double(red), Double(green), Double(blue)) / Double(size - 1)
                    let hi = rgb.max(), lo = rgb.min(), chroma = hi - lo
                    let lightness = (hi + lo) * 0.5
                    if chroma > 0 && (!mixer.isEmpty || !primaries.isEmpty) {
                        let hue: Double
                        if hi == rgb.x {
                            hue = (rgb.y - rgb.z) / chroma * 60 + (rgb.y < rgb.z ? 360 : 0)
                        } else if hi == rgb.y {
                            hue = (rgb.z - rgb.x) / chroma * 60 + 120
                        } else {
                            hue = (rgb.x - rgb.y) / chroma * 60 + 240
                        }
                        // Interpolate circularly across adjacent hue bands, including magenta to red.
                        let band = interpolate(hue, Self.hues, mixerStops)
                        let primary = interpolate(hue, [0, 120, 240], primaryStops)
                        let adjusted = hue + (band.x + primary.x) * 0.3
                        let level = clamp(lightness + band.z * chroma * 0.005)
                        let saturation = chroma / (1 - abs(2 * lightness - 1))
                        let strength = clamp(saturation * (1 + band.y / 100) * (1 + primary.y / 100))
                        rgb = (hueVector(adjusted) - 0.5) * (strength * (1 - abs(2 * level - 1))) + level
                    }
                    rgb += precompute ? tints[Int(lightness * Double(2 * (size - 1)))] : grade(lightness)
                    result.append(SIMD4(Float(clamp(rgb.x)), Float(clamp(rgb.y)), Float(clamp(rgb.z)), 1))
                }
            }
        }
        return result.withUnsafeBytes { Data($0) }
    }
}

private typealias RGB = SIMD3<Double>

private func clamp(_ amount: Double) -> Double { min(1, max(0, amount)) }

private func smooth(_ amount: Double) -> Double {
    let t = clamp(amount)
    return t * t * (3 - 2 * t)
}

private func hueVector(_ hue: Double) -> RGB {
    let h = (hue + 360).truncatingRemainder(dividingBy: 360) / 60
    return RGB(clamp(abs(h - 3) - 1), clamp(2 - abs(h - 2)), clamp(2 - abs(h - 4)))
}

private func interpolate(_ hue: Double, _ positions: [Double], _ values: [ColourControl]) -> RGB {
    let right = positions.firstIndex(where: { $0 > hue }) ?? positions.count
    let left = right - 1
    let high = right == positions.count ? 360 : positions[right]
    let t = smooth((hue - positions[left]) / (high - positions[left]))
    let a = values[left], b = values[right % positions.count]
    return RGB(a.hue, a.saturation, a.luminance) * (1 - t) + RGB(b.hue, b.saturation, b.luminance) * t
}
