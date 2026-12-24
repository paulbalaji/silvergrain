import CoreGraphics
import Foundation
import Grain
import GrainZig

// Explicit as-shot diagnostic, independent of the catalogue and Apple RAW.
enum Q3Export {
    static func run(_ arguments: [String]) async throws {
        guard arguments.count == 3 else {
            throw Failure("Expected --q3-profile ORIGINAL.dng PROFILE.dcp NEW.tif|NEW.jpg")
        }
        let destination = URL(fileURLWithPath: arguments[2])
        let jpeg: Bool
        switch destination.pathExtension.lowercased() {
        case "tiff", "tif": jpeg = false
        case "jpg", "jpeg": jpeg = true
        default: throw Failure("Choose a new TIFF or JPEG file.")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw Failure("Destination already exists.")
        }
        let image = try render(original: arguments[0], profile: arguments[1])
        let engine = Imaging(previews: destination.deletingLastPathComponent())
        if jpeg {
            try await engine.writeRenderedJPEG(image, to: destination, options: ExportOptions())
        } else {
            try await engine.writeRenderedTIFF(image, to: destination)
        }
        print("Q3 directional · fitted SDR · sRGB · \(image.width) × \(image.height)")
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

    private static func render(original: String, profile: String) throws -> CGImage {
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
                    sg_q3_profile(source, bytes.count, input.bindMemory(to: UInt8.self).baseAddress,
                                  input.count, output.bindMemory(to: UInt16.self).baseAddress, width, height)
                }
            }
            guard status == 0 else {
                if status == 4 { throw Failure("Unsupported or mismatched Q3 camera profile.") }
                throw Failure("Unsupported Q3 input or rendering failure (\(status)).")
            }
            // The buffer is already encoded sRGB. A second Core Image render
            // would introduce another colour transform and lose 16-bit precision.
            let layout = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                      bytesPerRow: width * 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: layout),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { throw Failure("Cannot wrap rendered Q3 pixels.") }
            return image
        }
    }
}
