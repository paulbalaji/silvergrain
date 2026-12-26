import Foundation
import Grain
import ImageIO

extension Checks {
    static func comparisonTIFFChecks(_ jpeg: Photo, engine: Imaging, root: URL) async throws {
        let output = root.appending(path: "comparison.tif")
        try await engine.writeComparisonTIFF(jpeg, to: output, decoderExposure: false)
        let data = try Data(contentsOf: output)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Failure("Missing comparison TIFF")
        }
        try expect(image.width == 900 && image.height == 600 && image.bitsPerComponent == 16 &&
                   image.colorSpace?.name == CGColorSpace.sRGB, "comparison TIFF retains full-size RGB16 sRGB pixels")
        try expect(data.range(of: Data("Test Camera".utf8)) == nil &&
                   data.range(of: Data("Exposure2012".utf8)) == nil, "comparison TIFF omits source camera and Develop settings")
        try FileManager.default.removeItem(at: output)
    }

    static func proRAWChecks(_ jpeg: Photo, engine: Imaging, root: URL) async throws {
        let output = root.appending(path: "unedited.tif")
        try await expectError("ProRAW export rejects ordinary images") {
            try await engine.exportUneditedProRAW(jpeg, to: output)
        }
        let invalid = root.appending(path: "invalid.DNG")
        let data = try Data(contentsOf: jpeg.url)
        try data.write(to: invalid)
        var record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(jpeg)) as? [String: Any] ?? [:]
        record["url"] = invalid.absoluteString
        record["camera"] = "iPhone 18 Pro"
        record["width"] = 6048
        record["height"] = 8064
        let fake = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(fake.proRAWCandidate, "ProRAW menu eligibility is independent of file access")
        try await expectError("ProRAW export rejects a misleading catalogue record") {
            try await engine.exportUneditedProRAW(fake, to: output)
        }
        try expect(fake.profileCamera == .iphone, "iPhone profile export recognises a 48 MP DNG record")
        do {
            try await engine.exportProfileTIFF(fake, profile: .color, resources: root, to: output)
            throw Failure("Accepted mislabelled iPhone DNG")
        } catch {
            let message = error.localizedDescription
            try expect(message.contains("iPhone 18 Pro") && message.contains("DNG"),
                       "iPhone profile export checks verified camera bytes before loading profiles")
        }
        try Data([1]).write(to: invalid)
        do {
            try await engine.exportUneditedProRAW(fake, to: output)
            throw Failure("Accepted a changed original")
        } catch {
            try expect(error.localizedDescription.contains("changed since import"), "ProRAW verifies original bytes before decoding")
        }
        try FileManager.default.removeItem(at: invalid)
        try await expectError("offline ProRAW export cannot substitute the cached preview") {
            try await engine.exportUneditedProRAW(fake, to: output)
        }
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed ProRAW export leaves no TIFF")

        guard let path = ProcessInfo.processInfo.environment["IPHONE_DNG"] else { return }
        var phone = try await engine.ingest(URL(fileURLWithPath: path))
        phone.edits.crop = .square
        phone.edits.exposure = 2
        try await engine.exportUneditedProRAW(phone, to: output)
        guard let source = CGImageSourceCreateWithURL(output as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw Failure("Missing ProRAW TIFF")
        }
        try expect(properties[kCGImagePropertyPixelWidth] as? Int == 6048 &&
                   properties[kCGImagePropertyPixelHeight] as? Int == 8064 &&
                   properties[kCGImagePropertyDepth] as? Int == 16 && properties[kCGImagePropertyProfileName] != nil,
                   "ProRAW TIFF retains upright full size and embedded RGB16 colour despite crop")
        try await expectError("ProRAW export refuses an existing TIFF") {
            try await engine.exportUneditedProRAW(phone, to: output)
        }
        try FileManager.default.removeItem(at: output)
    }
}
