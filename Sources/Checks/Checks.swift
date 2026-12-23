import CoreGraphics
import Foundation
import Grain
import ImageIO
import UniformTypeIdentifiers

@main struct Checks {
    static func expect(_ ok: Bool, _ label: String) throws {
        guard ok else { throw Failure("FAIL \(label)") }
        print("PASS", label)
    }

    static func expectError(_ label: String, _ operation: () async throws -> Void) async throws {
        do { try await operation() }
        catch { print("PASS", label); return }
        throw Failure("FAIL \(label)")
    }

    static func fixture(at url: URL, stripes: Bool) throws {
        let context = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.3, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        if stripes {
            context.setFillColor(gray: 0.1, alpha: 1)
            for x in stride(from: 0, to: 900, by: 20) {
                context.fill(CGRect(x: x, y: 0, width: 10, height: 600))
            }
        }
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let metadata: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.01]
        ]
        CGImageDestinationAddImage(destination, context.makeImage()!, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("Fixture creation failed") }
    }

    static func run() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let card = root.appending(path: "DCIM")
        let out = root.appending(path: "Output")
        for dir in [card, out] { try manager.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: root) }
        let library = try Catalogue(at: root.appending(path: ".library"))
        let engine = Imaging(previews: library.previews)
        let input = card.appending(path: "sample.JPG")
        let flat = card.appending(path: "plain.jpg")
        try fixture(at: input, stripes: true)
        try fixture(at: flat, stripes: false)
        let original = try Data(contentsOf: input)
        for path in CommandLine.arguments.dropFirst() {
            let sample = try await engine.ingest(URL(fileURLWithPath: path))
            print("Sample", sample.format, sample.width, sample.height, sample.tags)
        }
        try Data([0, 1]).write(to: card.appending(path: "file.txt"))
        let files = try await engine.files(in: [root, input])
        try expect(files.count == 2, "recursive scan ignores unrelated files and overlapping paths")
        var photo = try await engine.ingest(input)
        let plain = try await engine.ingest(flat)
        let person = out.appending(path: "Photographer")
        try manager.createDirectory(at: person, withIntermediateDirectories: true)
        let batch = try await ImportBatch(engine: engine, destination: person, photographer: "Alex", library: [])
        let credited = try await batch.add(input)
        try expect(credited?.photographer == "Alex" && credited?.matches("Alex") == true, "assign and search photographer")
        try expect(try await batch.add(input) == nil, "repeated source in same batch")
        let renamed = card.appending(path: "renamed.jpg")
        try manager.copyItem(at: input, to: renamed)
        let next = try await ImportBatch(engine: engine, destination: person, photographer: "", library: [])
        try expect(try await next.add(renamed) == nil, "renamed duplicate in uncatalogued destination")
        let other = root.appending(path: "Other")
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        let conflict = other.appending(path: input.lastPathComponent)
        try manager.copyItem(at: flat, to: conflict)
        try await expectError("different image with same name") { _ = try await next.add(conflict) }
        try expect(try Data(contentsOf: person.appending(path: input.lastPathComponent)) == original, "destination unchanged on conflict")
        let reference = try await ImportBatch(engine: engine, destination: nil, photographer: "", library: [photo])
        try expect(try await reference.add(input) == nil, "repeated in-place import")
        try expect(try await reference.add(renamed)?.digest == photo.digest, "different in-place paths remain reviewable")
        let copy = try await engine.ingest(input, copyTo: root)
        try expect(try Data(contentsOf: copy.url) == original && copy.digest == photo.digest && plain.digest != photo.digest,
                   "copy from card and exact duplicate detection")
        try await expectError("copy collision") { _ = try await engine.ingest(input, copyTo: root) }
        try expect(photo.focus > plain.focus, "edge detail ranks above a flat frame")
        try expect(photo.camera == "Test Camera" && photo.matches("camera sample") && photo.settings.contains("1/100"), "EXIF and search")
        print("Vision labels for synthetic stripes", photo.tags)
        try library.save([photo, plain, copy])
        photo.edits.exposure = 0.7
        photo.edits.warmth = 300
        photo.edits.saturation = 0.8
        photo.edits.contrast = 1.1
        photo.edits.crop = .square
        photo.rating = 4
        photo.flag = .pick
        photo.albums.insert("Trip")
        try library.save([photo])
        let reopened = try Catalogue(at: root.appending(path: ".library")).load()
        try expect(reopened.count == 3 && reopened.first?.edits == photo.edits && reopened.first?.rating == 4
                   && reopened.first?.flag == .pick && reopened.first?.matches("trip") == true, "catalogue round trip and upsert")
        let preview = try await engine.preview(photo, edge: 500)
        try expect(preview.width == preview.height, "edited preview crop")
        let before = try await engine.preview(photo, edge: 500, original: true)
        try expect(before.width == 500 && before.height == 333, "original preview bypasses edits")
        var options = ExportOptions()
        options.prefix = "trip"
        options.longEdge = 300
        let result = try await engine.export(photo, folder: out, options: options, index: 0)
        let rendered = try await engine.ingest(result)
        try expect(result.lastPathComponent == "trip-0001.jpg" && rendered.width == 300 && rendered.height == 300,
                   "JPEG resize and numbered filename")
        try expect(rendered.camera.isEmpty, "export drops source metadata")
        try await expectError("no overwrite") { _ = try await engine.export(photo, folder: out, options: options, index: 0) }
        options.prefix = "../escape"
        try await expectError("no path traversal") { _ = try await engine.export(photo, folder: out, options: options, index: 1) }
        try expect(try Data(contentsOf: input) == original, "original bytes preserved")
        options = ExportOptions()
        photo.edits = Edits()
        photo.edits.turns = 1
        let rotated = try await engine.export(photo, folder: out, options: options, index: 0)
        let rotatedPhoto = try await engine.ingest(rotated)
        try expect(rotatedPhoto.width == 600 && rotatedPhoto.height == 900, "full-size rotation")
        try Data([1, 2]).write(to: flat)
        try await expectError("changed source") { _ = try await engine.export(plain, folder: out, options: options, index: 0) }
        try await expectError("invalid source") { _ = try await engine.ingest(flat) }
        try manager.removeItem(at: input)
        let cached = try await engine.preview(photo, edge: 300)
        try expect(cached.height == 300, "cached preview survives disconnected source")
        options.prefix = "offline"
        try await expectError("missing original") { _ = try await engine.export(photo, folder: root, options: options, index: 0) }
    }

    static func main() async {
        do { try await run() }
        catch { print(error.localizedDescription); exit(1) }
    }
}
