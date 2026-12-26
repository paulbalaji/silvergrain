import Foundation
import Grain

extension Checks {
    @MainActor static func discoveryChecks(root: URL) async throws {
        let files = FileManager.default
        let folder = root.appending(path: "Discovery")
        let watched = folder.appending(path: "Watched")
        let nested = watched.appending(path: "Session")
        let previews = watched.appending(path: "Previews")
        let outside = folder.appending(path: "Outside")
        let offline = folder.appending(path: "Unavailable")
        for dir in [nested, previews, outside] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? files.removeItem(at: folder) }

        let source = watched.appending(path: "original.jpg")
        let moved = nested.appending(path: "renamed.JPG")
        let duplicate = watched.appending(path: "duplicate.jpg")
        try fixture(at: source, stripes: false)
        let viewer = Imaging(previews: previews)
        let master = try await viewer.ingest(source)
        var proof = master
        proof.virtualCopy = "proof"
        let rows = [proof, master]
        try files.moveItem(at: source, to: moved)
        try files.copyItem(at: moved, to: duplicate)

        let external = outside.appending(path: "external.jpg")
        try fixture(at: external, stripes: true)
        try files.createSymbolicLink(at: watched.appending(path: "escape.jpg"), withDestinationURL: external)
        try files.createSymbolicLink(at: watched.appending(path: "escape"), withDestinationURL: outside)
        try Data([1]).write(to: watched.appending(path: ".hidden.dng"))
        try Data([1]).write(to: watched.appending(path: "notes.txt"))
        try Data().write(to: watched.appending(path: "empty.cr3"))
        let incoming = nested.appending(path: "incoming.jpg")
        let jpeg = try Data(contentsOf: external)
        try jpeg.prefix(100).write(to: incoming)
        let discovery = FolderDiscovery(excluding: previews)
        let roots = [watched, nested, watched, offline]
        let first = try await discovery.scan(roots: roots, photos: rows)
        try expect(first.settling && first.additions.isEmpty && first.possibleMoves.isEmpty &&
                   first.offline == [offline], "first discovery waits for stable files and reports offline roots")
        try jpeg.prefix(200).write(to: incoming)
        let writing = try await discovery.scan(roots: roots, photos: rows)
        let matches = try await FolderRecovery.reviewMoves(writing.possibleMoves, roots: [watched, nested, watched],
                                                          catalogue: rows, viewer: viewer)
        try expect(writing.settling && writing.additions.isEmpty && writing.possibleMoves.map(\.id) == [master.id] &&
                   matches.count == 1 && matches[0].status == .ambiguous && Set(matches[0].candidates) == [moved, duplicate],
                   "a writing file waits while both possible moves route to one missing master")
        let paused = try await discovery.scan(roots: roots, photos: rows)
        try expect(paused.additions == [incoming] && !paused.settling,
                   "overlapping roots exclude links, hidden files, empty files and the preview cache")
        try await expectError("a stalled partial JPEG cannot be imported") { try await discovery.validateAddition(incoming) }
        try await expectError("a move candidate cannot be approved as an addition") { try await discovery.validateAddition(moved) }

        // Reusing the catalogue path does not create an import. The missing
        // content still belongs to recovery until the original returns.
        try jpeg.write(to: source)
        try jpeg.write(to: incoming)
        let growing = try await discovery.scan(roots: roots, photos: rows)
        try expect(growing.settling && growing.additions.isEmpty && growing.possibleMoves.map(\.id) == [master.id],
                   "replaced original stays out of additions and retains its move candidates")
        let ready = try await discovery.scan(roots: roots, photos: rows)
        try expect(!ready.settling && ready.additions == [incoming], "completed file is ready after two matching stamps")
        try await discovery.validateAddition(incoming)
        try Data([1]).write(to: incoming)
        try await expectError("stale review rejects a replacement at the same path") { try await discovery.validateAddition(incoming) }
        try files.removeItem(at: source)
        try files.moveItem(at: moved, to: source)
        let returned = try await discovery.scan(roots: roots, photos: rows)
        try expect(returned.additions == [duplicate] && returned.possibleMoves.isEmpty,
                   "an independent duplicate can be reviewed when the original returns")

        let raw = nested.appending(path: "new.NEF")
        try Data([1, 2]).write(to: raw)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await discovery.scan(roots: roots, photos: rows)
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled discovery published candidates")
        } catch is CancellationError {}
        let fresh = try await discovery.scan(roots: roots, photos: rows)
        try expect(fresh.settling && !fresh.additions.contains(raw), "cancelled scans do not count towards file stability")
        let stable = try await discovery.scan(roots: roots, photos: rows)
        try expect(stable.additions.contains(raw), "new nested RAW is discovered without a decoder")
        try await discovery.validateAddition(raw)
        let shifted = outside.appending(path: "Shifted")
        try files.moveItem(at: nested, to: shifted)
        try files.createSymbolicLink(at: nested, withDestinationURL: shifted)
        try await expectError("replacing a reviewed directory with a link cannot redirect import") {
            try await discovery.validateAddition(raw)
        }
    }
}
