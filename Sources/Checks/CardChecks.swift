import Foundation
import Grain

extension Checks {
    static func cardChecks() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let shoot = root.appending(path: "Shoot")
        let cardA = root.appending(path: "Card A")
        let cardB = root.appending(path: "Card B")
        for folder in [shoot, cardA.appending(path: "DCIM"), cardB.appending(path: "DCIM")] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        guard let first = CardImport.cameraFolder(on: cardA), let second = CardImport.cameraFolder(on: cardB) else {
            throw Failure("Missing synthetic camera folders.")
        }
        try expect(CardImport.cameraFolder(on: shoot) == nil, "ignore volumes without a DCIM folder")
        let a = first.appending(path: "IMG_1001.jpg")
        let b = second.appending(path: "IMG_1001.jpg")
        try fixture(at: a, stripes: true)
        try fixture(at: b, stripes: false)
        let bytesA = try Data(contentsOf: a)
        let bytesB = try Data(contentsOf: b)
        let preview = try CardImport.destination(in: shoot, photographer: " Alex ")
        try expect(preview.lastPathComponent == "Alex" && !manager.fileExists(atPath: preview.path),
                   "photographer destination preview creates nothing")
        let invalid = ["", "  ", "..", "one/two", "one:two", ".hidden", "one\ntwo"]
        try expect(invalid.allSatisfy { (try? CardImport.destination(in: shoot, photographer: $0)) == nil },
                   "invalid photographer paths rejected")
        try await expectError("destination cannot be on the source card") {
            _ = try CardImport.prepare(in: first, photographer: "Alex", cards: [cardA])
        }
        try await expectError("photographer name cannot target a mounted card") {
            _ = try CardImport.prepare(in: root, photographer: "Card A", cards: [cardA])
        }
        let link = shoot.appending(path: "Shortcut")
        try manager.createSymbolicLink(at: link, withDestinationURL: first)
        try await expectError("photographer folder cannot redirect writes to card") {
            _ = try CardImport.prepare(in: shoot, photographer: "Shortcut", cards: [cardA])
        }

        let alex = try CardImport.prepare(in: shoot, photographer: "Alex", cards: [cardA])
        let sam = try CardImport.prepare(in: shoot, photographer: "Sam", cards: [cardB])
        let engine = Imaging(previews: try Catalogue(at: root.appending(path: "Library")).previews)
        let one = try await ImportBatch(engine: engine, destination: alex, photographer: "Alex", library: [])
        guard let photo = try await one.add(a) else { throw Failure("First card skipped.") }
        let two = try await ImportBatch(engine: engine, destination: sam, photographer: "Sam", library: [photo])
        guard let other = try await two.add(b) else { throw Failure("Second card skipped.") }
        try expect(try photo.photographer == "Alex" && other.photographer == "Sam" &&
                   Data(contentsOf: alex.appending(path: a.lastPathComponent)) == bytesA &&
                   Data(contentsOf: sam.appending(path: b.lastPathComponent)) == bytesB,
                   "two photographers keep distinct files with the same name")

        let offline = root.appending(path: "Offline")
        try manager.moveItem(at: cardA, to: offline)
        try await expectError("disconnected card cannot start import") {
            _ = try CardImport.prepare(in: shoot, photographer: "Alex", cards: [cardA])
        }
        try manager.moveItem(at: offline, to: cardA)
        let again = try CardImport.prepare(in: shoot, photographer: "Alex", cards: [cardA])
        let retry = try await ImportBatch(engine: engine, destination: again, photographer: "Alex", library: [photo, other])
        try expect(try await retry.add(a) == nil, "reconnected card skips completed transfer")

        // The verified copy can survive a cancellation or a failed catalogue save.
        let recovered = try Catalogue(at: root.appending(path: "Retry"))
        let renamed = first.appending(path: "renamed.jpg")
        try manager.copyItem(at: a, to: renamed)
        try manager.copyItem(at: a, to: again.appending(path: renamed.lastPathComponent))
        let resume = try await ImportBatch(engine: engine, destination: again, photographer: "Alex", library: recovered.load())
        guard let missing = try await resume.add(a) else { throw Failure("Retry skipped an uncatalogued card copy.") }
        try expect(try missing.url == photo.url && missing.digest == photo.digest && missing.photographer == "Alex" &&
                   Data(contentsOf: a) == bytesA && Data(contentsOf: missing.url) == bytesA,
                   "retry recovers the matching copy in place with photographer credit")
        try expect(try await resume.add(renamed) == nil, "recover only one record for identical copies in a batch")
        try recovered.save([missing])
        let saved = try Catalogue(at: root.appending(path: "Retry")).load()
        let repeatBatch = try await ImportBatch(engine: engine, destination: again, photographer: "Alex", library: saved)
        let duplicate = try await repeatBatch.add(a)
        try expect(saved.count == 1 && saved.first?.id == photo.id && duplicate == nil,
                   "a recovered transfer stays unique after reopening")

        // The first lookup also indexes every other destination of this size.
        let changed = first.appending(path: "changed.jpg")
        var altered = bytesA
        guard let tag = altered.range(of: Data("Test Camera".utf8)) else { throw Failure("Missing camera tag.") }
        altered[tag.lowerBound] ^= 1
        try altered.write(to: changed)
        let removed = again.appending(path: changed.lastPathComponent)
        try manager.copyItem(at: changed, to: removed)
        let stale = try await ImportBatch(engine: engine, destination: again, photographer: "Alex", library: [])
        _ = try await stale.add(a)
        try manager.removeItem(at: removed)
        let recopied = try await stale.add(changed)
        try expect(try recopied?.url == removed && Data(contentsOf: removed) == altered,
                   "a removed same-size destination cannot suppress the next transfer")

        let linked = shoot.appending(path: "Linked")
        try manager.createDirectory(at: linked, withIntermediateDirectories: false)
        try manager.linkItem(at: a, to: linked.appending(path: a.lastPathComponent))
        let alias = try await ImportBatch(engine: engine, destination: linked, photographer: "Alex", library: [])
        try expect(try await alias.add(a) == nil, "a hard link to the card is not a recovered copy")

        let failed = shoot.appending(path: "Failed.jpg")
        let previous = Set(try manager.contentsOfDirectory(atPath: shoot.path))
        do {
            try Imaging.copyVerified(a, to: failed, expected: photo.digest) { _, temp in
                try bytesA.prefix(100).write(to: temp)
                throw CocoaError(.fileWriteOutOfSpace)
            }
            throw Failure("Disk-full simulation should fail.")
        } catch CocoaError.fileWriteOutOfSpace {}
        try expect(try Set(manager.contentsOfDirectory(atPath: shoot.path)) == previous,
                   "out-of-space failure leaves no partial files")
        let cancelled = Task {
            try Imaging.copyVerified(a, to: failed, expected: photo.digest) { source, temp in
                try FileManager.default.copyItem(at: source, to: temp)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled copy should not complete.")
        } catch is CancellationError {}
        try expect(try Set(manager.contentsOfDirectory(atPath: shoot.path)) == previous &&
                   Data(contentsOf: a) == bytesA && Data(contentsOf: b) == bytesB,
                   "cancelled transfer cleans up staging and leaves cards intact")

        try await expectError("another writer can claim the destination while a copy is staged") {
            try Imaging.copyVerified(a, to: failed, expected: photo.digest) { source, temporary in
                try manager.copyItem(at: source, to: temporary)
                try bytesB.write(to: failed, options: .withoutOverwriting)
            }
        }
        try expect(try Data(contentsOf: failed) == bytesB &&
                   Set(manager.contentsOfDirectory(atPath: shoot.path)) == previous.union([failed.lastPathComponent]),
                   "exclusive publication preserves the competing file and cleans up staging")
    }
}
