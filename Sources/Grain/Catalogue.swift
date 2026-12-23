import Foundation
import SQLite3

package struct Failure: LocalizedError {
    package let errorDescription: String?
    package init(_ message: String) { errorDescription = message }
}

package enum Crop: String, CaseIterable, Codable, Sendable {
    case original = "Original", square = "1:1", classic = "3:2", portrait = "4:5", wide = "16:9"

    var ratio: Double? {
        switch self {
        case .original: nil
        case .square: 1
        case .classic: 3.0 / 2
        case .portrait: 4.0 / 5
        case .wide: 16.0 / 9
        }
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
    package var id: String { url.path }
    package let url: URL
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
    package var edits = Edits()
    package var flag = Flag.none
    package var rating = 0
    package var photographer = ""
    package var albums = Set<String>()
    package var name: String { url.lastPathComponent }
    package var format: String { url.pathExtension.uppercased() }

    package func matches(_ query: String) -> Bool {
        let fields = [name, camera, lens, displayCapture, settings, photographer, exif?.serial ?? ""] + tags + albums
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedCaseInsensitiveContains(String(word)) }
        }
    }
}

// One portable JSON record per original. SQLite only needs to index the absolute path.
package final class Catalogue {
    private let db: OpaquePointer
    package let previews: URL

    package let projectURL: URL?
    private var openedVersion: Int32 = 0
    private static let applicationID = 0x5347524E // SGRN

    package convenience init(at root: URL) throws {
        try self.init(file: root.appending(path: "Catalogue.sqlite"), cache: root, project: false, create: true)
    }

    package static func project(_ file: URL, cache: URL, create: Bool = false) throws -> Catalogue {
        guard file.isFileURL, file.pathExtension.lowercased() == "silvergrain" else {
            throw Failure("Choose a .silvergrain project file.")
        }
        if create {
            // Publish a complete, closed database. Never open an existing destination as a new project.
            let temporary = file.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            _ = try Catalogue(file: temporary, cache: cache, project: true, create: true)
            try FileManager.default.moveItem(at: temporary, to: file)
        }
        return try Catalogue(file: file, cache: cache, project: true, create: false)
    }

    private init(file: URL, cache: URL, project: Bool, create: Bool) throws {
        projectURL = project ? file : nil
        // Shared disposable previews are keyed by original digest and lens mode, never by edits.
        previews = cache.appending(path: "Previews")
        try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(file.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure("Cannot open the Silvergrain catalogue.")
        }
        db = handle
        if create {
            let schema = "CREATE TABLE IF NOT EXISTS photos(path TEXT PRIMARY KEY, record TEXT NOT NULL)"
            let sql = project ? "PRAGMA application_id = \(Self.applicationID); \(schema)" : schema
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw Failure(String(cString: sqlite3_errmsg(db)))
            }
        } else {
            let query = try prepare("PRAGMA application_id")
            defer { sqlite3_finalize(query) }
            guard sqlite3_step(query) == SQLITE_ROW, sqlite3_column_int(query, 0) == Self.applicationID,
                  sqlite3_db_readonly(db, "main") == 0 else {
                throw Failure("Choose a writable Silvergrain project.")
            }
            sqlite3_finalize(try prepare("SELECT path, record FROM photos LIMIT 0"))
        }
        let schema = "CREATE TABLE IF NOT EXISTS saved_filters(id INTEGER PRIMARY KEY, record TEXT NOT NULL)"
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw Failure(String(cString: sqlite3_errmsg(db)))
        }
        openedVersion = try dataVersion()
    }

    deinit { sqlite3_close(db) }

    private func dataVersion() throws -> Int32 {
        let query = try prepare("PRAGMA data_version")
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW else { throw Failure("Cannot read catalogue version.") }
        return sqlite3_column_int(query, 0)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure(String(cString: sqlite3_errmsg(db)))
        }
        return statement
    }

    package func load() throws -> [Photo] {
        let statement = try prepare("SELECT record FROM photos ORDER BY rowid")
        defer { sqlite3_finalize(statement) }
        var photos = [Photo]()
        let decoder = JSONDecoder()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return photos
            case SQLITE_ROW:
                let data = Data(bytes: sqlite3_column_text(statement, 0), count: Int(sqlite3_column_bytes(statement, 0)))
                photos.append(try decoder.decode(Photo.self, from: data))
            default: throw Failure(String(cString: sqlite3_errmsg(db)))
            }
        }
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
        let statement = try prepare("""
            INSERT INTO photos(path,record) VALUES(?,?)
            ON CONFLICT(path) DO UPDATE SET record=excluded.record
            """)
        defer { sqlite3_finalize(statement) }
        try write {
            let encoder = JSONEncoder()
            for photo in photos {
                let json = String(decoding: try encoder.encode(photo), as: UTF8.self)
                let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                guard sqlite3_bind_text(statement, 1, photo.id, -1, copy) == SQLITE_OK,
                      sqlite3_bind_text(statement, 2, json, -1, copy) == SQLITE_OK,
                      sqlite3_step(statement) == SQLITE_DONE else {
                    throw Failure(String(cString: sqlite3_errmsg(db)))
                }
                sqlite3_reset(statement)
            }
        }
    }

    package func savedFilters() throws -> [SavedFilter] {
        let statement = try prepare("SELECT record FROM saved_filters WHERE id = 1")
        defer { sqlite3_finalize(statement) }
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return []
        case SQLITE_ROW:
            let data = Data(bytes: sqlite3_column_text(statement, 0), count: Int(sqlite3_column_bytes(statement, 0)))
            return try JSONDecoder().decode([SavedFilter].self, from: data)
        default: throw Failure(String(cString: sqlite3_errmsg(db)))
        }
    }

    package func saveFilters(_ filters: [SavedFilter]) throws {
        let json = String(decoding: try JSONEncoder().encode(filters), as: UTF8.self)
        try write {
            let statement = try prepare("INSERT OR REPLACE INTO saved_filters(id,record) VALUES(1,?)")
            defer { sqlite3_finalize(statement) }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, 1, json, -1, copy) == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
                throw Failure(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    private func write(_ update: () throws -> Void) throws {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw Failure(String(cString: sqlite3_errmsg(db)))
        }
        do {
            // Only commits from *other* connections advance this connection's data_version.
            guard try dataVersion() == openedVersion else {
                throw Failure("The catalogue changed elsewhere. Reopen it before saving.")
            }
            try update()
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                throw Failure(String(cString: sqlite3_errmsg(db)))
            }
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }
}
