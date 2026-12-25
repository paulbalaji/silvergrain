import CoreGraphics
import Foundation
import Grain
import GrainZig

// Explicit as-shot diagnostic, independent of the catalogue and Apple RAW.
enum NativeExport {
    enum Mode: String {
        case q3Profile = "--q3-profile"
        case q3SDR = "--q3-sdr"
        case q3Import = "--q3-import"
        case q3ImportDetail = "--q3-import-detail"
        case q3ImportPair = "--q3-import-pair"
        case iphoneSDR = "--iphone-sdr"
        case iphoneImport = "--iphone-import"
        case gr3SDR = "--gr3-sdr"
        case gr3Import = "--gr3-import"
        case gr3ImportDetail = "--gr3-import-detail"
        case eos5d4SDR = "--5d4-sdr"
        case eos5d4ColorDetail = "--5d4-color-detail"
        case eos5d4Import = "--5d4-import"
        case zrSDR = "--zr-sdr"
        case zrImport = "--zr-import"
        case a7ivImport = "--a7iv-import"
        case a7ivImportNoise = "--a7iv-import-noise"
        case a7ivSDR = "--a7iv-sdr"
        case a7ivSDRNoise = "--a7iv-sdr-noise"
        case a7ivMonoNoise = "--a7iv-mono-noise"

        var isPhone: Bool { self == .iphoneSDR || self == .iphoneImport }
        var isZR: Bool { self == .zrSDR || self == .zrImport }
        var isGR3Import: Bool { self == .gr3Import || self == .gr3ImportDetail }
        var isGR3: Bool { self == .gr3SDR || isGR3Import }
        var is5D4: Bool { self == .eos5d4SDR || self == .eos5d4ColorDetail || self == .eos5d4Import }
        var isA7IVImport: Bool { self == .a7ivImport || self == .a7ivImportNoise }
        var signedSony: Bool { self == .a7ivSDRNoise || self == .a7ivMonoNoise || self == .a7ivImportNoise }
        var isA7IV: Bool { self == .a7ivSDR || self == .a7ivImport || signedSony }
        var isImport: Bool {
            self == .iphoneImport || self == .q3Import || self == .q3ImportDetail || self == .q3ImportPair ||
                isGR3Import || self == .eos5d4Import || isA7IVImport || self == .zrImport
        }
        var camera: String {
            if isPhone { return "iPhone 18 Pro" }
            if isZR { return "Nikon ZR" }
            if is5D4 { return "5D Mark IV" }
            if isA7IV { return "α7 IV" }
            return isGR3 ? "GR III" : "Q3"
        }

        var original: String {
            if isZR { return "ORIGINAL.NEF" }
            return isA7IV ? "ORIGINAL.ARW" : is5D4 ? "ORIGINAL.CR2" : "ORIGINAL.dng"
        }
    }

    static func run(_ arguments: [String], mode: Mode) async throws {
        let sdr = mode != .q3Profile
        let embedded = mode == .iphoneImport
        let perturbed = sdr && !mode.isImport && arguments.last == "--perturbed"
        let arguments = arguments.dropLast(perturbed ? 1 : 0)
        let monoNeutral = mode == .iphoneSDR && arguments.last == "--mono-neutral"
        if monoNeutral {
            guard perturbed && arguments.count == 4 && !arguments.contains("--perturbed") else {
                throw Failure("Expected --iphone-sdr ORIGINAL.DNG PROFILE.dcp NEW.tif --mono-neutral --perturbed")
            }
        } else if embedded {
            guard arguments.count == 2 && !arguments.contains("--perturbed") else {
                throw Failure("Expected --iphone-import ORIGINAL.DNG NEW.tif")
            }
        } else if mode.isA7IVImport {
            guard arguments.count == 5 && !arguments.contains("--perturbed") else {
                throw Failure("Expected \(mode.rawValue) ORIGINAL.ARW PROFILE.dcp NEW.tif COLOR.xmp PROFILE.lcp")
            }
        } else if mode == .eos5d4ColorDetail {
            guard arguments.count == 4 && !arguments.contains("--perturbed") else {
                throw Failure("Expected \(mode.rawValue) ORIGINAL.CR2 PROFILE.dcp NEW.tif COLOR.xmp [--perturbed]")
            }
        } else if mode == .a7ivSDRNoise {
            guard (3...4).contains(arguments.count) && !arguments.contains("--perturbed") else {
                throw Failure("Expected \(mode.rawValue) ORIGINAL.ARW PROFILE.dcp NEW.tif [COLOR.xmp] [--perturbed]")
            }
        } else if mode == .a7ivMonoNoise {
            guard arguments.count == 4 && !arguments.contains("--perturbed") else {
                throw Failure("Expected \(mode.rawValue) ORIGINAL.ARW PROFILE.dcp NEW.tif MONO.xmp [--perturbed]")
            }
        } else if mode.isImport {
            guard arguments.count == 4 && !arguments.contains("--perturbed") else {
                let output = mode == .q3ImportPair ? "NEW_FOLDER" : "NEW.tif"
                throw Failure("Expected \(mode.rawValue) \(mode.original) PROFILE.dcp \(output) COLOR.xmp")
            }
        } else if sdr {
            guard (3...4).contains(arguments.count) && !arguments.contains("--perturbed") else {
                throw Failure("Expected \(mode.rawValue) \(mode.original) PROFILE.dcp NEW.tif [LOOK.xmp] [--perturbed]")
            }
        } else if arguments.count != 3 {
            throw Failure("Expected --q3-profile ORIGINAL.dng PROFILE.dcp NEW.tif|NEW.jpg")
        }
        let output = URL(fileURLWithPath: arguments[embedded ? 1 : 2])
        let pair = mode == .q3ImportPair
        let destination = pair ? output.appending(path: "native.tif") : output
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
        if FileManager.default.fileExists(atPath: output.path) ||
            (try? FileManager.default.destinationOfSymbolicLink(atPath: output.path)) != nil {
            throw Failure("Destination already exists.")
        }
        let look = arguments.count >= 4 && !monoNeutral ? try SDRLook(read(arguments[3], limit: 1 << 20)) : nil
        if mode.isImport && !embedded && look?.name != "Adobe Color" {
            throw Failure("\(mode.camera) import requires Adobe Color.")
        }
        if mode == .eos5d4ColorDetail && look?.name != "Adobe Color" {
            throw Failure("\(mode.rawValue) requires Adobe Color.")
        }
        if mode == .a7ivSDRNoise, let look, look.name != "Adobe Color" {
            throw Failure("\(mode.rawValue) accepts only neutral or Adobe Color.")
        }
        if mode == .a7ivMonoNoise && look?.monochrome != true {
            throw Failure("\(mode.rawValue) requires Adobe Monochrome.")
        }
        let lens = mode.isA7IVImport ? try read(arguments[4], limit: 1 << 20) : nil
        let profile = embedded ? nil : arguments[1]
        let (image, unfiltered) = try render(original: arguments[0], profile: profile, mode: mode, look: look,
                                             lens: lens, perturbed: perturbed, monoNeutral: monoNeutral)
        if pair {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        }
        let engine = Imaging(previews: destination.deletingLastPathComponent())
        if jpeg {
            try await engine.writeRenderedJPEG(image, to: destination, options: ExportOptions())
        } else {
            try await engine.writeRenderedTIFF(image, to: destination)
            if let unfiltered {
                try await engine.writeRenderedTIFF(unfiltered, to: output.appending(path: "plain.tif"))
            }
        }
        let interpolation = switch mode {
        case .iphoneSDR, .iphoneImport: "linear DNG"
        case .q3ImportDetail: "relative + import detail"
        case .gr3ImportDetail: "directional + ISO 500 detail"
        case .eos5d4ColorDetail: "directional + high-ISO color detail"
        case .q3SDR, .q3Import, .q3ImportPair: "relative"
        case .zrSDR, .zrImport: "directional + relative"
        case .a7ivSDRNoise, .a7ivMonoNoise, .a7ivImportNoise: "signed reconstruction"
        case .gr3SDR: "edge-aware green"
        case .gr3Import: "Bayer"
        case .q3Profile, .eos5d4SDR, .eos5d4Import, .a7ivSDR, .a7ivImport: "directional"
        }
        let exposure = perturbed ? " · +1 EV" : ""
        let treatment = switch mode {
        case .iphoneImport: "embedded profile · ProPhoto RGB · Apple ProRaw"
        case .q3Profile: "fitted SDR · sRGB"
        default: "fitted SDR · ProPhoto RGB · " + (look?.name ?? (monoNeutral ? "Monochrome neutral" : "neutral"))
        }
        let note = mode.isImport ? " · untouched import" : look?.monochrome == true ? " · omits +8 Clarity" : ""
        print("\(mode.camera) \(interpolation)\(exposure) · \(treatment)\(note) · \(image.width) × \(image.height)")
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

    private static func render(original: String, profile: String?, mode: Mode, look: SDRLook?,
                               lens: Data?, perturbed: Bool, monoNeutral: Bool) throws -> (CGImage, CGImage?) {
        let sdr = mode != .q3Profile
        let raw = try read(original, limit: 256 << 20)
        let dcp = try profile.map { try read($0, limit: 64 << 20) }
        let shading = try lens.map(SonyShading.init)
        return try raw.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { throw Failure("Empty input.") }
            var width = 0, height = 0
            if mode.is5D4 {
                guard sg_5d4_dimensions(source, bytes.count, &width, &height) else {
                    throw Failure("Expected a supported full-size 5D Mark IV CR2.")
                }
            } else if mode.isA7IV {
                (width, height) = (7008, 4672)
            } else if mode.isZR {
                (width, height) = (6048, 4032)
            } else if mode.isPhone {
                (width, height) = (6048, 8064)
            } else if mode.isGR3 {
                guard sg_gr3_dimensions(source, bytes.count, &width, &height) else {
                    throw Failure("Expected a supported full-size GR III DNG.")
                }
            } else {
                var geometry = [Double](repeating: 0, count: 17)
                guard sg_q3_geometry(source, bytes.count, &geometry) else {
                    throw Failure("Expected a supported full-size Q3 DNG.")
                }
                (width, height) = (Int(geometry[0]), Int(geometry[1]))
            }
            var pixels = Data(count: width * height * 8)
            var plain = Data(count: mode == .q3ImportPair ? pixels.count : 0)
            try Task.checkCancellation()
            let status = pixels.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) -> Int32 in
                let rgba = output.bindMemory(to: UInt16.self).baseAddress
                guard let dcp else {
                    return sg_iphone_import(source, bytes.count, rgba, width, height)
                }
                return dcp.withUnsafeBytes { input in
                    let profile = input.bindMemory(to: UInt8.self).baseAddress
                    guard sdr else {
                        return sg_q3_profile(source, bytes.count, profile, input.count, rgba, width, height)
                    }
                    return (look?.table ?? []).withUnsafeBufferPointer { table in
                        (look?.points ?? []).withUnsafeBytes { curve in
                            let points = curve.bindMemory(to: UInt8.self).baseAddress
                            let mono = look?.monochrome ?? false
                            if mode == .q3ImportDetail {
                                return sg_q3_import_detail(source, bytes.count, profile, input.count, rgba, width, height,
                                                           table.baseAddress, table.count, points, curve.count)
                            }
                            if mode == .q3ImportPair {
                                return plain.withUnsafeMutableBytes { buffer in
                                    sg_q3_import_pair(source, bytes.count, profile, input.count, rgba,
                                                      buffer.bindMemory(to: UInt16.self).baseAddress, width, height,
                                                      table.baseAddress, table.count, points, curve.count)
                                }
                            }
                            if mode == .a7ivSDRNoise {
                                return sg_a7iv_sdr_noise(source, bytes.count, profile, input.count, rgba, width, height,
                                                         table.baseAddress, table.count, points, curve.count, perturbed)
                            }
                            if mode.isA7IV {
                                return sg_a7iv_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                   table.baseAddress, table.count, points, curve.count, mono,
                                                   mode.signedSony, shading?.samples,
                                                   (shading?.samples.count ?? 0) / 5, shading?.zoom ?? false, perturbed)
                            }
                            if mode == .iphoneSDR {
                                return sg_iphone_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                     table.baseAddress, table.count, points, curve.count, mono, perturbed, monoNeutral)
                            }
                            if mode.isGR3 {
                                return sg_gr3_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                  table.baseAddress, table.count, points, curve.count, mono,
                                                  mode.isImport, mode == .gr3ImportDetail, perturbed)
                            }
                            if mode.is5D4 {
                                return sg_5d4_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                  table.baseAddress, table.count, points, curve.count, mono,
                                                  mode.isImport, perturbed, mode == .eos5d4ColorDetail)
                            }
                            if mode.isZR {
                                return sg_zr_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                 table.baseAddress, table.count, points, curve.count, mono,
                                                 mode.isImport, perturbed)
                            }
                            return sg_q3_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                             table.baseAddress, table.count, points, curve.count, mono,
                                             mode.isImport, perturbed)
                        }
                    }
                }
            }
            guard status == 0 else {
                if status == 10 { throw Failure("Invalid or mismatched Sony RAW lens profile.") }
                if status == 9 && mode == .eos5d4ColorDetail {
                    throw Failure("5D Mark IV color detail requires ISO 2500–8000 and high optical black levels.")
                }
                if status == 9 && mode == .gr3ImportDetail {
                    throw Failure("GR III detail requires a supported ISO 500 DNG.")
                }
                if status == 9 && mode == .q3ImportDetail {
                    throw Failure("Q3 import detail requires ISO 100 to 500 or 3200 to 12500.")
                }
                if status == 9 && mode == .q3ImportPair {
                    throw Failure("Q3 import pair requires ISO 100–500.")
                }
                if status == 9 && mode.signedSony {
                    throw Failure("\(mode.rawValue) requires a lossless α7 IV ARW at ISO 12800.")
                }
                if status == 9 { throw Failure("\(mode.camera) import requires a valid EXIF ISO.") }
                if status == 8 { throw Failure("Unsupported Look or mismatched base profile.") }
                if status == 4 { throw Failure("Unsupported or mismatched \(mode.camera) camera profile.") }
                if status == 1 && mode.isPhone { throw Failure("Expected a supported linear iPhone 18 Pro DNG.") }
                if status == 2 && mode == .iphoneImport { throw Failure("Invalid iPhone 18 Pro output dimensions.") }
                if status == 3 && mode == .iphoneImport { throw Failure("Invalid embedded profile or iPhone 18 Pro processing failure.") }
                if status == 1 && mode.isZR { throw Failure("Expected a supported upright lossless Nikon ZR NEF.") }
                if status == 1 && mode.isA7IV { throw Failure("Expected a supported upright full-size α7 IV ARW.") }
                throw Failure("Unsupported \(mode.camera) input or rendering failure (\(status)).")
            }
            // The buffer is already encoded. A second Core Image render
            // would introduce another colour transform and lose 16-bit precision.
            let layout = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            func wrap(_ pixels: Data) throws -> CGImage {
                guard let provider = CGDataProvider(data: pixels as CFData),
                      let space = sdr ? proPhoto() : CGColorSpace(name: CGColorSpace.sRGB),
                      let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                          bytesPerRow: width * 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: layout),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                else { throw Failure("Cannot wrap rendered \(mode.camera) pixels.") }
                return image
            }
            return try (wrap(pixels), plain.isEmpty ? nil : wrap(plain))
        }
    }
}
