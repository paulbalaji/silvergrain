import CoreImage
import Foundation
import GrainZig

package enum ProfileCamera: String, Sendable {
    case canon5d4 = "5D Mark IV"
    case r6 = "R6 Mark III"
    case gr3 = "GR III"
    case a7iv = "Sony α7 IV"
    case zr = "Nikon ZR"
    case iphone = "iPhone"
    case q3 = "Leica Q3"

    fileprivate var supportsImportDetail: Bool {
        switch self {
        case .q3, .gr3, .canon5d4, .zr, .a7iv: true
        case .iphone, .r6: false
        }
    }

    // Check everything the file itself can decide before profiles are read.
    func profileName(for raw: Data, imported: Bool = false, r6Lens: Bool = false) throws -> String {
        func check(_ supported: (UnsafePointer<UInt8>?, Int) -> Bool) -> Bool {
            raw.withUnsafeBytes { supported($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        }
        switch self {
        case .canon5d4:
            guard check({ sg_5d4_profile_supported($0, $1) }) else {
                throw UnsupportedOriginal("Expected a supported upright full-size 5D Mark IV CR2 at ISO 100.")
            }
            return "Canon EOS 5D Mark IV Adobe Standard"
        case .r6:
            guard check({ sg_r6_supported($0, $1) }) else { throw UnsupportedOriginal(Self.invalidR6) }
            guard !r6Lens || check({ sg_r6_lens_supported($0, $1) }) else { throw UnsupportedOriginal(Self.invalidR6Lens) }
            return "Canon EOS R6 Mark III Adobe Standard"
        case .gr3:
            guard check({ sg_gr3_profile_supported($0, $1, imported) }) else {
                throw UnsupportedOriginal("Expected a supported full-size GR III DNG.")
            }
            return "RICOH GR III Adobe Standard"
        case .q3:
            guard check({ sg_q3_profile_supported($0, $1) }) else {
                throw UnsupportedOriginal("Expected a supported 60 MP Leica Q3 DNG at ISO 100–500.")
            }
            return "LEICA Q3 Adobe Standard v2"
        case .a7iv:
            guard check({ sg_a7iv_profile_supported($0, $1) }) else {
                throw UnsupportedOriginal("Expected an upright Sony α7 IV ARW, compressed at ISO 250 or lossless at ISO 100.")
            }
            guard !imported || check({ sg_a7iv_import_lens($0, $1) != 0 }) else {
                throw UnsupportedOriginal("Sharpening and noise reduction are not available for this Sony α7 IV lens or capture setting.")
            }
            return "Sony ILCE-7M4 Adobe Standard"
        case .zr:
            guard check({ sg_zr_profile_supported($0, $1) }) else {
                throw UnsupportedOriginal("Expected a supported upright lossless Nikon ZR NEF at ISO 100.")
            }
            return "Nikon ZR Adobe Standard"
        case .iphone:
            return try raw.withUnsafeBytes { bytes in
                guard let source = bytes.bindMemory(to: UInt8.self).baseAddress,
                      let model = sg_iphone_profile_model(source, bytes.count) else {
                    throw UnsupportedOriginal("Expected a supported 48 MP ProRAW DNG from an iPhone 18 Pro.")
                }
                return "Apple " + String(cString: model) + " Adobe Standard"
            }
        }
    }

    fileprivate static let invalidR6 =
        "Expected a supported upright lossless R6 Mark III CR3 or converted DNG at ISO 100 with an RF20mm, RF45mm or RF50mm lens."
    fileprivate static let invalidR6Lens = "Expected an upright ISO 100 R6 Mark III CR3 with a supported RF lens table."
}

// The renderer does not cover this file yet. Thrown before decoding. JPEG export
// may use Apple RAW instead. Every other error fails the photo.
package struct UnsupportedOriginal: LocalizedError {
    package let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

package enum ExportProfile: String, Sendable {
    // Scripts pass these values to RenderPairs. Keep them independent of app wording.
    case color, importColor = "import", monochrome = "mono"

    fileprivate static let importUnavailable = Failure("\(importColor.title) is unavailable for this photo.")

    package var lookName: String { self == .monochrome ? "Adobe Monochrome" : "Adobe Color" }
    package var title: String { lookName + (self == .importColor ? " with Sharpening and Noise Reduction" : "") }
    package var fileSuffix: String { lookName + (self == .importColor ? " sharpened" : "") }

    func read(for camera: ProfileCamera, raw: Data, r6Lens: Bool, from resources: URL) throws -> (Data, SDRLook) {
        let name = try camera.profileName(for: raw, imported: self == .importColor, r6Lens: r6Lens)
        let standard = resources.appending(path: "CameraProfiles/Adobe Standard/\(name).dcp")
        let xmp = resources.appending(path: "Settings/Adobe/Profiles/Adobe Raw/\(lookName).xmp")
        do {
            let dcp = try Imaging.readCameraFile(standard, limit: 64 << 20)
            if camera == .q3 {
                let matched = dcp.withUnsafeBytes { bytes in
                    sg_q3_profile_v2(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
                }
                guard matched else { throw Failure("Mismatched Q3 profile.") }
            }
            let look = try SDRLook(Imaging.readCameraFile(xmp, limit: 1 << 20))
            guard look.name == lookName else { throw Failure("Mismatched profile.") }
            return (dcp, look)
        } catch {
            throw Failure("Cannot read matching \(name) and \(lookName) profiles from Lightroom Classic.")
        }
    }
}

// Lightroom opens ProRAW with the DNG's embedded profile instead of Adobe Color.
package enum LightroomLook: Equatable, Sendable {
    case adobe(ExportProfile), embedded
}

extension Photo {
    package var exportProfiles: [ExportProfile] {
        guard let camera = profileCamera else { return [] }
        let offerImport = switch camera {
        case .gr3: (1...65534).contains(cameraSettings.iso ?? 0)
        case .a7iv: SonyShading.supports(self)
        default: camera.supportsImportDetail
        }
        return offerImport ? [.color, .importColor, .monochrome] : [.color, .monochrome]
    }

    // Lightroom's default look for JPEGs, or nil if the renderer would drop an
    // edit or disagree with the lens switch. Crop and rotation happen afterwards.
    package var lightroomLook: LightroomLook? {
        guard let camera = profileCamera else { return nil }
        let imported = exportProfiles.contains(.importColor)
        let corrects = switch camera {
        case .q3, .zr: true
        case .a7iv: imported
        case .r6: edits.lens
        case .canon5d4, .gr3, .iphone: false
        }
        let edited = hasDeliveryEdits(except: [.crop, .lensProfile])
        guard sg_delivery_match(edited, correctable, edits.lens, corrects) else { return nil }
        return camera == .iphone ? .embedded : .adobe(imported ? .importColor : .color)
    }

    // Menu hint only. Recheck the layout and ISO on the verified original.
    package var profileCamera: ProfileCamera? {
        switch (format, camera.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case ("CR2", "Canon EOS 5D Mark IV") where cameraSettings.iso == 100: .canon5d4
        case (let type, "Canon EOS R6 Mark III") where (type == "CR3" || type == "DNG") && cameraSettings.iso == 100: .r6
        case ("DNG", "RICOH GR III"): .gr3
        case ("DNG", "LEICA Q3") where (100...500).contains(cameraSettings.iso ?? 0): .q3
        case _ where proRAWCandidate: .iphone
        case ("ARW", "ILCE-7M4") where cameraSettings.iso == 100 || cameraSettings.iso == 250: .a7iv
        case ("NEF", "NIKON ZR") where cameraSettings.iso == 100: .zr
        default: nil
        }
    }
}

extension Imaging {
    package func exportProfileTIFF(_ photo: Photo, profile: ExportProfile, resources: URL, to destination: URL) throws {
        try Task.checkCancellation()
        guard let camera = photo.profileCamera else { throw Failure("Select one original from a supported camera.") }
        guard photo.exportProfiles.contains(profile) else {
            throw ExportProfile.importUnavailable
        }
        try exportOriginalTIFF(photo, to: destination) { raw in
            try Self.renderProfile(profile, raw: raw, camera: camera, resources: resources)
        }
    }

    private static func renderProfile(_ profile: ExportProfile, raw: Data, camera: ProfileCamera,
                                      resources: URL, r6Lens: Bool = false) throws -> CGImage {
        let (dcp, look) = try profile.read(for: camera, raw: raw, r6Lens: r6Lens, from: resources)
        let imported = profile == .importColor
        let shading = camera == .a7iv && imported ? try SonyShading.read(for: raw, from: resources) : nil
        return try renderProfileTIFF(raw, camera: camera, dcp: dcp, look: look, imported: imported,
                                     r6Lens: r6Lens, sonyShading: shading)
    }

    // Nil means the renderer does not cover this photo yet. Once it accepts the
    // file, any error fails the export instead of changing renderer.
    func matchedFrame(_ photo: Photo, edge: Int, resources: URL) throws -> CGImage? {
        try Task.checkCancellation()
        guard let camera = photo.profileCamera, let look = photo.lightroomLook,
              let stamp = try FileStamp(photo.url), stamp.size <= Self.originalLimit else { return nil }
        let image: CGImage
        do {
            let raw = try Self.verifiedOriginal(photo)
            image = switch look {
            case .embedded: try Self.renderProRAW(raw)
            case .adobe(let profile):
                try Self.renderProfile(profile, raw: raw, camera: camera, resources: resources,
                                       r6Lens: camera == .r6 && photo.edits.lens)
            }
        } catch is UnsupportedOriginal {
            return nil
        } catch let error as Failure {
            throw Failure("Could not match Lightroom. \(error.localizedDescription)")
        }
        var geometry = Edits()
        geometry.apply(photo.edits, groups: [.crop])
        return try render(CIImage(cgImage: image), edits: geometry, edge: edge)
    }

    package static func q3Dimensions(_ source: UnsafePointer<UInt8>, count: Int) throws -> (Int, Int) {
        var geometry = [Double](repeating: 0, count: 17)
        guard sg_q3_geometry(source, count, &geometry) else {
            throw Failure("Expected a supported full-size Q3 DNG.")
        }
        return (Int(geometry[0]), Int(geometry[1]))
    }

    // The app supplies a Look at 0 EV. RenderPairs also measures neutral
    // and a one-stop adjustment with these decoders.
    package static func renderProfileTIFF(_ raw: Data, camera: ProfileCamera, dcp: Data, look: SDRLook?,
                                          imported: Bool = false, detail: Bool = false,
                                          perturbed: Bool = false, r6Lens: Bool = false, monoNeutral: Bool = false,
                                          replaySource: Bool = false, sonyShading: SonyShading? = nil) throws -> CGImage {
        if r6Lens && (camera != .r6 || perturbed || replaySource || (look != nil && look?.name != "Adobe Color")) {
            throw Failure("R6 Mark III lens correction requires neutral or Adobe Color at 0 EV.")
        }
        if imported && !camera.supportsImportDetail {
            throw ExportProfile.importUnavailable
        }
        guard (camera == .a7iv && imported) == (sonyShading != nil) else {
            throw Failure("Sharpening and noise reduction for the Sony α7 IV need a matching lens profile.")
        }
        return try raw.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { throw Failure("Empty input.") }
            var width = 0, height = 0
            switch camera {
            case .canon5d4:
                guard sg_5d4_dimensions(source, bytes.count, &width, &height) else {
                    throw Failure("Expected a supported full-size 5D Mark IV CR2.")
                }
            case .r6:
                guard !detail, !monoNeutral else {
                    throw Failure("R6 Mark III export supports controlled profiles only.")
                }
                if replaySource && look?.monochrome != true {
                    throw Failure("R6 Mark III replay requires controlled Adobe Monochrome.")
                }
                (width, height) = (6960, 4640)
            case .q3:
                if replaySource && (imported || detail || monoNeutral || look?.monochrome != true) {
                    throw Failure("Q3 replay requires controlled Adobe Monochrome.")
                }
                if monoNeutral && (imported || detail || look != nil) {
                    throw Failure("Q3 Monochrome neutral requires controlled input without a profile.")
                }
                (width, height) = try q3Dimensions(source, count: bytes.count)
            case .gr3:
                if replaySource {
                    let valid = imported ? look?.name == "Adobe Color" && !perturbed : look?.monochrome == true
                    guard valid, !detail, !monoNeutral else {
                        throw Failure("GR III replay requires the default Adobe Color import or controlled Adobe Monochrome.")
                    }
                }
                guard sg_gr3_dimensions(source, bytes.count, &width, &height) else {
                    throw Failure("Expected a supported full-size GR III DNG.")
                }
            case .a7iv:
                if replaySource && (imported || detail || monoNeutral || look?.monochrome != true) {
                    throw Failure("α7 IV replay requires controlled Adobe Monochrome.")
                }
                (width, height) = (7008, 4672)
            case .zr:
                (width, height) = (6048, 4032)
            case .iphone:
                if replaySource && (imported || detail || monoNeutral || look?.monochrome != true) {
                    throw Failure("iPhone replay requires controlled Adobe Monochrome.")
                }
                (width, height) = (6048, 8064)
            }
            try Task.checkCancellation()
            var pixels = Data(count: width * height * 8)
            let status = pixels.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                dcp.withUnsafeBytes { input in
                    (look?.table ?? []).withUnsafeBufferPointer { table in
                        (look?.points ?? []).withUnsafeBytes { curve in
                            let profile = input.bindMemory(to: UInt8.self).baseAddress
                            let rgba = output.bindMemory(to: UInt16.self).baseAddress
                            let points = curve.bindMemory(to: UInt8.self).baseAddress
                            let mono = look?.monochrome ?? false
                            switch camera {
                            case .canon5d4:
                                return sg_5d4_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                  table.baseAddress, table.count, points, curve.count, mono,
                                                  imported, perturbed, detail, replaySource)
                            case .r6:
                                if r6Lens {
                                    return sg_r6_lens(source, bytes.count, profile, input.count, rgba, width, height,
                                                      table.baseAddress, table.count, points, curve.count)
                                }
                                return sg_r6_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                 table.baseAddress, table.count, points, curve.count, mono, perturbed, replaySource)
                            case .q3:
                                if replaySource {
                                    return sg_q3_sdr_replay(source, bytes.count, profile, input.count, rgba, width, height,
                                                            table.baseAddress, table.count, points, curve.count, perturbed)
                                }
                                if monoNeutral {
                                    return sg_q3_mono_neutral(source, bytes.count, profile, input.count, rgba, width, height, perturbed)
                                }
                                return sg_q3_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                 table.baseAddress, table.count, points, curve.count, mono,
                                                 imported, perturbed)
                            case .gr3:
                                if replaySource {
                                    return sg_gr3_sdr_replay(source, bytes.count, profile, input.count, rgba, width, height,
                                                             table.baseAddress, table.count, points, curve.count, imported, perturbed)
                                }
                                return sg_gr3_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                  table.baseAddress, table.count, points, curve.count, mono,
                                                  imported, detail, perturbed)
                            case .iphone:
                                return sg_iphone_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                     table.baseAddress, table.count, points, curve.count, mono,
                                                     perturbed, monoNeutral, replaySource)
                            case .a7iv:
                                if replaySource {
                                    return sg_a7iv_sdr_replay(source, bytes.count, profile, input.count, rgba, width, height,
                                                              table.baseAddress, table.count, points, curve.count, perturbed)
                                }
                                return sg_a7iv_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                   table.baseAddress, table.count, points, curve.count, mono,
                                                   false, sonyShading?.samples,
                                                   (sonyShading?.samples.count ?? 0) / 5, sonyShading?.zoom ?? false, perturbed)
                            case .zr:
                                return sg_zr_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                 table.baseAddress, table.count, points, curve.count, mono,
                                                 imported, perturbed)
                            }
                        }
                    }
                }
            }
            switch status {
            case 0: break
            case 1 where r6Lens: throw Failure(ProfileCamera.invalidR6Lens)
            case 1 where camera == .r6: throw Failure(ProfileCamera.invalidR6)
            case 1 where camera == .iphone: throw Failure("Expected a supported 48 MP ProRAW DNG from an iPhone 18 Pro.")
            case 1 where camera == .a7iv: throw Failure("Expected a supported upright full-size α7 IV ARW.")
            case 1 where camera == .zr: throw Failure("Expected a supported upright lossless Nikon ZR NEF.")
            case 4 where camera == .iphone: throw Failure("Unsupported or mismatched iPhone 18 Pro camera profile.")
            case 4 where camera == .r6: throw Failure("Unsupported R6 Mark III camera profile.")
            case 4: throw Failure("Unsupported or mismatched \(camera.rawValue) camera profile.")
            case 8: throw Failure("The Adobe profile is not supported or does not match the camera profile.")
            case 9 where camera == .canon5d4 && detail:
                throw Failure("5D Mark IV colour detail requires ISO 2500–8000 and high optical black levels.")
            case 9 where detail: throw Failure("GR III detail requires a supported ISO 500 DNG.")
            case 9: throw Failure("This \(camera.rawValue) photo needs a valid ISO in its EXIF data.")
            case 10 where camera == .a7iv: throw Failure("The Sony lens profile is invalid or does not match this photo.")
            case 11: throw UnsupportedOriginal("The \(camera.rawValue) white balance is outside the supported range.")
            default: throw Failure("Could not export this \(camera.rawValue) photo. The file may not be supported (code \(status)).")
            }
            try Task.checkCancellation()
            return try wrapCameraRGB16(pixels, width: width, height: height, proPhoto: true)
        }
    }
}
