import Foundation
import Grain

// Private scratch directory and ordered inputs are supplied by Scripts/compare.py.
// Emit only anonymous indices and field names. Never edit the catalogue or source.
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
    }

    static func main() async throws {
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
                    }
                }
                var options = ExportOptions()
                options.prefix = "frame"
                let plan = try options.plan([photo])
                let folder = root.appending(path: String(index))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let report = try await engine.deliver(plan[0], folder: folder, options: options)
                result = Result(index: index, written: report.written.count == 1,
                                supported: supported, unsupported: unsupported)
            } catch {
                result = Result(index: index, written: false)
            }
            try JSONEncoder().encode(result).write(to: root.appending(path: "\(index).json"))
            print("Pair \(index + 1)/\(pairs.count) · \(result.written ? "rendered" : "failed")")
        }
    }
}
