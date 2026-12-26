import Foundation
import Grain

extension Checks {
    @MainActor static func originalAuditChecks(root: URL) async throws {
        let files = FileManager.default
        let folder = root.appending(path: "OriginalAudit")
        let cache = folder.appending(path: "AuditCache")
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let project = folder.appending(path: "Studio.silvergrain")
        let catalogue = try Catalogue.project(project, cache: folder, create: true)
        let viewer = Imaging(previews: catalogue.previews)
        let source = folder.appending(path: "first-original.jpg")
        let twin = folder.appending(path: "second-original.jpg")
        try fixture(at: source, stripes: true)
        try files.copyItem(at: source, to: twin)
        let bytes = try Data(contentsOf: source)
        var changed = bytes
        changed[0] ^= 1
        let master = try await viewer.ingest(source)
        var proof = master
        proof.virtualCopy = "proof"
        proof.edits.exposure = -1
        let duplicate = try await viewer.ingest(twin)
        let rows = [master, proof, duplicate]
        try catalogue.save(rows)

        try expect(try await OriginalAudit(cache: cache).scan(rows).isEmpty,
                   "uncached audit accepts identical originals at independent paths")
        let entries = try files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
        guard entries.count == 1, let index = entries.first else { throw Failure("Missing audit cache") }
        let contents = try String(contentsOf: index, encoding: .utf8)
        try expect(!contents.contains(source.lastPathComponent) && !contents.contains(twin.lastPathComponent),
                   "persistent verification cache omits original filenames")
        try changed.write(to: source, options: .atomic)
        let expected: [URL: OriginalIssue] = [source: .changed]
        try expect(try await OriginalAudit(cache: cache).scan(rows) == expected,
                   "reopened audit detects a same-length replacement once for master and version")
        try expect(try await OriginalAudit(cache: cache).scan(rows) == expected,
                   "a changed original stays flagged when the next launch uses the saved index")
        try Data("invalid JSON".utf8).write(to: index)
        let audit = OriginalAudit(cache: cache)
        try expect(try await audit.scan(rows) == expected, "damaged audit cache falls back to verifying bytes")
        try bytes.write(to: source, options: .atomic)
        try expect(try await audit.scan(rows).isEmpty, "returning the correct bytes clears the changed status")

        // Keep the inode, size and modification time fixed. A full verification
        // must read the original even if the quick scan can reuse a file stamp.
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        _ = try await audit.scan(rows)
        let handle = try FileHandle(forWritingTo: source)
        try handle.write(contentsOf: changed.prefix(1))
        try handle.close()
        try files.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        try expect(try await audit.scan(rows, verifyAll: true) == expected,
                   "full verification catches an in-place edit with preserved size and modification date")
        try expect(try Data(contentsOf: source) == changed && Data(contentsOf: twin) == bytes,
                   "verification leaves both originals untouched")

        let moved = folder.appending(path: "renamed.jpg")
        try bytes.write(to: source, options: .atomic)
        try files.moveItem(at: source, to: moved)
        try files.removeItem(at: twin)
        try files.createDirectory(at: twin, withIntermediateDirectories: false)
        try expect(try await audit.scan(rows) == [source: .offline, twin: .unreadable],
                   "missing and non-file originals have distinct issues even with identical digests")
        try files.removeItem(at: twin)
        try bytes.write(to: twin)
        try expect(try await audit.scan(rows) == [source: .offline], "returning a file clears only its own issue")

        try catalogue.relink(proof, to: moved)
        try changed.write(to: source)
        let reopened = try Catalogue.project(project, cache: folder).load()
        let current = try await audit.scan(reopened)
        try expect(reopened.map(\.url) == [moved, moved, twin] && current.isEmpty,
                   "a reused path cannot keep a stale warning after the family reconnects")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await audit.scan(reopened)
        }
        do {
            try await cancelled.value
            throw Failure("Cancelled audit returned a result")
        } catch is CancellationError { print("PASS cancellation stops a warm original audit") }
    }
}
