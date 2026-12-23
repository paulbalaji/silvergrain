import Grain
import Foundation

extension Checks {
    static func projectChecks(_ sample: Photo, root: URL) async throws {
        let manager = FileManager.default
        let cache = root.appending(path: "Local Cache")
        let a = root.appending(path: "A.silvergrain")
        let b = root.appending(path: "B.silvergrain")
        let moved = root.appending(path: "Moved.silvergrain")
        let bytes = try Data(contentsOf: sample.url)
        let bad = root.appending(path: "Other.silvergrain")
        try bytes.write(to: bad)
        try await expectError("reject unrelated file") { _ = try Catalogue.project(bad, cache: cache) }
        try await expectError("new project cannot overwrite") { _ = try Catalogue.project(bad, cache: cache, create: true) }
        try expect(try Data(contentsOf: bad) == bytes, "failed project open and creation preserve unrelated file")
        try await expectError("missing project fails") { _ = try Catalogue.project(a, cache: cache) }
        try expect(!manager.fileExists(atPath: a.path), "opening a missing project does not create one")

        var one = sample, two = sample
        one.albums = ["Sunday", "Favourites"]
        TimeCorrection.shift(seconds: 3600).apply(to: &one)
        one.rating = 5
        one.flag = .pick
        one.edits.exposure = 1.2
        one.edits.basic = BasicEdits()
        one.edits.curves = CurveEdits()
        one.edits.colour = ColourEdits()
        one.edits.finishing = FinishingEdits()
        one.photographer = "Test"
        two.rating = 2
        two.edits.exposure = -0.75
        try Catalogue.project(a, cache: cache, create: true).save([one])
        try Catalogue.project(b, cache: cache, create: true).save([two])
        try manager.moveItem(at: a, to: moved)
        try manager.removeItem(at: cache)
        let reopened = try Catalogue.project(moved, cache: cache)
        let other = try Catalogue.project(b, cache: cache)
        guard let left = try reopened.load().first, let right = try other.load().first else {
            throw Failure("Missing project records")
        }
        try expect(left.edits == one.edits && left.albums == one.albums && left.rating == 5 && left.flag == .pick
                   && right.edits == two.edits && right.albums.isEmpty && right.rating == 2 && right.flag == .none,
                   "moved project retains independent metadata and edits")
        try expect(left.displayCapture == "2026:04:20 06:12:09" && right.displayCapture == sample.capture,
                   "capture time adjustment is project specific")
        try expect(try left.url == sample.url && right.url == sample.url && Data(contentsOf: sample.url) == bytes,
                   "both projects reference the unchanged original")
        let engine = Imaging(previews: reopened.previews)
        let preview = try await engine.preview(left, edge: 200)
        try expect(preview.width == 200, "rebuild disposable previews after moving project")

        let stale = try Catalogue.project(moved, cache: cache)
        var stalePhoto = try stale.load()[0]
        stalePhoto.flag = .reject
        var newer = left
        newer.rating = 3
        try reopened.save([newer])
        try await expectError("prevent stale project write from reverting a newer rating") {
            try stale.save([stalePhoto])
        }
        try expect(try reopened.load().first?.rating == 3, "preserve edits after stale writer rejected")
        let filters = [SavedFilter(name: "Picks", stars: 3)]
        try reopened.saveFilters(filters)
        try expect(try Catalogue.project(moved, cache: cache).savedFilters().first?.stars == 3 &&
                   other.savedFilters().isEmpty, "saved filters stay in their own project")
        try await expectError("reject stale saved filters") { try stale.saveFilters([]) }
        let file = root.appending(path: "Metadata.json")
        try Catalogue.exportMetadata([left, right], filters: filters, to: file)
        let snapshot = try JSONDecoder().decode(Catalogue.Snapshot.self, from: Data(contentsOf: file))
        try expect(snapshot.version == 1 && snapshot.filters.first?.name == "Picks" && snapshot.photos.count == 2 && snapshot.photos[0].albums == one.albums
                   && snapshot.photos[0].photographer == one.photographer && snapshot.photos[0].edits == one.edits
                   && snapshot.photos[1].digest == sample.digest && snapshot.photos[1].edits == two.edits,
                   "portable JSON contains references, metadata and all edit groups")
        try await expectError("metadata export cannot overwrite") { try Catalogue.exportMetadata([], filters: [], to: file) }
    }
}
