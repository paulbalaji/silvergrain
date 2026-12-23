import Foundation
import Grain
import ImageIO

extension Checks {
    // Two projects share one card path and cache. Deliver from the reopened projects
    // before and after restoring the card, without reimporting or reapplying edits.
    static func identityReplayChecks(root: URL) async throws {
        let manager = FileManager.default
        let folder = root.appending(path: "IdentityReplay")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let source = folder.appending(path: "frame.jpg")
        try fixture(at: source, stripes: false)
        let original = try Data(contentsOf: source)
        let cache = folder.appending(path: "Cache")
        let studio = folder.appending(path: "Studio.silvergrain")
        let proof = folder.appending(path: "Proof.silvergrain")
        let moved = folder.appending(path: "Moved.silvergrain")
        let first = try Catalogue.project(studio, cache: cache, create: true)
        let engine = Imaging(previews: first.previews)
        var pick = try await engine.ingest(source)
        var reject = pick
        pick.flag = .pick
        pick.rating = 5
        pick.edits.exposure = 1
        pick.albums = ["Hero", "Press"]
        reject.flag = .reject
        reject.rating = 1
        reject.edits.exposure = -1
        try first.save([pick])
        try Catalogue.project(proof, cache: cache, create: true).save([reject])
        try manager.moveItem(at: proof, to: moved)

        func reload(_ project: URL, expected: Photo) throws -> Photo {
            let photos = try Catalogue.project(project, cache: cache).load()
            guard photos.count == 1, let photo = photos.first, photo.digest == expected.digest,
                  photo.url == source, photo.edits == expected.edits, photo.flag == expected.flag,
                  photo.rating == expected.rating, photo.albums == expected.albums else {
                throw Failure("Reopened project lost its original or edits")
            }
            return photo
        }
        try fixture(at: source, stripes: true)
        let options = ExportOptions()
        var deliveries = [(Delivery, URL)]()
        for (project, expected) in [(studio, pick), (moved, reject)] {
            let photo = try reload(project, expected: expected)
            let output = folder.appending(path: project.deletingPathExtension().lastPathComponent)
            try manager.createDirectory(at: output, withIntermediateDirectories: true)
            let item = try options.plan([photo])[0]
            let stale = try await engine.deliver(item, folder: output, options: options)
            try expect(try stale.failed.count == 1 && manager.contentsOfDirectory(atPath: output.path).isEmpty,
                       "reopened \(project.lastPathComponent) refuses a swapped card")
            deliveries.append((item, output))
        }

        try original.write(to: source)
        var levels = [UInt8]()
        for (item, output) in deliveries {
            let report = try await engine.deliver(item, folder: output, options: options)
            guard report.written.count == 1, let file = report.written.first,
                  let result = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(result, 0, nil),
                  let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
                  let pixel = context.data else { throw Failure("Missing delivered image after card restoration") }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            levels.append(pixel.load(as: UInt8.self))
        }
        try expect(try levels[0] > levels[1] && Data(contentsOf: source) == original,
                   "restoring the original delivers each project's own exposure without changing the source")
    }
}
