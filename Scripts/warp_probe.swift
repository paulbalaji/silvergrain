// Offline geometry experiment. The caller checks the reference's ProPhoto
// primaries and transfer curve. Output is upright, top row first, tightly
// packed little-endian Float32 RGBA in the reference's extended linear space.
import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let noSharpening = CommandLine.arguments.count == 5 && CommandLine.arguments.last == "--no-sharpening"
guard CommandLine.arguments.count == 4 || noSharpening else {
    fail("Usage: swift Scripts/warp_probe.swift INPUT.dng REFERENCE.tif OUTPUT.bin [--no-sharpening]")
}
let input = URL(fileURLWithPath: CommandLine.arguments[1])
let reference = URL(fileURLWithPath: CommandLine.arguments[2])
let output = URL(fileURLWithPath: CommandLine.arguments[3])
guard input.pathExtension.lowercased() == "dng",
      let source = CGImageSourceCreateWithURL(input as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      properties[kCGImagePropertyDNGDictionary] != nil,
      let raw = CIRAWFilter(imageURL: input), raw.isLensCorrectionSupported,
      raw.orientation == .up || raw.orientation == .left else {
    fail("Expected a DNG with supported orientation and lens correction.")
}
if noSharpening {
    guard raw.isSharpnessSupported else { fail("RAW sharpening control unavailable.") }
    raw.sharpnessAmount = 0
}
raw.isLensCorrectionEnabled = false
guard let image = raw.outputImage, !raw.isLensCorrectionEnabled else {
    fail("Cannot decode with lens correction disabled.")
}

guard let tiff = CGImageSourceCreateWithURL(reference as CFURL, nil),
      CGImageSourceGetType(tiff) as String? == UTType.tiff.identifier,
      CGImageSourceGetCount(tiff) == 1,
      let metadata = CGImageSourceCopyPropertiesAtIndex(tiff, 0, nil) as? [CFString: Any],
      metadata[kCGImagePropertyProfileName] != nil,
      (metadata[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
      let frame = CGImageSourceCreateImageAtIndex(tiff, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
      frame.bitsPerComponent == 16, frame.width > 0, frame.height > 0,
      image.extent.size == CGSize(width: frame.width, height: frame.height),
      let profile = frame.colorSpace, profile.model == .rgb,
      let linear = CGColorSpaceCreateExtendedLinearized(profile),
      CGColorSpaceUsesExtendedRange(linear), linear.supportsOutput else {
    fail("Expected a matching upright RGB16 TIFF with a linearisable ICC profile.")
}

// Keep the decoder's default processing. Avoid an integer bitmap or an
// encoded intermediate before applying the DNG warp in the caller.
guard let device = MTLCreateSystemDefaultDevice() else { fail("Metal is unavailable.") }
let context = CIContext(mtlDevice: device, options: [
    .workingFormat: CIFormat.RGBAf.rawValue, .cacheIntermediates: false
])
let stride = frame.width * 4 * MemoryLayout<Float>.stride
var pixels = Data(count: stride * frame.height)
pixels.withUnsafeMutableBytes { buffer in
    context.render(image, toBitmap: buffer.baseAddress!, rowBytes: stride,
                   bounds: image.extent, format: .RGBAf, colorSpace: linear)
}
do {
    try pixels.write(to: output, options: .withoutOverwriting)
    let report: [String: Any] = ["width": frame.width, "height": frame.height,
                                 "orientation": raw.orientation.rawValue,
                                 "lensCorrectionEnabled": raw.isLensCorrectionEnabled,
                                 "sharpness": raw.sharpnessAmount]
    print(String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self))
} catch {
    fail("Could not write the camera probe output.")
}
