import Foundation
import Grain

// Private scratch directory and ordered inputs are supplied by Scripts/compare.py.
// Emit anonymous indices, field names and built-in look labels only.
@main struct RenderPairs {
    struct Pair: Decodable {
        let raw: String
        let settings: String
        let record: Photo?
        let neutral: Bool?
    }

    struct Result: Encodable {
        let index: Int
        let written: Bool
        var supported = [String]()
        var unsupported = [String]()
        var profile: Preset.ProfileReport?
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

    static func main() async throws {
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
                let source = URL(fileURLWithPath: pair.raw)
                var photo: Photo
                var supported = [String](), unsupported = [String]()
                var profile: Preset.ProfileReport?
                if let record = pair.record {
                    guard record.url.standardizedFileURL == source.standardizedFileURL else {
                        throw Failure("Project record does not match this RAW.")
                    }
                    // Delivery verifies the stored source digest before rendering.
                    photo = record
                } else {
                    photo = try await engine.ingest(source)
                    if pair.neutral != true {
                        let presets = Preset.discover(in: [URL(fileURLWithPath: pair.settings)])
                        guard let preset = presets.presets.first else { throw Failure("No preset") }
                        preset.apply(to: &photo.edits)
                        supported = preset.supported
                        unsupported = preset.unsupported
                        profile = preset.profileReport(after: photo.edits)
                    }
                }
                var options = ExportOptions()
                options.prefix = "frame"
                let plan = try options.plan([photo])
                let folder = root.appending(path: String(index))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let report = try await engine.deliver(plan[0], folder: folder, options: options)
                result = Result(index: index, written: report.written.count == 1,
                                supported: supported, unsupported: unsupported, profile: profile)
            } catch {
                result = Result(index: index, written: false)
            }
            try JSONEncoder().encode(result).write(to: root.appending(path: "\(index).json"))
            print("Pair \(index + 1)/\(pairs.count) · \(result.written ? "rendered" : "failed")")
        }
    }
}
