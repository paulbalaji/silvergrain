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
        let fields = [name, camera, lens, displayCapture, settings, photographer] + tags + albums
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedCaseInsensitiveContains(String(word)) }
        }
    }
}

// One portable JSON record per original. SQLite only needs to index the absolute path.
package final class Catalogue {
    private let db: OpaquePointer
    package let previews: URL

    package init(at root: URL) throws {
        previews = root.appending(path: "Previews")
        try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open(root.appending(path: "Catalogue.sqlite").path, &handle) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw Failure("Cannot open the Silvergrain catalogue.")
        }
        db = handle
        guard sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS photos(path TEXT PRIMARY KEY, record TEXT NOT NULL)", nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw Failure(message)
        }
    }

    deinit { sqlite3_close(db) }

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

    package func save(_ photos: [Photo]) throws {
        let statement = try prepare("""
            INSERT INTO photos(path,record) VALUES(?,?)
            ON CONFLICT(path) DO UPDATE SET record=excluded.record
            """)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw Failure(String(cString: sqlite3_errmsg(db)))
        }
        do {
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
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                throw Failure(String(cString: sqlite3_errmsg(db)))
            }
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }
}
