import AppKit
import Grain
import Silvergrain
import SwiftUI

// Render the real SwiftUI workspace in an isolated window. Never capture the
// desktop or read the user's catalogue, memory cards or installed presets.
@main @MainActor
enum Screenshots {
    static func main() async {
        do { try await capture() }
        catch {
            FileHandle.standardError.write(Data("Capture failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func capture() async throws {
        guard CommandLine.arguments.count > 2 else { throw Failure("Expected output directory and sample photos.") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let scratch = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        let catalogue = try Catalogue.project(scratch.appending(path: "Glacier.silvergrain"), cache: scratch, create: true)
        let engine = Imaging(previews: catalogue.previews)
        for (index, path) in CommandLine.arguments.dropFirst(2).enumerated() {
            let url = URL(fileURLWithPath: path)
            let original = try await engine.ingest(url)
            // Refer to the cached preview under a fictional path. Keep body serials out of the inspector.
            let record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original))
            guard var fields = record as? [String: Any] else { throw Failure("Invalid photo record.") }
            fields["url"] = URL(filePath: "/Pictures/Glacier/Day \(index / 4 + 1)", directoryHint: .isDirectory)
                .appending(path: url.lastPathComponent, directoryHint: .notDirectory).absoluteString
            fields["exif"] = nil
            fields["photographer"] = "National Park Service"
            var photo = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fields))
            photo.rating = [5, 3, 4, 0, 5, 4][index % 6]
            photo.flag = photo.rating >= 4 ? .pick : .none
            photo.albums = photo.flag == .pick ? ["Glacier", "Selects"] : ["Glacier"]
            if index == 0 {
                photo.edits.exposure = 0.20
                photo.edits.contrast = 1.05
                var basic = BasicEdits()
                basic.highlights = -32
                basic.shadows = 24
                photo.edits.basic = basic
            }
            try catalogue.save([photo])
        }
        _ = NSApplication.shared
        for name in ["develop", "library"] {
            let view = try previewWorkspace(catalogue: catalogue, develop: name == "develop")
            let size = CGSize(width: 1320, height: 830)
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.layoutIfNeeded()
            try await Task.sleep(for: .seconds(2))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("No bitmap.") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let bytes = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.94]) else { throw Failure("Cannot encode screenshot.") }
            try bytes.write(to: directory.appending(path: name + ".jpg"), options: .atomic)
            print("Captured \(name) \(bitmap.pixelsWide) × \(bitmap.pixelsHigh)")
        }
    }
}
