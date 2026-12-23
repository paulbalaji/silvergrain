import Foundation
import Grain

extension Checks {
    static func previewIdentityChecks(root: URL) async throws {
        let manager = FileManager.default
        let folder = root.appending(path: "PreviewIdentity")
        let cache = folder.appending(path: "Cache")
        try manager.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }

        let engine = Imaging(previews: cache)
        let source = folder.appending(path: "frame.jpg")
        try fixture(at: source, stripes: true)
        let bytes = try Data(contentsOf: source)
        var photo = try await engine.ingest(source)

        // A different card reuses the filename and EXIF. Changing lens mode needs a fresh decode.
        try fixture(at: source, stripes: false)
        photo.edits.lens = false
        try await expectError("preview cache miss rejects a replacement with matching EXIF") {
            _ = try await engine.preview(photo, edge: 300)
        }
        try manager.removeItem(at: source)
        try await expectError("replacement did not populate the original's preview cache") {
            _ = try await engine.preview(photo, edge: 300)
        }
        let cached = try await engine.preview(photo, edge: 300, original: true)
        try expect(cached.width == 300, "previously cached lens mode stays available offline")

        try bytes.write(to: source)
        let regenerated = try await engine.preview(photo, edge: 300)
        try expect(regenerated.width == 300, "matching original can regenerate a missing preview")
    }
}
