import CryptoKit
import Foundation
import Grain
import GrainZig
import ImageIO

extension Checks {
    static func profileTIFFChecks(_ jpeg: Photo, engine: Imaging, root: URL) async throws {
        let output = root.appending(path: "profile.tif")
        try await expectError("profile export rejects ordinary images") {
            try await engine.exportProfileTIFF(jpeg, profile: .color, resources: root, to: output)
        }
        let controlled: [ExportProfile] = [.color, .monochrome]
        let withDetail: [ExportProfile] = [.color, .importColor, .monochrome]
        try expect(jpeg.exportProfiles.isEmpty, "ordinary images have no profile menu")
        let input = root.appending(path: "ricoh.dng")
        try FileManager.default.copyItem(at: jpeg.url, to: input)
        var record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(jpeg)) as? [String: Any] ?? [:]
        record["url"] = input.absoluteString
        record["camera"] = "RICOH GR III       "
        record["exif"] = [String: Double]()
        let fake = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(fake.profileCamera == .gr3, "GR III export accepts a space-padded camera name")
        do {
            try await engine.exportProfileTIFF(fake, profile: .monochrome, resources: root, to: output)
            throw Failure("Accepted missing profiles")
        } catch {
            try expect(error.localizedDescription.contains("Adobe Monochrome profiles"), "GR III requires the selected profile")
        }
        try expect(fake.exportProfiles == controlled, "GR III needs ISO for import detail only")
        record["exif"] = ["iso": 500]
        let ricoh = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(ricoh.exportProfiles == withDetail, "GR III offers import detail with ISO")
        do {
            try await engine.exportProfileTIFF(ricoh, profile: .importColor, resources: root, to: output)
            throw Failure("Accepted missing profiles")
        } catch {
            try expect(error.localizedDescription.contains("Adobe Color profiles"), "import detail uses the Adobe Color look")
        }
        try Data([0]).write(to: input)
        do {
            try await engine.exportProfileTIFF(fake, profile: .color, resources: root, to: output)
            throw Failure("Accepted changed GR III original")
        } catch {
            try expect(error.localizedDescription.contains("changed since import"), "GR III verifies the original before rendering")
        }
        try FileManager.default.removeItem(at: input)
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed GR III export leaves no TIFF")

        let nef = root.appending(path: "nikon.nef")
        try FileManager.default.copyItem(at: jpeg.url, to: nef)
        record["url"] = nef.absoluteString
        record["camera"] = "NIKON ZR"
        record["exif"] = ["iso": 100]
        let nikon = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(nikon.profileCamera == .zr && nikon.exportProfiles == withDetail, "ZR menu recognises an ISO 100 NEF")
        for iso in [99, 101, 200, 320, 400, 401] {
            var candidate = record
            candidate["exif"] = ["iso": iso]
            let photo = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: candidate))
            try expect(photo.exportProfiles == ((100...400).contains(iso) ? controlled : []),
                       "Nikon ZR profile choices at ISO \(iso)")
        }
        do {
            try await engine.exportProfileTIFF(nikon, profile: .color, resources: root, to: output)
            throw Failure("Accepted mislabeled NEF")
        } catch {
            try expect(error.localizedDescription.contains("lossless Nikon ZR NEF"), "ZR checks verified camera bytes before profiles")
        }
        try FileManager.default.removeItem(at: nef)
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed Nikon ZR export leaves no TIFF")

        let dng = root.appending(path: "leica.dng")
        try FileManager.default.copyItem(at: jpeg.url, to: dng)
        record["url"] = dng.absoluteString
        record["camera"] = "LEICA Q3"
        record["exif"] = ["iso": 100]
        record["width"] = 9520
        record["height"] = 6336
        let leica = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(leica.profileCamera == .q3 && leica.exportProfiles == withDetail, "Leica Q3 menu recognises an ISO 100 DNG")
        do {
            try await engine.exportProfileTIFF(leica, profile: .color, resources: root, to: output)
            throw Failure("Accepted mislabeled DNG")
        } catch {
            try expect(error.localizedDescription.contains("Leica Q3 DNG"), "Q3 checks verified camera bytes before profiles")
        }
        try FileManager.default.removeItem(at: dng)
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed Leica Q3 export leaves no TIFF")

        let cr2 = root.appending(path: "canon.cr2")
        try FileManager.default.copyItem(at: jpeg.url, to: cr2)
        record["url"] = cr2.absoluteString
        record["camera"] = "Canon EOS 5D Mark IV"
        record["exif"] = ["iso": 100]
        record["width"] = 6720
        record["height"] = 4480
        let canon = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(canon.profileCamera == .canon5d4 && canon.exportProfiles == withDetail, "5D Mark IV menu recognises an ISO 100 CR2")
        for iso in [99, 101, 125, 160, 200, 250, 320, 400, 640, 800, 6399, 6400, 6401] {
            var candidate = record
            candidate["exif"] = ["iso": iso]
            let photo = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: candidate))
            let expected = (100...6400).contains(iso) ? controlled : []
            try expect(photo.exportProfiles == expected, "5D Mark IV profile choices at ISO \(iso)")
        }
        for profile in canon.exportProfiles {
            do {
                try await engine.exportProfileTIFF(canon, profile: profile, resources: root, to: output)
                throw Failure("Accepted mislabeled CR2")
            } catch {
                try expect(error.localizedDescription.contains("5D Mark IV CR2"),
                           "5D Mark IV checks verified camera bytes before reading \(profile.lookName)")
            }
        }
        try FileManager.default.removeItem(at: cr2)
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed 5D Mark IV export leaves no TIFF")

        let arw = root.appending(path: "sony.arw")
        try FileManager.default.copyItem(at: jpeg.url, to: arw)
        record["url"] = arw.absoluteString
        record["camera"] = "ILCE-7M4"
        record["width"] = 7008
        record["height"] = 4672
        func sonyPhoto(_ iso: Int, lens: String) throws -> Photo {
            var original = record
            original["exif"] = ["iso": iso]
            original["lens"] = lens
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: original))
        }
        let sony = try sonyPhoto(100, lens: "")
        try expect(sony.profileCamera == .a7iv && sony.exportProfiles == controlled, "Sony α7 IV keeps controlled profiles without a lens")
        for iso in [99, 101, 250, 320, 800, 6400, 6401] {
            let photo = try sonyPhoto(iso, lens: "")
            try expect(photo.exportProfiles == ((100...6400).contains(iso) ? controlled : []),
                       "Sony α7 IV profile choices at ISO \(iso)")
        }
        let prime = "FE 50mm F2.5 G", zoom = "FE 24-105mm F4 G OSS"
        try await checkSonyShading(prime: prime, zoom: zoom)
        for (lens, iso, otherISO) in [(prime, 250, 100), (zoom, 100, 250)] {
            let matched = try sonyPhoto(iso, lens: " \(lens) ")
            let mismatch = try sonyPhoto(otherISO, lens: lens)
            try expect(matched.exportProfiles == withDetail, "Sony \(lens) offers import detail at ISO \(iso)")
            try expect(mismatch.exportProfiles == controlled, "Sony \(lens) stays controlled at ISO \(otherISO)")
        }
        do {
            try await engine.exportProfileTIFF(sony, profile: .color, resources: root, to: output)
            throw Failure("Accepted a mislabeled Sony original")
        } catch {
            try expect(error.localizedDescription.contains("ARW"), "Sony checks verified camera bytes before profiles")
        }
        try FileManager.default.removeItem(at: arw)
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed Sony α7 IV export leaves no TIFF")

        let converted = root.appending(path: "r6.dng")
        try FileManager.default.copyItem(at: jpeg.url, to: converted)
        record["url"] = converted.absoluteString
        record["camera"] = "Canon EOS R6 Mark III"
        record["exif"] = ["iso": 100]
        record["width"] = 6960
        record["height"] = 4640
        for iso in [99, 101, 160, 320, 639, 640, 641, 800, 6400, 6401] {
            var candidate = record
            candidate["exif"] = ["iso": iso]
            let photo = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: candidate))
            try expect(photo.exportProfiles == ((100...6400).contains(iso) ? controlled : []), "R6 Mark III profile choices at ISO \(iso)")
        }
        let r6 = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
        try expect(r6.profileCamera == .r6 && r6.exportProfiles == controlled, "R6 Mark III menu recognises an ISO 100 DNG")
        do {
            try await engine.exportProfileTIFF(r6, profile: .color, resources: root, to: output)
            throw Failure("Accepted mislabeled DNG")
        } catch {
            try expect(error.localizedDescription.contains("R6 Mark III CR3 or converted DNG"), "R6 checks verified DNG bytes before profiles")
        }
        try FileManager.default.removeItem(at: converted)
        try expect(!FileManager.default.fileExists(atPath: output.path), "failed R6 Mark III export leaves no TIFF")

        for photo in [fake, sony, r6] {
            do {
                try await engine.exportProfileTIFF(photo, profile: .importColor, resources: root, to: output)
                throw Failure("Accepted unsupported import detail")
            } catch {
                try expect(error.localizedDescription.contains("Import Detail is unavailable"),
                           "unsupported detail requests fail before reading the original")
            }
        }

        let env = ProcessInfo.processInfo.environment
        if let resources = env["R6_PROFILE_RESOURCES"] {
            for path in [env["R6_CR3"], env["R6_DNG"]].compactMap({ $0 }) {
                try await checkProfileTIFF(.r6, path: path, resources: resources, engine: engine, output: output, expectedISO: 100)
            }
        }
        if let resources = env["A7IV_PROFILE_RESOURCES"] {
            if let path = env["A7IV_LOSSLESS_ARW"], path != env["A7IV_ZOOM_ARW"] {
                try await checkProfileTIFF(.a7iv, path: path, resources: resources, engine: engine, output: output, expectedISO: 100)
            }
            for (key, iso, lens) in [("A7IV_COMPRESSED_ARW", 250.0, 1), ("A7IV_ZOOM_ARW", 100.0, 2)] {
                if let path = env[key] {
                    try await checkProfileTIFF(.a7iv, path: path, resources: resources, engine: engine,
                                               output: output, expectedISO: iso, expectedSonyLens: lens)
                }
            }
        }
        if let path = env["CANON_CR2"], let resources = env["CANON_PROFILE_RESOURCES"] {
            try await checkProfileTIFF(.canon5d4, path: path, resources: resources, engine: engine, output: output, expectedISO: 100)
        }
        if let path = env["Q3_DNG"], let resources = env["Q3_PROFILE_RESOURCES"] {
            try await checkProfileTIFF(.q3, path: path, resources: resources, engine: engine, output: output)
        }
        if let path = env["GR3_DNG"], let resources = env["GR3_PROFILE_RESOURCES"] {
            try await checkProfileTIFF(.gr3, path: path, resources: resources, engine: engine, output: output)
        }
        if let path = env["ZR_NEF"], let resources = env["ZR_PROFILE_RESOURCES"] {
            try await checkProfileTIFF(.zr, path: path, resources: resources, engine: engine, output: output)
        }
        if let path = env["IPHONE_DNG"], let resources = env["IPHONE_PROFILE_RESOURCES"] {
            try await checkProfileTIFF(.iphone, path: path, resources: resources, engine: engine, output: output)
        }
    }

    private static func checkSonyShading(prime: String, zoom: String) async throws {
        func profile(_ lenses: String...) throws -> SonyShading {
            let rows = lenses.map { lens in
                """
                <rdf:li><rdf:Description p:Make="SONY" p:Lens="\(lens)" p:CameraRawProfile="True"
                    p:SensorFormatFactor="1" p:PreferMetadataDistort="True" p:FocusDistance="3"
                    p:FocalLength="50" p:ApertureValue="4">
                  <p:PerspectiveModel><rdf:Description p:Version="2">
                    <p:VignetteModel p:VignetteModelParam1="-0.2" p:VignetteModelParam2="0.1" p:VignetteModelParam3="0"/>
                  </rdf:Description></p:PerspectiveModel>
                </rdf:Description></rdf:li>
                """
            }.joined()
            let xml = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
                xmlns:ps="http://ns.adobe.com/photoshop/1.0/" xmlns:p="http://ns.adobe.com/photoshop/1.0/camera-profile">
              <rdf:RDF><rdf:Description><ps:CameraProfiles><rdf:Seq>\(rows)</rdf:Seq></ps:CameraProfiles></rdf:Description></rdf:RDF>
            </x:xmpmeta>
            """
            return try SonyShading(Data(xml.utf8))
        }
        let primeProfile = try profile(prime), zoomProfile = try profile(zoom)
        try expect(!primeProfile.zoom && zoomProfile.zoom && primeProfile.samples == [50, 4, -0.2, 0.1, 0] &&
                   zoomProfile.samples == primeProfile.samples,
                   "Sony RAW profiles identify each lens and preserve shading coefficient order")
        try await expectError("Sony RAW profiles reject mixed lenses") { _ = try profile(prime, zoom) }
    }

    private static func checkProfileTIFF(_ camera: ProfileCamera, path: String, resources: String,
                                         engine: Imaging, output: URL, expectedISO: Double? = nil,
                                         expectedSonyLens: Int? = nil) async throws {
        var photo = try await engine.ingest(URL(fileURLWithPath: path))
        try expect(photo.profileCamera == camera, "recognised " + camera.rawValue)
        if let expectedISO {
            try expect(photo.cameraSettings.iso == expectedISO, "\(camera.rawValue) fixture expects ISO \(expectedISO)")
        }
        let profiles = URL(fileURLWithPath: resources)
        var withoutLens: URL?
        defer { if let withoutLens { try? FileManager.default.removeItem(at: withoutLens) } }
        if let expectedSonyLens {
            let lens = try Imaging.readCameraFile(photo.url, limit: 256 << 20).withUnsafeBytes { bytes in
                sg_a7iv_import_lens(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }
            try expect(Int(lens) == expectedSonyLens, "Sony original selects the expected RAW lens profile")
            try expect(photo.exportProfiles == [.color, .importColor, .monochrome], "Sony ARW exposes all three profiles")
            let files = FileManager.default
            let missing = output.deletingLastPathComponent().appending(path: "without-lens")
            try files.createDirectory(at: missing, withIntermediateDirectories: false)
            withoutLens = missing
            for directory in ["CameraProfiles", "Settings"] {
                try files.createSymbolicLink(at: missing.appending(path: directory),
                                             withDestinationURL: profiles.appending(path: directory))
            }
            do {
                try await engine.exportProfileTIFF(photo, profile: .importColor, resources: missing, to: output)
                throw Failure("Accepted Sony import without shading")
            } catch {
                try expect(error.localizedDescription.contains("RAW lens profile") && !files.fileExists(atPath: output.path),
                           "Sony import detail requires a local lens profile and leaves no TIFF when missing")
            }
        }
        photo.edits.exposure = 1
        photo.edits.crop = .square
        if camera == .r6 {
            let missing = output.deletingLastPathComponent().appending(path: "missing-profiles")
            do {
                try await engine.exportProfileTIFF(photo, profile: .monochrome, resources: missing, to: output)
                throw Failure("Exported without R6 profiles")
            } catch {
                try expect(error.localizedDescription.contains("Adobe Monochrome profiles") &&
                           !FileManager.default.fileExists(atPath: output.path), "R6 export requires local profiles")
            }
        }
        let cancelled = Task { [photo] in
            withUnsafeCurrentTask { $0?.cancel() }
            try await engine.exportProfileTIFF(photo, profile: .color, resources: profiles, to: output)
        }
        do {
            try await cancelled.value
            throw Failure("Accepted cancelled export")
        } catch is CancellationError {
            try expect(!FileManager.default.fileExists(atPath: output.path), "cancelled \(camera.rawValue) export leaves no TIFF")
        }
        var renders = Set<Data>()
        for profile in photo.exportProfiles {
            let source = profile == .importColor ? profiles : (withoutLens ?? profiles)
            try await engine.exportProfileTIFF(photo, profile: profile, resources: source, to: output)
            let digest = try autoreleasepool {
                guard let file = CGImageSourceCreateWithURL(output as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(file, 0, nil),
                      let pixels = image.dataProvider?.data else { throw Failure("Missing \(camera.rawValue) TIFF pixels") }
                let fullSize = switch camera {
                case .a7iv: image.width == 7008 && image.height == 4672
                case .canon5d4: image.width == 6720 && image.height == 4480
                case .q3: min(image.width, image.height) == 6336 && max(image.width, image.height) == 9520
                case .gr3: min(image.width, image.height) == 4000 && max(image.width, image.height) == 6000
                case .r6: image.width == 6960 && image.height == 4640
                case .zr: image.width == 6048 && image.height == 4032
                case .iphone: image.width == 6048 && image.height == 8064
                }
                try expect(fullSize && image.bitsPerComponent == 16 && image.colorSpace?.model == .rgb &&
                           image.colorSpace?.copyICCData() != nil,
                           "\(camera.rawValue) \(profile.rawValue) exports tagged full-size RGB16 despite crop")
                return Data(SHA256.hash(data: pixels as Data))
            }
            renders.insert(digest)
            try await expectError("\(camera.rawValue) export preserves an existing TIFF") {
                try await engine.exportProfileTIFF(photo, profile: profile, resources: source, to: output)
            }
            try FileManager.default.removeItem(at: output)
        }
        try expect(renders.count == photo.exportProfiles.count, "\(camera.rawValue) profile choices produce distinct pixels")
    }
}
