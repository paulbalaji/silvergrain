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
        case q3ResponsePair = "--q3-response-pair"
        case iphoneSDR = "--iphone-sdr"
        case iphoneImport = "--iphone-import"
        case gr3SDR = "--gr3-sdr"
        case gr3Import = "--gr3-import"
        case gr3ImportDetail = "--gr3-import-detail"
        case r6SDR = "--r6-sdr"
        case r6Lens = "--r6-lens"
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
        var isQ3Pair: Bool { self == .q3ImportPair || self == .q3ResponsePair }
        var isImport: Bool {
            self == .iphoneImport || self == .q3Import || self == .q3ImportDetail || isQ3Pair ||
                isGR3Import || self == .eos5d4Import || isA7IVImport || self == .zrImport
        }
        var camera: String {
            if self == .r6SDR || self == .r6Lens { return ProfileCamera.r6.rawValue }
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
        let pair = mode == .q3ImportPair
        let response = mode == .q3ResponsePair
        let withDetail = pair && arguments.last == "--with-detail"
        let sdr = mode != .q3Profile
        let embedded = mode == .iphoneImport
        let perturbed = sdr && !mode.isImport && arguments.last == "--perturbed"
        let inputs = arguments.dropLast(perturbed || withDetail ? 1 : 0)
        let replaySource = inputs.last == "--replay-source"
        let arguments = inputs.dropLast(replaySource ? 1 : 0)
        let monoNeutral = (mode == .iphoneSDR || mode == .q3SDR) && arguments.last == "--mono-neutral"
        if response {
            guard !replaySource, arguments.count == 4, !arguments.contains(where: { $0.hasPrefix("--") }) else {
                throw Failure("Expected \(mode.rawValue) ORIGINAL.dng PROFILE.dcp NEW_FOLDER COLOR.xmp")
            }
        } else if mode == .r6Lens {
            guard !replaySource, !perturbed, (3...4).contains(arguments.count),
                  !arguments.contains(where: { $0.hasPrefix("--") }),
                  URL(fileURLWithPath: arguments[0]).pathExtension.lowercased() == "cr3" else {
                throw Failure("Expected --r6-lens ORIGINAL.CR3 PROFILE.dcp NEW.tif [COLOR.xmp]")
            }
        } else if mode == .r6SDR {
            guard arguments.count == 4 || (!replaySource && arguments.count == 3),
                  !arguments.contains(where: { $0.hasPrefix("--") }),
                  ["cr3", "dng"].contains(URL(fileURLWithPath: arguments[0]).pathExtension.lowercased()) else {
                let options = replaySource ? "MONO.xmp --replay-source" : "[LOOK.xmp]"
                throw Failure("Expected \(mode.rawValue) ORIGINAL.CR3|CONVERTED.DNG PROFILE.dcp NEW.tif \(options) [--perturbed]")
            }
        } else if replaySource || arguments.contains("--replay-source") {
            let validCount = switch mode {
            case .q3SDR, .gr3SDR, .gr3Import, .a7ivSDR, .iphoneSDR: arguments.count == 4
            case .eos5d4SDR: (3...4).contains(arguments.count)
            default: false
            }
            guard replaySource, validCount, !arguments.contains(where: { $0.hasPrefix("--") }) else {
                throw Failure("Expected --5d4-sdr ORIGINAL.CR2 PROFILE.dcp NEW.tif [MONO.xmp] --replay-source [--perturbed] or " +
                              "--q3-sdr ORIGINAL.dng PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed] or " +
                              "--a7iv-sdr ORIGINAL.ARW PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed] or " +
                              "--iphone-sdr ORIGINAL.DNG PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed] or " +
                              "--gr3-import ORIGINAL.dng PROFILE.dcp NEW.tif COLOR.xmp --replay-source or " +
                              "--gr3-sdr ORIGINAL.dng PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed]")
            }
        } else if monoNeutral {
            guard arguments.count == 4 && !arguments.contains("--perturbed") else {
                throw Failure("Expected \(mode.rawValue) \(mode.original) PROFILE.dcp NEW.tif --mono-neutral [--perturbed]")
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
            guard arguments.count == 4, !arguments.contains("--perturbed"), !(pair && arguments.contains("--with-detail")) else {
                let output = pair ? "NEW_FOLDER COLOR.xmp [--with-detail]" : "NEW.tif COLOR.xmp"
                throw Failure("Expected \(mode.rawValue) \(mode.original) PROFILE.dcp \(output)")
            }
        } else if sdr {
            guard (3...4).contains(arguments.count) && !arguments.contains("--perturbed") else {
                throw Failure("Expected \(mode.rawValue) \(mode.original) PROFILE.dcp NEW.tif [LOOK.xmp] [--perturbed]")
            }
        } else if arguments.count != 3 {
            throw Failure("Expected --q3-profile ORIGINAL.dng PROFILE.dcp NEW.tif|NEW.jpg")
        }
        let output = URL(fileURLWithPath: arguments[embedded ? 1 : 2])
        let destination = mode.isQ3Pair ? output.appending(path: response ? "import.tif" : "native.tif") : output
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
        let look = arguments.count >= 4 && !monoNeutral ? try SDRLook(Imaging.readCameraFile(URL(fileURLWithPath: arguments[3]), limit: 1 << 20)) : nil
        if replaySource, mode != .gr3Import, let look, !look.monochrome {
            if mode != .eos5d4SDR {
                throw Failure("\(mode.camera) --replay-source requires Adobe Monochrome.")
            }
            throw Failure("--replay-source accepts only neutral or Adobe Monochrome.")
        }
        if mode.isImport && !embedded && look?.name != "Adobe Color" {
            throw Failure("\(mode.camera) import requires Adobe Color.")
        }
        if mode == .eos5d4ColorDetail && look?.name != "Adobe Color" {
            throw Failure("\(mode.rawValue) requires Adobe Color.")
        }
        if mode == .a7ivSDRNoise || mode == .r6Lens, let look, look.name != "Adobe Color" {
            throw Failure("\(mode.rawValue) accepts only neutral or Adobe Color.")
        }
        if mode == .a7ivMonoNoise && look?.monochrome != true {
            throw Failure("\(mode.rawValue) requires Adobe Monochrome.")
        }
        let lens = mode.isA7IVImport ? try Imaging.readCameraFile(URL(fileURLWithPath: arguments[4]), limit: 1 << 20) : nil
        let profile = embedded ? nil : arguments[1]
        let (image, companion, detail) = try render(
            original: arguments[0], profile: profile, mode: mode, look: look,
            lens: lens, perturbed: perturbed, monoNeutral: monoNeutral,
            replaySource: replaySource, withDetail: withDetail)
        if mode.isQ3Pair {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        }
        let engine = Imaging(previews: destination.deletingLastPathComponent())
        if jpeg {
            try await engine.writeRenderedJPEG(image, to: destination, options: ExportOptions())
        } else {
            try await engine.writeRenderedTIFF(image, to: destination)
            if let companion {
                try await engine.writeRenderedTIFF(companion, to: output.appending(path: response ? "color.tif" : "plain.tif"))
            }
            if let detail {
                try await engine.writeRenderedTIFF(detail, to: output.appending(path: "detail.tif"))
            }
        }
        let interpolation = switch mode {
        case .iphoneSDR, .iphoneImport: replaySource ? "linear DNG replay source" : "linear DNG"
        case .q3ImportDetail: "relative + import detail"
        case .gr3ImportDetail: "directional + ISO 500 detail"
        case .eos5d4ColorDetail: "directional + high-ISO colour detail"
        case .r6Lens: "relative + lens profile · automatic CA off"
        case .q3SDR, .r6SDR: replaySource ? "relative replay source" : "relative"
        case .eos5d4SDR where replaySource, .a7ivSDR where replaySource: "directional replay source"
        case .eos5d4SDR, .eos5d4Import: "directional (adaptive on qualifying upright ISO 100 scenes)"
        case .q3Import: "relative (import detail with Adobe Standard v2 at ISO 100–500)"
        case .q3ResponsePair: "relative"
        case .q3ImportPair: withDetail ? "relative replay pair + import detail" : "relative replay pair"
        case .zrSDR, .zrImport: "directional + relative"
        case .a7ivSDRNoise, .a7ivMonoNoise, .a7ivImportNoise: "signed reconstruction"
        case .gr3SDR: replaySource ? "edge-aware green replay source" : "edge-aware green"
        case .gr3Import: replaySource ? "Bayer replay source" : "Bayer"
        case .q3Profile, .a7ivSDR, .a7ivImport: "directional"
        }
        let exposure = perturbed ? " · +1 EV" : ""
        let treatment = switch mode {
        case .iphoneImport: "embedded profile · ProPhoto RGB · Apple ProRaw"
        case .q3Profile: "fitted SDR · sRGB"
        default: "fitted SDR · ProPhoto RGB · " + (look?.name ?? (monoNeutral ? "Monochrome neutral" : "neutral"))
        }
        let note: String
        if response {
            note = " · color.tif controlled Adobe Color · import.tif untouched import"
        } else if mode.isImport {
            note = " · untouched import"
        } else if look?.monochrome != true {
            note = ""
        } else if mode == .iphoneSDR && !replaySource {
            note = " · approximates +8 Clarity"
        } else if mode == .q3SDR && !replaySource {
            note = " · approximates +8 Clarity at ISO 100–500"
        } else if mode == .a7ivSDR && !replaySource {
            note = " · approximates +8 Clarity on compressed ISO 250 and lossless ISO 100"
        } else if mode == .eos5d4SDR && !replaySource {
            note = " · approximates +8 Clarity on upright ISO 100 CR2s"
        } else if mode == .gr3SDR && !replaySource {
            note = " · approximates +8 Clarity at ISO 320–500"
        } else if mode == .zrSDR || (mode == .r6SDR && !replaySource) {
            note = " · approximates +8 Clarity at ISO 100"
        } else {
            note = " · omits +8 Clarity"
        }
        print("\(mode.camera) \(interpolation)\(exposure) · \(treatment)\(note) · \(image.width) × \(image.height)")
    }

    private static func render(original: String, profile: String?, mode: Mode, look: SDRLook?,
                               lens: Data?, perturbed: Bool, monoNeutral: Bool,
                               replaySource: Bool, withDetail: Bool) throws -> (CGImage, CGImage?, CGImage?) {
        let sdr = mode != .q3Profile
        let raw = try Imaging.readCameraFile(URL(fileURLWithPath: original), limit: 256 << 20)
        guard let profile else { return (try Imaging.renderProRAW(raw), nil, nil) }
        let dcp = try Imaging.readCameraFile(URL(fileURLWithPath: profile), limit: 64 << 20)
        let camera: ProfileCamera? = switch mode {
        case .eos5d4SDR, .eos5d4Import, .eos5d4ColorDetail: .canon5d4
        case .r6SDR, .r6Lens: .r6
        case .gr3SDR, .gr3Import, .gr3ImportDetail: .gr3
        case .a7ivSDR, .a7ivImport: .a7iv
        case .zrSDR, .zrImport: .zr
        case .iphoneSDR: .iphone
        case .q3SDR, .q3Import: .q3
        default: nil
        }
        let shading = try lens.map(SonyShading.init)
        if let camera {
            return (try Imaging.renderProfileTIFF(raw, camera: camera, dcp: dcp, look: look, imported: mode.isImport,
                                                  detail: mode == .gr3ImportDetail || mode == .eos5d4ColorDetail,
                                                  perturbed: perturbed, r6Lens: mode == .r6Lens,
                                                  monoNeutral: monoNeutral, replaySource: replaySource,
                                                  sonyShading: shading), nil, nil)
        }
        return try raw.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { throw Failure("Empty input.") }
            var width = 0, height = 0
            if mode.isA7IV {
                (width, height) = (7008, 4672)
            } else {
                (width, height) = try Imaging.q3Dimensions(source, count: bytes.count)
            }
            var pixels = Data(count: width * height * 8)
            var companion = Data(count: mode.isQ3Pair ? pixels.count : 0)
            var detail = Data(count: withDetail ? pixels.count : 0)
            try Task.checkCancellation()
            let status = pixels.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) -> Int32 in
                let rgba = output.bindMemory(to: UInt16.self).baseAddress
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
                            if mode.isQ3Pair {
                                return companion.withUnsafeMutableBytes { buffer in
                                    let second = buffer.bindMemory(to: UInt16.self).baseAddress
                                    if mode == .q3ResponsePair {
                                        return sg_q3_color_import(source, bytes.count, profile, input.count, rgba, second,
                                                                  width, height, table.baseAddress, table.count, points, curve.count)
                                    }
                                    return detail.withUnsafeMutableBytes { extra in
                                        sg_q3_import_pair(source, bytes.count, profile, input.count, rgba, second,
                                                          withDetail ? extra.bindMemory(to: UInt16.self).baseAddress : nil,
                                                          width, height, table.baseAddress, table.count, points, curve.count)
                                    }
                                }
                            }
                            if mode == .a7ivSDRNoise {
                                return sg_a7iv_sdr_noise(source, bytes.count, profile, input.count, rgba, width, height,
                                                         table.baseAddress, table.count, points, curve.count, perturbed)
                            }
                            return sg_a7iv_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                               table.baseAddress, table.count, points, curve.count, mono,
                                               mode.signedSony, shading?.samples,
                                               (shading?.samples.count ?? 0) / 5, shading?.zoom ?? false, perturbed)
                        }
                    }
                }
            }
            guard status == 0 else {
                if status == 10 { throw Failure("Invalid or mismatched Sony RAW lens profile.") }
                if status == 9 && mode == .q3ImportDetail {
                    throw Failure("Q3 import detail requires ISO 100 to 500 or 3200 to 12500.")
                }
                if status == 9 && mode == .q3ResponsePair {
                    throw Failure("Q3 response pair requires ISO 100–500.")
                }
                if status == 9 && mode == .q3ImportPair {
                    throw Failure("Q3 import pair requires ISO 100–500.")
                }
                if status == 9 && mode.signedSony {
                    throw Failure("\(mode.rawValue) requires a lossless α7 IV ARW at ISO 12800.")
                }
                if status == 9 { throw Failure("\(mode.camera) import requires a valid EXIF ISO.") }
                if status == 8 { throw Failure("Unsupported profile or mismatched base profile.") }
                if status == 4 && mode == .q3ResponsePair {
                    throw Failure("Unsupported or mismatched Q3 profile. The response pair requires Adobe Standard v2.")
                }
                if status == 4 { throw Failure("Unsupported or mismatched \(mode.camera) camera profile.") }
                if status == 1 && mode.isA7IV { throw Failure("Expected a supported upright full-size α7 IV ARW.") }
                throw Failure("Unsupported \(mode.camera) input or rendering failure (\(status)).")
            }
            func wrap(_ pixels: Data) throws -> CGImage {
                try Imaging.wrapCameraRGB16(pixels, width: width, height: height, proPhoto: sdr)
            }
            return try (wrap(pixels), companion.isEmpty ? nil : wrap(companion), withDetail ? wrap(detail) : nil)
        }
    }
}
