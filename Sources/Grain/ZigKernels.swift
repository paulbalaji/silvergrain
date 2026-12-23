#if SILVERGRAIN_ZIG
import Foundation
import GrainZig

extension Imaging {
    package static func zigFocus(_ pixels: [UInt8], width: Int, height: Int, stride: Int) throws -> Double {
        guard width >= 0, height >= 0, stride >= width else { throw Failure("Invalid focus dimensions.") }
        var result = 0.0
        let status = pixels.withUnsafeBufferPointer {
            sg_focus($0.baseAddress, $0.count, width, height, stride, &result)
        }
        guard status == 0 else { throw Failure("Invalid focus buffer.") }
        return result
    }
}

extension ColourEdits {
    package func zigCube() throws -> Data {
        var controls = [sg_control]()
        controls.reserveCapacity(15)
        func append(_ names: [String], _ values: [String: ColourControl]) {
            for key in names {
                let c = values[key] ?? ColourControl()
                controls.append(sg_control(hue: c.hue, saturation: c.saturation, luminance: c.luminance))
            }
        }
        append(Self.names, mixer)
        append(Self.primaryNames, primaries)
        append(Self.zones, grading)
        let mix: UInt32 = mixer.isEmpty && primaries.isEmpty ? 0 : 1
        let count = Self.dimension * Self.dimension * Self.dimension * 4
        let samples = try [Float](unsafeUninitializedCapacity: count) { output, initialized in
            let status = controls.withUnsafeBufferPointer {
                sg_colour_cube($0.baseAddress, $0.count, mix, blending, balance, shadowTint, output.baseAddress, count)
            }
            guard status == 0 else { throw Failure("Invalid colour cube parameters.") }
            initialized = count
        }
        return samples.withUnsafeBytes { Data($0) }
    }
}
#endif
