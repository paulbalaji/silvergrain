import Foundation
import Grain

// Private scratch directory and ordered inputs are supplied by Scripts/compare.py.
// Emit only anonymous indices and field names. Never edit the catalogue or source.
@main struct RenderPairs {
    struct Pair: Decodable {
        let raw: String
        let settings: String
    }

    struct Result: Encodable {
        let index: Int
        let written: Bool
        var supported = [String]()
        var unsupported = [String]()
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw Failure("Use Scripts/compare.py") }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let pairs = try JSONDecoder().decode([Pair].self, from: Data(contentsOf: root.appending(path: "inputs.json")))
        let library = try Catalogue(at: root)
        let engine = Imaging(previews: library.previews)
        for (index, pair) in pairs.enumerated() {
            let result: Result
            do {
                let source = URL(fileURLWithPath: pair.raw)
                let presets = Preset.discover(in: [URL(fileURLWithPath: pair.settings)])
                guard let preset = presets.presets.first else { throw Failure("No preset") }
                var photo = try await engine.ingest(source)
                preset.apply(to: &photo.edits)
                var options = ExportOptions()
                options.prefix = "frame"
                let plan = try options.plan([photo])
                let folder = root.appending(path: String(index))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let report = try await engine.deliver(plan[0], folder: folder, options: options)
                result = Result(index: index, written: report.written.count == 1,
                                supported: preset.supported, unsupported: preset.unsupported)
            } catch {
                result = Result(index: index, written: false)
            }
            try JSONEncoder().encode(result).write(to: root.appending(path: "\(index).json"))
            print("Pair \(index + 1)/\(pairs.count) · \(result.written ? "rendered" : "failed")")
        }
    }
}
