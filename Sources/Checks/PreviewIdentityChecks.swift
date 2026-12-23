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
        let tile = try await engine.preview(photo, edge: 640)
        try expect(engine.cachedPreview(photo, edge: 640) === tile &&
                   engine.cachedPreview(photo, edge: 2048) == nil, "warm filmstrip is immediately available at its real size")
        var edited = photo
        edited.edits.exposure = 1
        try expect(engine.cachedPreview(edited, edge: 640) == nil &&
                   engine.cachedPreview(edited, edge: 640, original: true) === tile,
                   "edited and Before requests cannot reuse the wrong pixels")
        let full = try await engine.preview(edited, edge: 2048)
        let repeated = try await engine.preview(edited, edge: 2048)
        try expect(full === repeated && engine.cachedPreview(photo, edge: 2048) == nil,
                   "Develop and detail share a completed render only for matching edits")
        _ = try await engine.preview(edited, edge: 512, geometryOnly: true)
        try expect(engine.cachedPreview(edited, edge: 512) == nil, "metering cannot replace Navigator pixels")
        let cancelled = Task { [edited] in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await engine.preview(edited, edge: 2048)
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled preview returned a frame.")
        } catch is CancellationError { print("PASS cancellation wins over a display cache hit") }

        // A different card reuses the filename and EXIF. Changing lens mode needs a fresh decode.
        try fixture(at: source, stripes: false)
        let replacement = try await engine.ingest(source)
        try expect(replacement.id == photo.id && replacement.digest != photo.digest &&
                   engine.cachedPreview(replacement, edge: 640) == nil,
                   "a reused card path cannot show the previous photograph")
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
