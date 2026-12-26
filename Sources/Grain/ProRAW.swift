import CoreGraphics
import CryptoKit
import Foundation
import GrainZig

extension Photo {
    // Only a menu hint. The original's layout, orientation and embedded
    // profile are checked from the verified bytes at export.
    package var proRAWCandidate: Bool {
        format == "DNG" && camera.trimmingCharacters(in: .whitespacesAndNewlines) == "iPhone 18 Pro"
            && min(width, height) == 6048 && max(width, height) == 8064
    }
}

extension Imaging {
    package func exportUneditedProRAW(_ photo: Photo, to destination: URL) throws {
        try Task.checkCancellation()
        guard photo.proRAWCandidate else { throw Failure("Select one 48 MP iPhone 18 Pro DNG.") }
        try exportOriginalTIFF(photo, to: destination, render: Self.renderProRAW)
    }

    func exportOriginalTIFF(_ photo: Photo, to destination: URL, render: (Data) throws -> CGImage) throws {
        guard ["tif", "tiff"].contains(destination.pathExtension.lowercased()) else {
            throw Failure("Choose a TIFF file.")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw Failure("Choose a new file. The destination already exists.")
        }
        let image = try autoreleasepool {
            try render(Self.verifiedOriginal(photo))
        }
        try Task.checkCancellation()
        try writeRenderedTIFF(image, to: destination)
    }

    static let originalLimit = 256 << 20

    static func verifiedOriginal(_ photo: Photo) throws -> Data {
        let raw = try readCameraFile(photo.url, limit: originalLimit)
        let digest = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
        guard digest == photo.digest else { throw Failure("Original changed since import. Export skipped.") }
        try Task.checkCancellation()
        return raw
    }

    package static func renderProRAW(_ raw: Data) throws -> CGImage {
        try raw.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { throw Failure("Empty input.") }
            try Task.checkCancellation()
            // Reject other DNG layouts before reserving the 48 MP output buffer.
            switch sg_iphone_import_check(source, bytes.count) {
            case 0: break
            case 1: throw UnsupportedOriginal("Expected a supported 48 MP ProRAW DNG from an iPhone 18 Pro.")
            default: throw Failure("Invalid embedded profile in iPhone 18 Pro DNG.")
            }
            let width = 6048, height = 8064
            var pixels = Data(count: width * height * 8)
            let status = pixels.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                sg_iphone_import(source, bytes.count, output.bindMemory(to: UInt16.self).baseAddress, width, height)
            }
            guard status == 0 else { throw Failure("Could not process this iPhone 18 Pro DNG. The file may be damaged.") }
            try Task.checkCancellation()
            return try wrapCameraRGB16(pixels, width: width, height: height, proPhoto: true)
        }
    }

    package static func readCameraFile(_ url: URL, limit: Int) throws -> Data {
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
    private static func proPhotoSpace() -> CGColorSpace? {
        CGColorSpace(calibratedRGBWhitePoint: [0.9642, 1, 0.8249], blackPoint: nil,
                     gamma: Array(repeating: 461.0 / 256, count: 3),
                     matrix: [0.797666111, 0.288037048, 0,
                              0.135192313, 0.711877319, 0,
                              0.031341576, 0.000085633, 0.8249])
    }

    package static func wrapCameraRGB16(_ pixels: Data, width: Int, height: Int, proPhoto: Bool) throws -> CGImage {
        // The buffer is already encoded. A second Core Image render
        // would introduce another colour transform and lose 16-bit precision.
        let layout = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let provider = CGDataProvider(data: pixels as CFData),
              let space = proPhoto ? proPhotoSpace() : CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                  bytesPerRow: width * 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: layout),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Failure("Could not create the image.") }
        return image
    }
}
