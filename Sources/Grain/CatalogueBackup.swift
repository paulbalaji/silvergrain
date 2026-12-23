import Darwin
import Foundation
import GrainZig

extension Catalogue {
    @MainActor package func backup(to destination: URL) async throws {
        try await Self.snapshot(from: file, project: projectURL != nil, to: destination)
    }

    package static func restore(from source: URL, to destination: URL) async throws {
        try await snapshot(from: source, project: true, to: destination)
    }

    // Use a separate SQLite reader. The open catalogue stays on its own actor.
    private static func snapshot(from source: URL, project: Bool, to destination: URL) async throws {
        try Task.checkCancellation()
        guard source.isFileURL, destination.isFileURL, destination.pathExtension.lowercased() == "silvergrain" else {
            throw Failure("Choose a new .silvergrain project file.")
        }
        let manager = FileManager.default
        let stage = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: stage) }
        let copy = stage.appending(path: "Copy.silvergrain")
        try Data().write(to: copy, options: .withoutOverwriting)
        // Foundation can abbreviate /private/var to /var, which SQLite's
        // no-follow open rejects. Resolve the parent before opening the file.
        guard let directory = realpath(stage.path, nil) else { throw Failure("Cannot access the destination folder.") }
        defer { free(directory) }
        let path = String(cString: directory) + "/" + copy.lastPathComponent
        guard sg_catalogue_backup(source.path, project, path) == 0 else {
            throw Failure("Could not copy and verify the catalogue. Check the source and available space.")
        }
        try Task.checkCancellation()
        // SQLite integrity does not imply readable edits. Decode the staged
        // records without rewriting them, preserving unknown fields.
        try Catalogue.project(copy, cache: stage).verifyBackupRecords()
        try Task.checkCancellation()
        // A leftover journal can be replayed against a new project at this path.
        for suffix in ["-journal", "-wal", "-shm"] {
            var info = stat()
            guard lstat(destination.path + suffix, &info) != 0, errno == ENOENT else {
                throw Failure("A catalogue recovery file already exists here. Choose a new name.")
            }
        }
        guard renamex_np(copy.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw Failure("This file already exists. Choose a new name.") }
            throw Failure("Could not save the project. Choose a different location.")
        }
    }
}
