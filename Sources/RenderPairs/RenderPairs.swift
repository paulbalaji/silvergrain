import AppKit
import Grain

// Private scratch directory and ordered inputs are supplied by Scripts/compare.py.
// Emit anonymous indices, field names and built-in look labels only.
@main struct RenderPairs {
    struct Pair: Decodable {
        let raw: String
        let settings: String
        let record: Photo?
        let neutral: Bool?
        let tiff: Bool?
        let decoderExposure: Bool?
        let proPhotoReference: String?
        let matched: String?
    }

    struct Result: Encodable {
        let index: Int
        let written: Bool
        var supported = [String]()
        var unsupported = [String]()
        var profile: Preset.ProfileReport?
        var lens: Preset.LensReport?
    }

    private static func locate(_ arguments: [String], commit: Bool) async throws {
        guard arguments.count == 3 else {
            throw Failure("Supply a .silvergrain project, the old path and a search folder or chosen replacement.")
        }
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        let paths = arguments.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let project = try Catalogue.project(paths[0], cache: scratch)
        guard let photo = try project.load().first(where: { $0.url.path == paths[1].path }) else {
            throw Failure("The old path is not in this project.")
        }
        if commit {
            let updated = try project.relink(photo, to: paths[2])
            print("Updated \(updated.count) project record(s).")
        } else {
            let engine = Imaging(previews: project.previews)
            let index = try RelinkIndex(files: await engine.files(in: [paths[2]]))
            let paths = index.matches(for: photo).map(\.path)
            print(String(decoding: try JSONEncoder().encode(paths), as: UTF8.self))
        }
    }

    // The app's Lightroom profile export. It refuses unsupported originals and never falls back to Apple RAW.
    private static func exportMatched(_ photo: Photo, profile name: String, with engine: Imaging, to output: URL) async throws {
        guard let profile = ExportProfile(rawValue: name),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.adobe.LightroomClassicCC7"),
              let resources = Bundle(url: app)?.resourceURL else {
            throw Failure("Matched export requires a known profile and Lightroom Classic.")
        }
        try await engine.exportProfileTIFF(photo, profile: profile, resources: resources, to: output)
    }

    static func main() async throws {
        if let arg = CommandLine.arguments.dropFirst().first, let mode = NativeExport.Mode(rawValue: arg) {
            do {
                try await NativeExport.run(Array(CommandLine.arguments.dropFirst(2)), mode: mode)
            } catch {
                FileHandle.standardError.write(Data("\(mode.camera) export failed: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            return
        }
        if CommandLine.arguments.dropFirst().first?.hasPrefix("--r6-") == true {
            FileHandle.standardError.write(Data("R6 Mark III supports --r6-sdr at 0 or +1 EV only, or --r6-lens at 0 EV.\n".utf8))
            exit(1)
        }
        if let mode = CommandLine.arguments.dropFirst().first, mode == "--find-original" || mode == "--relink" {
            do {
                try await locate(Array(CommandLine.arguments.dropFirst(2)), commit: mode == "--relink")
            } catch {
                FileHandle.standardError.write(Data("Locate failed: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            return
        }
        if CommandLine.arguments.dropFirst().first == "--mirror" {
            do {
                try await ProjectMirror.run(Array(CommandLine.arguments.dropFirst(2)))
            } catch {
                FileHandle.standardError.write(Data("Mirror failed: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            return
        }
        guard CommandLine.arguments.count == 2 else { throw Failure("Use Scripts/compare.py") }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let pairs = try JSONDecoder().decode([Pair].self, from: Data(contentsOf: root.appending(path: "inputs.json")))
        let library = try Catalogue(at: root)
        let engine = Imaging(previews: library.previews)
        for (index, pair) in pairs.enumerated() {
            let result: Result
            do {
                guard pair.proPhotoReference == nil || pair.tiff == true else {
                    throw Failure("A reference profile requires TIFF output.")
                }
                let source = URL(fileURLWithPath: pair.raw)
                var photo: Photo
                var supported = [String](), unsupported = [String]()
                var preset: Preset?
                if let record = pair.record {
                    guard record.url.standardizedFileURL == source.standardizedFileURL else {
                        throw Failure("Project record does not match this RAW.")
                    }
                    // Export verifies the stored source digest before rendering.
                    photo = record
                    photo.resolveLensWarp()
                } else {
                    photo = try await engine.ingest(source)
                    if pair.neutral != true {
                        let presets = Preset.discover(in: [URL(fileURLWithPath: pair.settings)])
                        preset = presets.presets.first
                        guard let preset else { throw Failure("No preset") }
                        preset.apply(to: &photo)
                        (supported, unsupported) = preset.support(on: photo)
                    }
                }
                // A project may have been imported under a different system decoder.
                let correctable = pair.record == nil ? photo.correctable : Imaging.supportsLensCorrection(source)
                let lens = Preset.LensReport(photo: photo, preset: preset, correctable: correctable,
                                             supported: &supported, unsupported: &unsupported)
                let profile = preset?.profileReport(after: photo.edits)
                let folder = root.appending(path: String(index))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let written: Bool
                if let matched = pair.matched {
                    try await exportMatched(photo, profile: matched, with: engine, to: folder.appending(path: "frame-0001.tif"))
                    written = true
                } else if pair.tiff == true {
                    try await engine.writeComparisonTIFF(photo, to: folder.appending(path: "frame-0001.tif"),
                                                         decoderExposure: pair.decoderExposure ?? photo.isRaw,
                                                         proPhotoReference: pair.proPhotoReference.map { URL(fileURLWithPath: $0) })
                    written = true
                } else {
                    var options = ExportOptions()
                    options.prefix = "frame"
                    let plan = try options.plan([photo])
                    let report = try await engine.deliver(plan[0], folder: folder, options: options)
                    written = report.written.count == 1
                }
                result = Result(index: index, written: written,
                                supported: supported, unsupported: unsupported, profile: profile, lens: lens)
            } catch {
                result = Result(index: index, written: false)
            }
            try JSONEncoder().encode(result).write(to: root.appending(path: "\(index).json"))
            print("Pair \(index + 1)/\(pairs.count) · \(result.written ? "rendered" : "failed")")
        }
    }
}
