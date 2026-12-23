import Foundation
import Grain
import ImageIO

// One-way, local import. A virtual copy stores its own manifest id.
// Project records use the same original paths and metadata as a normal ingest.
enum ProjectMirror {
    private struct Input: Decodable {
        let id: String
        let master, raw, settings: String?
        let albums: [String]?
        let rating: Int?
        let flag: String?
        let mono, crop, masks, profile: Bool?
        let crop_rect: [Double]?
        let crop_angle: Double?

        func source(relativeTo base: URL) -> URL? {
            guard let raw, !raw.isEmpty, !raw.utf8.contains(0) else { return nil }
            return URL(fileURLWithPath: raw, relativeTo: base).standardizedFileURL.resolvingSymlinksInPath()
        }
    }

    private struct Result: Encodable {
        let id: String
        var supported = [String]()
        var unsupported = [String]()
        var lens: Preset.LensReport?
        var success = false
        var error: String?
    }

    static func run(_ arguments: [String]) async throws {
        guard arguments.count == 3 else {
            throw Failure("Usage: Scripts/zig.sh render -- --mirror manifest.json new.silvergrain cache-directory")
        }
        let manifest = URL(fileURLWithPath: arguments[0])
        let base = manifest.deletingLastPathComponent()
        let report = base.appending(path: "mirror-report.json")
        let project = URL(fileURLWithPath: arguments[1])
        let cache = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let files = FileManager.default
        guard project.pathExtension.lowercased() == "silvergrain" else {
            throw Failure("Choose a new .silvergrain project.")
        }
        for destination in [project, report] {
            guard (try? files.attributesOfItem(atPath: destination.path)) == nil else {
                throw Failure("The project or mirror-report.json already exists.")
            }
        }
        let inputs = try JSONDecoder().decode([Input].self, from: Data(contentsOf: manifest))
        guard !inputs.isEmpty else { throw Failure("Empty manifest.") }
        guard inputs.allSatisfy({ !$0.id.isEmpty && !$0.id.utf8.contains(0) }),
              Set(inputs.map(\.id)).count == inputs.count else {
            throw Failure("Each manifest record needs a distinct, nonempty id.")
        }

        // Imaging writes its own preview files. Stage them privately so even a
        // pre-existing, shared preview cache never has a file replaced.
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        let scratch = cache.appending(path: ".mirror-\(UUID().uuidString)")
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        let engine = Imaging(previews: scratch)

        // Read originals once. Copies may precede their masters and must not
        // inherit a master's independently supplied edits or selection state.
        var originals = [String: Photo]()
        var paths = Set<String>()
        var results = inputs.map { Result(id: $0.id) }
        for (index, input) in inputs.enumerated() where input.master == nil {
            try Task.checkCancellation()
            guard let source = input.source(relativeTo: base),
                  (try? source.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                results[index].error = "Original is missing or unreadable."
                continue
            }
            guard paths.insert(source.path).inserted else {
                results[index].error = "Duplicate original path."
                continue
            }
            do { originals[input.id] = try await engine.ingest(source) }
            catch {
                try Task.checkCancellation()
                results[index].error = "Could not ingest the original or write its preview."
            }
            if index % 25 == 24 { print("Processed \(index + 1)/\(inputs.count)") }
        }

        var photos = [Photo]()
        for (index, input) in inputs.enumerated() where results[index].error == nil {
            try Task.checkCancellation()
            guard var photo = originals[input.master ?? input.id],
                  input.master == nil || input.source(relativeTo: base)?.path == photo.url.path else {
                results[index].error = "Virtual copy has no matching imported master."
                continue
            }
            if input.master != nil { photo.virtualCopy = input.id }
            var result = results[index]
            var applied: Preset?
            if let path = input.settings {
                let file = URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL
                if !path.utf8.contains(0), file.pathExtension.lowercased() == "xmp",
                   (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                   let preset = Preset.discover(in: [file]).presets.first {
                    applied = preset
                    preset.apply(to: &photo)
                    result.supported = preset.supported
                    result.unsupported = preset.unsupported
                } else { result.unsupported.append("settings") }
            }
            // The catalogue can identify settings omitted from the XMP subset.
            if input.mono == true {
                var basic = photo.edits.basic ?? BasicEdits()
                basic.profile = .mono
                photo.edits.basic = basic
                result.unsupported.removeAll { $0 == "ConvertToGrayscale" }
                if !result.supported.contains("ConvertToGrayscale") { result.supported.append("ConvertToGrayscale") }
            }
            if input.crop == true || input.crop_rect != nil || (input.crop_angle ?? 0) != 0 {
                if let rect = input.crop_rect,
                   let source = CGImageSourceCreateWithURL(photo.url as CFURL, nil),
                   let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                   let framing = CropFraming.fromSensor(rect: rect, angle: input.crop_angle ?? 0,
                                                        width: photo.width, height: photo.height,
                                                        orientation: metadata[kCGImagePropertyOrientation] as? Int ?? 1) {
                    photo.edits.framing = framing
                    result.supported.append("HasCrop")
                    if framing.angle != 0 { result.supported.append("CropAngle") }
                } else {
                    result.unsupported.append("HasCrop")
                    if (input.crop_angle ?? 0) != 0 { result.unsupported.append("CropAngle") }
                }
            }
            if input.masks == true { result.unsupported.append("MaskGroupBasedCorrections") }
            if input.profile == true && !result.unsupported.contains("Look") { result.unsupported.append("CameraProfile") }
            if let rating = input.rating, (0...5).contains(rating) { photo.rating = rating }
            else { result.unsupported.append("rating") }
            if let flag = input.flag.flatMap(Flag.init(rawValue:)) { photo.flag = flag }
            else { result.unsupported.append("flag") }
            if let albums = input.albums { photo.albums = Set(albums) }
            else { result.unsupported.append("albums") }
            result.lens = Preset.LensReport(photo: photo, preset: applied, correctable: photo.correctable,
                                            supported: &result.supported, unsupported: &result.unsupported)
            photos.append(photo)
            result.supported.sort()
            result.unsupported = Set(result.unsupported).sorted()
            result.success = true
            results[index] = result
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let summary = try encoder.encode(results)
        guard !photos.isEmpty else {
            try summary.write(to: report, options: .withoutOverwriting)
            throw Failure("No originals could be imported. See mirror-report.json.")
        }
        // Publish only a complete, closed database. No originals or sidecars
        // are copied into the project folder.
        let staged = project.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).silvergrain")
        defer { try? files.removeItem(at: staged) }
        do {
            let library = try Catalogue.project(staged, cache: cache, create: true)
            try library.save(photos)
            for file in try files.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil) {
                let target = library.previews.appending(path: file.lastPathComponent)
                if !files.fileExists(atPath: target.path) { try files.moveItem(at: file, to: target) }
            }
        }
        try files.moveItem(at: staged, to: project)
        try summary.write(to: report, options: .withoutOverwriting)
        print("Mirrored \(photos.count)/\(inputs.count) photos. See mirror-report.json.")
    }
}
