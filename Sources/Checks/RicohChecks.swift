import CryptoKit
import Foundation
import Grain
import ImageIO

extension Checks {
    static func ricohChecks(_ jpeg: Photo, engine: Imaging, root: URL) async throws {
        let output = root.appending(path: "ricoh.tif")
        try await expectError("GR III export rejects ordinary images") {
            try await engine.exportGR3(jpeg, profile: .color, resources: root, to: output)
        }
        let input = root.appending(path: "ricoh.dng")
        try FileManager.default.copyItem(at: jpeg.url, to: input)
        var record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(jpeg)) as? [String: Any] ?? [:]
        record["url"] = input.absoluteString
        record["camera"] = "RICOH GR III       "
        let fake = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(fake.gr3Candidate, "GR III export accepts a space-padded camera name")
        do {
            try await engine.exportGR3(fake, profile: .monochrome, resources: root, to: output)
            throw Failure("Accepted missing profiles")
        } catch {
            try expect(error.localizedDescription.contains("Adobe Monochrome profiles"), "GR III requires the selected profile")
        }
        try Data([0]).write(to: input)
        do {
            try await engine.exportGR3(fake, profile: .color, resources: root, to: output)
            throw Failure("Accepted changed GR III original")
        } catch {
            try expect(error.localizedDescription.contains("changed since import"), "GR III verifies the original before rendering")
        }
        try FileManager.default.removeItem(at: input)
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed GR III export leaves no TIFF")

        let env = ProcessInfo.processInfo.environment
        guard let path = env["GR3_DNG"], let resources = env["GR3_PROFILE_RESOURCES"] else { return }
        var photo = try await engine.ingest(URL(fileURLWithPath: path))
        photo.edits.exposure = 1
        photo.edits.crop = .square
        let profiles = URL(fileURLWithPath: resources)
        let cancelled = Task { [photo] in
            withUnsafeCurrentTask { $0?.cancel() }
            try await engine.exportGR3(photo, profile: .color, resources: profiles, to: output)
        }
        do {
            try await cancelled.value
            throw Failure("Accepted cancelled export")
        } catch is CancellationError {
            try expect(!FileManager.default.fileExists(atPath: output.path), "cancelled GR III export leaves no TIFF")
        }
        var renders = Set<Data>()
        for profile in RicohProfile.allCases {
            try await engine.exportGR3(photo, profile: profile, resources: profiles, to: output)
            guard let file = CGImageSourceCreateWithURL(output as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(file, 0, nil) else { throw Failure("Missing GR III TIFF") }
            try expect(min(image.width, image.height) == 4000 && max(image.width, image.height) == 6000 &&
                       image.bitsPerComponent == 16 && image.colorSpace?.copyICCData() != nil,
                       "GR III \(profile.rawValue) exports tagged full-size RGB16 despite crop")
            guard let pixels = image.dataProvider?.data else { throw Failure("Missing GR III pixels") }
            renders.insert(Data(SHA256.hash(data: pixels as Data)))
            try await expectError("GR III export preserves an existing TIFF") {
                try await engine.exportGR3(photo, profile: profile, resources: profiles, to: output)
            }
            try FileManager.default.removeItem(at: output)
        }
        try expect(renders.count == 2, "GR III Color and Monochrome produce distinct pixels")
    }
}
