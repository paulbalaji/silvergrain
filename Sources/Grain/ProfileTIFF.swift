import CoreGraphics
import Foundation
import GrainZig

package enum ProfileCamera: String, Sendable {
    case gr3 = "GR III"
    case zr = "Nikon ZR"

    var dcpModel: String {
        switch self {
        case .gr3: "RICOH GR III"
        case .zr: "Nikon ZR"
        }
    }
}

package enum ExportProfile: String, CaseIterable, Sendable {
    case color = "Adobe Color"
    case monochrome = "Adobe Monochrome"

    func read(for camera: ProfileCamera, from resources: URL) throws -> (Data, SDRLook) {
        let standard = resources.appending(path: "CameraProfiles/Adobe Standard/\(camera.dcpModel) Adobe Standard.dcp")
        let xmp = resources.appending(path: "Settings/Adobe/Profiles/Adobe Raw/\(rawValue).xmp")
        do {
            let dcp = try Imaging.readCameraFile(standard, limit: 64 << 20)
            let look = try SDRLook(Imaging.readCameraFile(xmp, limit: 1 << 20))
            guard look.name == rawValue else { throw Failure("Mismatched Look.") }
            return (dcp, look)
        } catch {
            throw Failure("Cannot read matching \(camera.rawValue) Adobe Standard and \(rawValue) profiles from Lightroom Classic.")
        }
    }
}

extension Photo {
    // Menu hint only. Recheck the layout and ISO on the verified original.
    package var profileCamera: ProfileCamera? {
        switch (format, camera.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case ("DNG", "RICOH GR III"): .gr3
        case ("NEF", "NIKON ZR") where cameraSettings.iso == 100: .zr
        default: nil
        }
    }
}

extension Imaging {
    package func exportProfileTIFF(_ photo: Photo, profile: ExportProfile, resources: URL, to destination: URL) throws {
        try Task.checkCancellation()
        guard let camera = photo.profileCamera else { throw Failure("Select one supported GR III DNG or Nikon ZR NEF.") }
        try exportOriginalTIFF(photo, to: destination) { raw in
            if camera == .zr {
                let supported = raw.withUnsafeBytes { bytes in
                    sg_zr_profile_supported(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
                }
                guard supported else { throw Failure("Expected a supported upright lossless Nikon ZR NEF at ISO 100.") }
            }
            let (dcp, look) = try profile.read(for: camera, from: resources)
            return try Self.renderProfileTIFF(raw, camera: camera, dcp: dcp, look: look)
        }
    }

    // The app supplies a Look at 0 EV. RenderPairs also measures neutral,
    // import and a one-stop adjustment with these decoders.
    package static func renderProfileTIFF(_ raw: Data, camera: ProfileCamera, dcp: Data, look: SDRLook?,
                                          imported: Bool = false, detail: Bool = false,
                                          perturbed: Bool = false) throws -> CGImage {
        try raw.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { throw Failure("Empty input.") }
            var width = 0, height = 0
            switch camera {
            case .gr3:
                guard sg_gr3_dimensions(source, bytes.count, &width, &height) else {
                    throw Failure("Expected a supported full-size GR III DNG.")
                }
            case .zr:
                (width, height) = (6048, 4032)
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
                            case .gr3:
                                return sg_gr3_sdr(source, bytes.count, profile, input.count, rgba, width, height,
                                                  table.baseAddress, table.count, points, curve.count, mono,
                                                  imported, detail, perturbed)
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
            case 1 where camera == .zr: throw Failure("Expected a supported upright lossless Nikon ZR NEF.")
            case 4: throw Failure("Unsupported or mismatched \(camera.rawValue) camera profile.")
            case 8: throw Failure("Unsupported Look or mismatched base profile.")
            case 9 where detail: throw Failure("GR III detail requires a supported ISO 500 DNG.")
            case 9: throw Failure("\(camera.rawValue) import requires a valid EXIF ISO.")
            default: throw Failure("Unsupported \(camera.rawValue) input or rendering failure (\(status)).")
            }
            try Task.checkCancellation()
            return try wrapCameraRGB16(pixels, width: width, height: height, proPhoto: true)
        }
    }
}
