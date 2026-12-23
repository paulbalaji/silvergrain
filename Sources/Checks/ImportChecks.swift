import Foundation
import Grain
import ImageIO
import UniformTypeIdentifiers

extension Checks {
    static func importChecks(root: URL, engine: Imaging) async throws {
        let manager = FileManager.default
        let shoot = root.appending(path: ".shoot")
        let cardA = shoot.appending(path: "Card A")
        let cardB = shoot.appending(path: "Card B")
        let folderA = shoot.appending(path: "Alex")
        let folderB = shoot.appending(path: "Sam")
        let folderC = shoot.appending(path: "Third")
        for dir in [cardA, cardB, folderA, folderB, folderC] {
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let seed = shoot.appending(path: "seed.jpg")
        func frame(_ card: URL, stripes: Bool) throws -> URL {
            let file = card.appending(path: "IMG_1001.jpg")
            try fixture(at: seed, stripes: stripes)
            guard let source = CGImageSourceCreateWithURL(seed as CFURL, nil),
                  let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw Failure("Cannot prepare artist metadata.") }
            let metadata: [CFString: Any] = [
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Alex"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:12 09:42:18"]
            ]
            CGImageDestinationAddImageFromSource(target, source, 0, metadata as CFDictionary)
            guard CGImageDestinationFinalize(target) else { throw Failure("Cannot write artist metadata.") }
            return file
        }

        let a = try frame(cardA, stripes: true)
        let b = try frame(cardB, stripes: false)
        let originalA = try Data(contentsOf: a)
        let originalB = try Data(contentsOf: b)
        let library = try Catalogue(at: shoot)
        let batchA = try await ImportBatch(engine: engine, destination: folderA, photographer: "  ", library: [])
        guard let alex = try await batchA.add(a) else { throw Failure("Missing first frame") }
        try expect(alex.photographer == "Alex" && !alex.tags.contains("Alex"), "embedded artist fallback independent of tags")

        let batchB = try await ImportBatch(engine: engine, destination: folderB, photographer: "  Taylor  ", library: [alex])
        guard var sam = try await batchB.add(b) else { throw Failure("Missing second frame") }
        try expect(sam.name == alex.name && !sam.capture.isEmpty && sam.capture == alex.capture &&
                   sam.digest != alex.digest && sam.photographer == "Taylor", "matching filename and time preserve distinct frames and credit override")
        try library.save([alex, sam])
        sam.photographer = "Sam"
        sam.rating = 5
        sam.edits.exposure = 1.5
        try library.save([sam])
        let reopened = try Catalogue(at: shoot).load()
        try expect(reopened.filter { $0.matches("sam") }.map(\.id) == [sam.id] &&
                   reopened.filter { $0.matches("alex") }.map(\.id) == [alex.id] &&
                   !reopened.contains { $0.matches("Taylor") }, "corrected photographer persists and filters independently")
        try expect(try Data(contentsOf: a) == originalA && Data(contentsOf: b) == originalB &&
                   Data(contentsOf: alex.url) == originalA && Data(contentsOf: sam.url) == originalB,
                   "credit correction preserves both sources and copies")

        let renamed = cardA.appending(path: "renamed.jpg")
        try manager.copyItem(at: a, to: renamed)
        let next = try await ImportBatch(engine: engine, destination: folderC, photographer: "", library: reopened)
        try expect(try await next.add(renamed) == nil, "existing catalogue copy elsewhere skips renamed card photo")
        try expect(try manager.contentsOfDirectory(atPath: folderC.path).isEmpty, "skipped transfer writes no files")

        try originalA.write(to: sam.url)
        let references = try await ImportBatch(engine: engine, destination: nil, photographer: "", library: reopened)
        try await expectError("changed catalogue path refused") { _ = try await references.add(sam.url) }
        let retained = try library.load().first { $0.id == sam.id }
        try expect(retained?.edits == sam.edits && retained?.rating == 5 && retained?.digest == sam.digest,
                   "replacement preserves original edits and fingerprint")
        try expect(try await next.add(b)?.digest == sam.digest, "stale catalogue fingerprint cannot suppress transfer")
        try manager.removeItem(at: alex.url)
        let offline = try await ImportBatch(engine: engine, destination: folderC, photographer: "", library: reopened)
        try expect(try await offline.add(renamed)?.digest == alex.digest, "offline catalogue copy cannot suppress transfer")
        let referenced = try await engine.ingest(a)
        let copy = try await ImportBatch(engine: engine, destination: folderA, photographer: "", library: [referenced])
        try expect(try await copy.add(a)?.url == alex.url, "referenced card photo can still be copied")
    }
}
