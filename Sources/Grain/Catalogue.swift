import Foundation
import GrainZig

package struct Failure: LocalizedError {
    package let errorDescription: String?
    package init(_ message: String) { errorDescription = message }
}

package enum Crop: String, CaseIterable, Codable, Sendable {
    case original = "Original", square = "1:1"
    case classic = "3:2", classicPortrait = "2:3"
    case portrait = "4:5", landscape = "5:4"
    case wide = "16:9", tall = "9:16"

    package var swapped: Crop {
        switch self {
        case .original, .square: self
        case .classic: .classicPortrait
        case .classicPortrait: .classic
        case .portrait: .landscape
        case .landscape: .portrait
        case .wide: .tall
        case .tall: .wide
        }
    }

    package var ratio: Double? {
        switch self {
        case .original: nil
        case .square: 1
        case .classic: 3.0 / 2
        case .classicPortrait: 2.0 / 3
        case .portrait: 4.0 / 5
        case .landscape: 5.0 / 4
        case .wide: 16.0 / 9
        case .tall: 9.0 / 16
        }
    }
}

// Top-left normalised rectangle in the orientation shown by ImageIO, after
// straightening about its centre. Keep the framing independent of preview size.
package struct CropFraming: Codable, Hashable, Sendable {
    package let rect: [Double]
    package let angle: Double

    // Only axis-aligned imports need the original axes for pixel rounding.
    let sensorOrientation: Int?

    package init?(rect: [Double], angle: Double, sensorOrientation: Int? = nil) {
        if let sensorOrientation {
            guard angle == 0, [1, 3, 6, 8].contains(sensorOrientation) else { return nil }
        }
        self.sensorOrientation = sensorOrientation
        guard rect.count == 4, rect.allSatisfy({ (0...1).contains($0) }),
              rect[0] < rect[2], rect[1] < rect[3], (-45...45).contains(angle) else { return nil }
        self.rect = rect
        self.angle = angle
    }

    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let valid = try Self(rect: fields.decode([Double].self, forKey: .rect),
                                   angle: fields.decode(Double.self, forKey: .angle),
                                   sensorOrientation: fields.decodeIfPresent(Int.self, forKey: .sensorOrientation)) else {
            throw DecodingError.dataCorruptedError(forKey: .rect, in: fields, debugDescription: "Invalid crop framing.")
        }
        self = valid
    }

    package static func fromSensor(rect: [Double], angle: Double, width: Int, height: Int,
                                   orientation: Int) -> Self? {
        guard rect.count == 4 else { return nil }
        var input = sg_render_bounds(left: rect[0], top: rect[1], right: rect[2], bottom: rect[3])
        var output = sg_render_bounds()
        guard sg_render_framing(&input, angle, Int64(width), Int64(height), Int64(orientation), &output) == 0 else { return nil }
        return Self(rect: [output.left, output.top, output.right, output.bottom],
                    angle: angle, sensorOrientation: angle == 0 ? orientation : nil)
    }
}

package struct Edits: Codable, Hashable, Sendable {
    package var basic: BasicEdits?
    package var curves: CurveEdits?
    package var colour: ColourEdits?
    package var finishing: FinishingEdits?
    package var exposure = 0.0
    package var contrast = 1.0
    package var saturation = 1.0
    package var warmth = 0.0
    package var tint: Double?
    package var vibrance: Double?
    package var crop = Crop.original
    package var framing: CropFraming?
    package var centerX = 0.5
    package var centerY = 0.5
    package var turns = 0
    package var lens = true
    package init() {}
}

package enum Flag: String, Codable, Sendable {
    case none, pick, reject
}

package struct Photo: Identifiable, Codable, Sendable {
    // Versions share source bytes and preview storage, but edit independently.
    // An absolute path always starts with /, so a version cannot shadow a master.
    package var virtualCopy: String?
    package var id: String {
        guard let virtualCopy else { return url.path }
        return "version:\(virtualCopy.utf8.count):\(virtualCopy):\(url.path)"
    }
    package fileprivate(set) var url: URL
    package let digest: String
    package let width, height: Int
    package let camera, lens, capture, settings: String
    package var exif: CameraSettings?
    package var cameraSettings: CameraSettings { exif ?? CameraSettings(legacy: settings) }
    var correctedCapture: String?
    package var displayCapture: String { correctedCapture ?? capture }
    package let tags: [String]
    package let focus: Double
    package let correctable: Bool
    package var requiresLensWarp: Bool?
    var nefWarpChecked: Bool?
    package var edits = Edits() {
        didSet {
            // Sync, paste and Previous can carry decoder settings across formats.
            if let detail = edits.finishing, !isRaw,
               detail.disableRawSharpening == true || detail.disableRawLuminanceNoiseReduction == true ||
               detail.disableRawColorNoiseReduction == true {
                edits.finishing?.disableRawSharpening = nil
                edits.finishing?.disableRawLuminanceNoiseReduction = nil
                edits.finishing?.disableRawColorNoiseReduction = nil
                if edits.finishing == FinishingEdits() { edits.finishing = nil }
            }
        }
    }
    // Nil in catalogues from before versions existed. Read renderingVersion.
    package internal(set) var rendering: Rendering?
    package var flag = Flag.none
    package var rating = 0
    package var photographer = ""
    package var albums = Set<String>()
    package var name: String { url.lastPathComponent }
    package var format: String { url.pathExtension.uppercased() }

    // Relinking can change the source URL between an edit and its undo or redo.
    package func restoringChanges(from snapshot: Photo) -> Photo {
        precondition(digest == snapshot.digest && virtualCopy == snapshot.virtualCopy)
        var restored = snapshot
        restored.url = url
        return restored
    }

    package func matches(_ query: String) -> Bool {
        let fields = [name, camera, lens, displayCapture, settings, photographer, exif?.serial ?? ""] + tags + albums
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedCaseInsensitiveContains(String(word)) }
        }
    }
}

// A scan only proposes candidates. Identical copies remain distinct choices.
package struct RelinkIndex {
    private var byDigest: [String: [URL]] = [:]

    package init(files: [URL]) throws {
        var seen = Set<URL>()
        for file in files {
            try Task.checkCancellation()
            let url = file.standardizedFileURL.resolvingSymlinksInPath()
            guard url.isFileURL, seen.insert(url).inserted,
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            byDigest[try Imaging.digest(url), default: []].append(url)
        }
    }

    package func matches(for photo: Photo) -> [URL] {
        (byDigest[photo.digest] ?? []).filter { $0.pathExtension.uppercased() == photo.format }
    }
}

// One portable JSON record per original or virtual version.
// Zig/catalogue.zig owns the connection, schema and transactions.
package final class Catalogue {
    private let db: OpaquePointer
    package let previews: URL

    let file: URL
    package let projectURL: URL?
    private let rendering: Int

    package convenience init(at root: URL) throws {
        try self.init(file: root.appending(path: "Catalogue.sqlite"), cache: root, project: false, create: true, rendering: Rendering.current)
    }

    // Tests stand in for the build with the next renderer through rendering.
    package static func project(_ file: URL, cache: URL, create: Bool = false, rendering: Int = Rendering.current) throws -> Catalogue {
        guard file.isFileURL, file.pathExtension.lowercased() == "silvergrain" else {
            throw Failure("Choose a .silvergrain project file.")
        }
        if create {
            // Publish a complete, closed database. Never open an existing destination as a new project.
            let temporary = file.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            _ = try Catalogue(file: temporary, cache: cache, project: true, create: true, rendering: rendering)
            try FileManager.default.moveItem(at: temporary, to: file)
        }
        return try Catalogue(file: file, cache: cache, project: true, create: false, rendering: rendering)
    }

    private init(file: URL, cache: URL, project: Bool, create: Bool, rendering: Int) throws {
        self.file = file
        self.rendering = rendering
        projectURL = project ? file : nil
        // Projects share these previews. PreviewKey names each file.
        previews = cache.appending(path: "Previews")
        try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sg_catalogue_open(file.path, project, create, Int64(rendering), &handle) == 0, let handle else {
            // A failed open still hands over its message and must be closed. deinit does not run here.
            defer { sg_catalogue_close(handle) }
            throw Failure(String(cString: sg_catalogue_error(handle)))
        }
        db = handle
    }

    deinit { sg_catalogue_close(db) }

    private func failure() -> Failure { Failure(String(cString: sg_catalogue_error(db))) }

    private func check(_ status: Int32) throws {
        guard status == 0 else { throw failure() }
    }

    private func next(_ rows: OpaquePointer) throws -> Data? {
        var record: UnsafePointer<CChar>?
        var length = 0
        let status = sg_catalogue_next(db, rows, &record, &length)
        if status == 0 { return nil }
        guard status == 1, let record else { throw failure() }
        return Data(bytes: record, count: length)
    }

    package func load() throws -> [Photo] {
        var photos = [Photo]()
        try readPhotos { photo, _ in photos.append(photo) }
        return photos
    }

    // Moves every photo to this build's renderer in one save and keeps the earlier
    // edit values. Writes nothing until Rendering.current goes up. If the save
    // fails, this throws and the catalogue stays as it was.
    package func loadUpdated() throws -> [Photo] {
        var photos = try load()
        let behind = photos.indices.filter { photos[$0].renderingVersion < rendering }
        guard !behind.isEmpty else { return photos }
        for i in behind { photos[i].updateRendering(to: rendering) }
        try save(behind.map { photos[$0] })
        return photos
    }

    private func readPhotos(_ visit: (Photo, OpaquePointer) throws -> Void) throws {
        guard let rows = sg_catalogue_query_photos(db) else { throw failure() }
        defer { sg_catalogue_rows_close(rows) }
        let decoder = JSONDecoder()
        while let data = try next(rows) {
            try visit(decoder.decode(Photo.self, from: data), rows)
        }
    }

    // Validate one record at a time without loading another catalogue into memory.
    func verifyBackupRecords() throws {
        try readPhotos { photo, row in
            try Task.checkCancellation()
            guard photo.url.isFileURL, sg_catalogue_photo_matches(row, photo.id) else {
                throw Failure("A photo does not match its catalogue entry.")
            }
        }
        _ = try savedFilters()
        _ = try trackedFolders()
    }

    package struct Snapshot: Codable {
        package let version: Int
        package let photos: [Photo]
        package let filters: [SavedFilter]
    }

    // An explicit, private export including source paths and Develop settings.
    package static func exportMetadata(_ photos: [Photo], filters: [SavedFilter], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Snapshot(version: 1, photos: photos, filters: filters))
        let temporary = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
        try Task.checkCancellation()
        try data.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: url)
    }

    package func save(_ photos: [Photo]) throws {
        try check(sg_catalogue_begin_photos(db))
        // Does nothing once committed.
        defer { sg_catalogue_rollback(db) }
        let encoder = JSONEncoder()
        for photo in photos {
            let json = String(decoding: try encoder.encode(photo), as: UTF8.self)
            try check(sg_catalogue_put_photo(db, photo.id, json))
        }
        try check(sg_catalogue_commit(db))
    }

    @discardableResult
    package func relink(_ photo: Photo, to file: URL) throws -> [Photo] {
        try commitRelinks(VerifiedMove.verify([(photo, file)])).families[photo.url]!
    }

    @MainActor package func relinkInWorkspace(_ matches: [FolderMatch]) async throws -> [URL: [Photo]] {
        let requests = try matches.map { match -> (Photo, URL) in
            guard match.canReconnect, let destination = match.candidates.first else {
                throw Failure("Select only unique matches.")
            }
            return (match.photo, destination)
        }
        return try await reconnect(requests).families
    }

    @MainActor package func relinkInWorkspace(_ photo: Photo, to file: URL) async throws -> [Photo] {
        try await reconnect([(photo, file)], requireDirect: false).families[photo.url]!
    }

    package typealias RelinkResult = (families: [URL: [Photo]], folders: [URL])

    @MainActor package func relocateFolder(_ review: FolderRelocation, selected: [FolderMatch]) async throws -> RelinkResult {
        try await reconnect(review.requests(for: selected), relocation: review)
    }

    // Only the workspace actor uses the live connection. Edits saved while
    // the file reads are in progress are included in the transaction below.
    @MainActor private func reconnect(_ requests: [(Photo, URL)], relocation: FolderRelocation? = nil,
                                      requireDirect: Bool = true) async throws -> RelinkResult {
        let check = Task.detached(priority: .userInitiated) { @Sendable () throws -> [VerifiedMove] in
            try relocation?.checkDestination()
            if relocation?.matches.isEmpty == true { return [] }
            return try VerifiedMove.verify(requests, requireDirect: requireDirect)
        }
        let moves = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
        try Task.checkCancellation()
        return try commitRelinks(moves, relocation: relocation)
    }

    private func commitRelinks(_ moves: [VerifiedMove], relocation: FolderRelocation? = nil) throws -> RelinkResult {
        try check(sg_catalogue_begin_relink(db))
        defer { sg_catalogue_rollback(db) }
        let sources = Set(moves.map { $0.photo.url })
        let destinations = Set(moves.map(\.destination))
        var families = [URL: [Photo]]()
        var linked = Set<URL>()
        let root = relocation?.source.path
        // Check the whole batch against the original state. In particular a
        // destination cannot be a path that another move would vacate.
        try readPhotos { photo, row in
            try Task.checkCancellation()
            if let root, sg_folder_contains(root, photo.url.path) { linked.insert(photo.url) }
            guard !destinations.contains(photo.url) else {
                throw Failure("A destination is already in this project.")
            }
            if sources.contains(photo.url) {
                guard sg_catalogue_photo_matches(row, photo.id) else {
                    throw Failure("A photo does not match its catalogue entry.")
                }
                families[photo.url, default: []].append(photo)
            }
        }
        var folders = [URL]()
        if let relocation {
            guard linked == Set(relocation.matches.map({ $0.photo.url })) else {
                throw Failure("The photos in this folder changed. Search again.")
            }
            folders = try relocation.updatedFolders(trackedFolders())
            try validateFolders(folders)
        }
        for move in moves {
            let original = move.photo
            guard var family = families[original.url],
                  family.contains(where: { $0.id == original.id }),
                  family.allSatisfy({ $0.digest == original.digest }) else {
                throw Failure("An original changed. Search again.")
            }
            for i in family.indices {
                try Task.checkCancellation()
                let oldID = family[i].id
                family[i].url = move.destination
                try check(sg_catalogue_relink_photo(db, oldID, family[i].id, move.destination.absoluteString))
            }
            families[original.url] = family
        }
        if let relocation {
            let json = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
            try check(sg_catalogue_relink_folders(db, json))
        }
        for move in moves { try move.checkUnchanged() }
        try relocation?.checkDestination()
        try Task.checkCancellation()
        try check(sg_catalogue_commit(db))
        return (families, folders)
    }

    package func savedFilters() throws -> [SavedFilter] {
        guard let rows = sg_catalogue_query_filters(db) else { throw failure() }
        defer { sg_catalogue_rows_close(rows) }
        guard let data = try next(rows) else { return [] }
        return try JSONDecoder().decode([SavedFilter].self, from: data)
    }

    package func saveFilters(_ filters: [SavedFilter]) throws {
        let json = String(decoding: try JSONEncoder().encode(filters), as: UTF8.self)
        try check(sg_catalogue_begin_filters(db))
        defer { sg_catalogue_rollback(db) }
        try check(sg_catalogue_put_filters(db, json))
        try check(sg_catalogue_commit(db))
    }

    package func trackedFolders() throws -> [URL] {
        guard let rows = sg_catalogue_query_tracked_folders(db) else { throw failure() }
        defer { sg_catalogue_rows_close(rows) }
        guard let data = try next(rows) else { return [] }
        let folders = try JSONDecoder().decode([URL].self, from: data)
        try validateFolders(folders)
        return folders
    }

    package func saveTrackedFolders(_ folders: [URL]) throws {
        try validateFolders(folders)
        let json = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
        try check(sg_catalogue_save_tracked_folders(db, json))
    }

    // A volume can be offline while the project is opened or restored.
    private func validateFolders(_ folders: [URL]) throws {
        for folder in folders {
            guard folder.isFileURL, (folder.host ?? "").isEmpty,
                  folder.path.hasPrefix("/"), !folder.path.utf8.contains(0),
                  folder.query == nil, folder.fragment == nil else {
                throw Failure("Tracked folders must be local file URLs.")
            }
        }
    }
}
