import CoreGraphics
import Foundation
import Grain
import GrainZig

// Explicit as-shot diagnostic, independent of the catalogue and Apple RAW.
enum Q3Export {
    enum Mode: String {
        case profile = "--q3-profile"
        case sdr = "--q3-sdr"
        case imported = "--q3-import"
    }

    static func run(_ arguments: [String], mode: Mode) async throws {
        let sdr = mode != .profile
        if mode == .imported {
            guard arguments.count == 4 else {
                throw Failure("Expected --q3-import ORIGINAL.dng PROFILE.dcp NEW.tif COLOR.xmp")
            }
        } else if sdr {
            guard (3...4).contains(arguments.count) else {
                throw Failure("Expected --q3-sdr ORIGINAL.dng PROFILE.dcp NEW.tif [LOOK.xmp]")
            }
        } else if arguments.count != 3 {
            throw Failure("Expected --q3-profile ORIGINAL.dng PROFILE.dcp NEW.tif|NEW.jpg")
        }
        let destination = URL(fileURLWithPath: arguments[2])
        let jpeg: Bool
        switch destination.pathExtension.lowercased() {
        case "tiff", "tif": jpeg = false
        default:
            guard !sdr else { throw Failure("SDR comparisons require a TIFF.") }
            guard ["jpg", "jpeg"].contains(destination.pathExtension.lowercased()) else {
                throw Failure("Choose a new TIFF or JPEG file.")
            }
            jpeg = true
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw Failure("Destination already exists.")
        }
        let look = arguments.count == 4 ? try Q3Look(read(arguments[3], limit: 1 << 20)) : nil
        if mode == .imported && look?.name != "Adobe Color" {
            throw Failure("Q3 import requires Adobe Color.")
        }
        let image = try render(original: arguments[0], profile: arguments[1], mode: mode, look: look)
        let engine = Imaging(previews: destination.deletingLastPathComponent())
        if jpeg {
            try await engine.writeRenderedJPEG(image, to: destination, options: ExportOptions())
        } else {
            try await engine.writeRenderedTIFF(image, to: destination)
        }
        let treatment = sdr ? "relative · fitted SDR · ProPhoto RGB · " + (look?.name ?? "neutral") : "directional · fitted SDR · sRGB"
        let note = mode == .imported ? " · untouched import" : look?.monochrome == true ? " · omits +8 Clarity" : ""
        print("Q3 \(treatment)\(note) · \(image.width) × \(image.height)")
    }

    private static func read(_ path: String, limit: Int) throws -> Data {
        let url = URL(fileURLWithPath: path)
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure("Expected a regular file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw Failure("Empty or oversized input.")
        }
        return data
    }

    // The standard ROMM colour space has a linear toe. The measured
    // reference uses a single gamma of 461/256 over the full interval.
    private static func proPhoto() -> CGColorSpace? {
        CGColorSpace(calibratedRGBWhitePoint: [0.9642, 1, 0.8249], blackPoint: nil,
                     gamma: Array(repeating: 461.0 / 256, count: 3),
                     matrix: [0.797666111, 0.288037048, 0,
                              0.135192313, 0.711877319, 0,
                              0.031341576, 0.000085633, 0.8249])
    }

    private static func render(original: String, profile: String, mode: Mode, look: Q3Look?) throws -> CGImage {
        let sdr = mode != .profile
        let raw = try read(original, limit: 256 << 20)
        let dcp = try read(profile, limit: 64 << 20)
        var geometry = [Double](repeating: 0, count: 17)
        return try raw.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress,
                  sg_q3_geometry(source, bytes.count, &geometry) else {
                throw Failure("Expected a supported full-size Q3 DNG.")
            }
            let width = Int(geometry[0]), height = Int(geometry[1])
            var pixels = Data(count: width * height * 8)
            try Task.checkCancellation()
            let status = pixels.withUnsafeMutableBytes { output in
                dcp.withUnsafeBytes { input in
                    let profile = input.bindMemory(to: UInt8.self).baseAddress
                    let rgba = output.bindMemory(to: UInt16.self).baseAddress
                    guard sdr else {
                        return sg_q3_profile(source, bytes.count, profile, input.count, rgba, width, height)
                    }
                    return (look?.table ?? []).withUnsafeBufferPointer { table in
                        (look?.points ?? []).withUnsafeBytes { curve in
                            sg_q3_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                      table.baseAddress, table.count, curve.bindMemory(to: UInt8.self).baseAddress,
                                      curve.count, look?.monochrome ?? false, mode == .imported)
                        }
                    }
                }
            }
            guard status == 0 else {
                if status == 9 { throw Failure("Q3 import requires a valid EXIF ISO.") }
                if status == 8 { throw Failure("Unsupported Look or mismatched base profile.") }
                if status == 4 { throw Failure("Unsupported or mismatched Q3 camera profile.") }
                throw Failure("Unsupported Q3 input or rendering failure (\(status)).")
            }
            // The buffer is already encoded. A second Core Image render
            // would introduce another colour transform and lose 16-bit precision.
            let layout = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let space = sdr ? proPhoto() : CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                      bytesPerRow: width * 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: layout),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { throw Failure("Cannot wrap rendered Q3 pixels.") }
            return image
        }
    }
}
