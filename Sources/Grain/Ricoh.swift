import CoreGraphics
import Foundation
import GrainZig

package enum RicohProfile: String, CaseIterable, Sendable {
    case color = "Adobe Color"
    case monochrome = "Adobe Monochrome"

    func read(from resources: URL) throws -> (Data, SDRLook) {
        let standard = resources.appending(path: "CameraProfiles/Adobe Standard/RICOH GR III Adobe Standard.dcp")
        let xmp = resources.appending(path: "Settings/Adobe/Profiles/Adobe Raw/\(rawValue).xmp")
        do {
            let dcp = try Imaging.readCameraFile(standard, limit: 64 << 20)
            let look = try SDRLook(Imaging.readCameraFile(xmp, limit: 1 << 20))
            guard look.name == rawValue else { throw Failure("Mismatched Look.") }
            return (dcp, look)
        } catch {
            throw Failure("Cannot read matching GR III Adobe Standard and \(rawValue) profiles from Lightroom Classic.")
        }
    }
}

extension Photo {
    package var gr3Candidate: Bool {
        format == "DNG" && camera.trimmingCharacters(in: .whitespacesAndNewlines) == "RICOH GR III"
    }
}

extension Imaging {
    package func exportGR3(_ photo: Photo, profile: RicohProfile, resources: URL, to destination: URL) throws {
        try Task.checkCancellation()
        guard photo.gr3Candidate else { throw Failure("Select one Ricoh GR III DNG.") }
        try exportOriginalTIFF(photo, to: destination) { raw in
            let (dcp, look) = try profile.read(from: resources)
            return try Self.renderGR3(raw, dcp: dcp, look: look)
        }
    }

    // The app always supplies a Look at 0 EV. RenderPairs also measures
    // neutral, import and a one-stop adjustment with the same decoder.
    package static func renderGR3(_ raw: Data, dcp: Data, look: SDRLook?, imported: Bool = false,
                                  detail: Bool = false, perturbed: Bool = false) throws -> CGImage {
        try raw.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { throw Failure("Empty input.") }
            var width = 0, height = 0
            guard sg_gr3_dimensions(source, bytes.count, &width, &height) else {
                throw Failure("Expected a supported full-size GR III DNG.")
            }
            try Task.checkCancellation()
            var pixels = Data(count: width * height * 8)
            let status = pixels.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                dcp.withUnsafeBytes { input in
                    (look?.table ?? []).withUnsafeBufferPointer { table in
                        (look?.points ?? []).withUnsafeBytes { curve in
                            sg_gr3_sdr(source, bytes.count, input.bindMemory(to: UInt8.self).baseAddress, input.count,
                                       output.bindMemory(to: UInt16.self).baseAddress, width, height,
                                       table.baseAddress, table.count, curve.bindMemory(to: UInt8.self).baseAddress,
                                       curve.count, look?.monochrome ?? false, imported, detail, perturbed)
                        }
                    }
                }
            }
            switch status {
            case 0: break
            case 4: throw Failure("Unsupported or mismatched GR III camera profile.")
            case 8: throw Failure("Unsupported Look or mismatched base profile.")
            case 9 where detail: throw Failure("GR III detail requires a supported ISO 500 DNG.")
            case 9: throw Failure("GR III import requires a valid EXIF ISO.")
            default: throw Failure("Unsupported GR III input or rendering failure (\(status)).")
            }
            try Task.checkCancellation()
            return try wrapCameraRGB16(pixels, width: width, height: height, proPhoto: true)
        }
    }
}
