import CryptoKit
import Darwin
import Foundation

// Which renderer a photo's edits were made with. Version numbers are saved in
// catalogues, so never reuse one. A photo without a saved version is version 1,
// Apple RAW with Core Image. The renderer that replaces it gets the next number.
package struct Rendering: Codable, Hashable, Sendable {
    // The only version this build draws. Raising it moves every photo when its
    // catalogue opens. See Catalogue.loadUpdated. Older builds then refuse to open it.
    package static let current = 1

    package struct Earlier: Codable, Hashable, Sendable {
        package let version: Int
        package let edits: Edits
    }

    package let version: Int
    // The edits as they were before each update, oldest first.
    package let earlier: [Earlier]

    init(version: Int = Rendering.current, earlier: [Earlier] = []) {
        self.version = version
        self.earlier = earlier
    }
}

extension Photo {
    package var renderingVersion: Int { rendering?.version ?? 1 }

    package mutating func updateRendering(to version: Int) {
        guard version > renderingVersion else { return }
        rendering = Rendering(version: version, earlier: (rendering?.earlier ?? []) +
                              [.init(version: renderingVersion, edits: edits)])
    }
}

// An external profile, known by its name and contents. A path says nothing
// about what the file held when a preview was made.
package struct ProfileIdentity: Hashable, Sendable {
    let name: String
    // Nil when any of the files is missing. Nothing then counts as up to date.
    let hash: String?

    package init(name: String, contents: [Data?]) {
        self.name = PreviewKey.token(name)
        var sha = SHA256()
        for data in contents {
            guard let data else { hash = nil; return }
            // Hash each file on its own so moving bytes between them counts.
            sha.update(data: Data(SHA256.hash(data: data)))
        }
        hash = String(PreviewKey.hex(sha.finalize()).prefix(16))
    }
}

// Everything that decides the pixels of a saved picture. Previews, thumbnails
// and frames in memory all use this one key.
package struct PreviewKey: Hashable, Sendable {
    let digest: String
    let version: Int
    // The macOS build for RAW files, since an update can change Apple's decoder.
    let decoder: String
    let profile: ProfileIdentity?
    // The lens mode or correction of an unedited picture, or a hash of the edits
    // in a finished one.
    let picture: String

    package init(digest: String, version: Int, decoder: String, profile: ProfileIdentity? = nil, picture: String) {
        self.digest = digest
        self.version = version
        self.decoder = Self.token(decoder)
        self.profile = profile
        self.picture = picture
    }

    // Nil when a profile is missing: no file can be this picture.
    package var file: String? {
        // JPEG, HEIC, PNG and TIFF never go through the RAW decoder. Their first
        // version keeps the names, and so the files, from before versions existed.
        if decoder == "image", version == 1, profile == nil { return "\(digest)-\(picture).jpg" }
        let look: String
        if let profile {
            guard let hash = profile.hash else { return nil }
            look = "\(profile.name)_\(hash)"
        } else { look = "none" }
        return "\(digest)-v\(version).\(decoder).\(look).\(picture).jpg"
    }

    // The version of a file that shows this same picture from another decoder,
    // profile revision or older renderer. Names from before versions existed,
    // such as digest-edge-1.jpg, are the first version from an unknown macOS.
    // An older renderer had other profiles, so only compare those within a version.
    package func version(ofOlder name: String) -> Int? {
        guard name.hasPrefix(digest + "-"), name.hasSuffix(".jpg") else { return nil }
        let parts = name.dropFirst(digest.count + 1).dropLast(4).split(separator: ".", omittingEmptySubsequences: false)
        guard let last = parts.last, last == picture else { return nil }
        if parts.count == 1 { return profile == nil || version > 1 ? 1 : nil }
        guard parts.count == 4, parts[0].first == "v", let found = Int(parts[0].dropFirst()), found <= version,
              found < version || parts[2].split(separator: "_").first.map(String.init) == profile?.name ?? "none"
        else { return nil }
        return found
    }

    // Whether a new file for this key replaces the named one. Only the macOS build may differ.
    func replaces(_ name: String) -> Bool {
        // The build that wrote a name without one is unknown.
        if name == "\(digest)-\(picture).jpg" { return version == 1 && profile == nil }
        func withoutDecoder(_ name: String) -> [Substring] {
            var parts = name.split(separator: ".")
            if parts.count == 5 { parts.remove(at: 1) }
            return parts
        }
        return file.map { withoutDecoder($0) == withoutDecoder(name) } ?? false
    }

    // Names a finished picture by its edits. Settings at their defaults don't count,
    // so adding one to a later build keeps the names of pictures saved before it.
    static func picture(_ edits: Edits) throws -> String {
        picture(edits: try json(edits), defaults: try json(defaults))
    }

    package static func picture(edits: Any, defaults: Any) -> String {
        let text = changes(edits, from: defaults, at: "").sorted().joined(separator: "\n")
        return "edits_" + hex(SHA256.hash(data: Data(text.utf8))).prefix(32)
    }

    package static func json(_ edits: Edits) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(edits))
    }

    // Every group of settings that is optional or keyed by name, at its defaults.
    // Framing has none, so compare it with a crop nobody makes.
    package static let defaults: Edits = {
        func controls(_ names: [String]) -> [String: ColourControl] {
            Dictionary(uniqueKeysWithValues: names.map { ($0, ColourControl()) })
        }
        var colour = ColourEdits()
        colour.mixer = controls(ColourEdits.names)
        colour.grading = controls(ColourEdits.zones)
        colour.primaries = controls(ColourEdits.primaryNames)
        var edits = Edits()
        edits.framing = CropFraming(rect: [0, 0, 1, 1], angle: 45)
        (edits.basic, edits.curves, edits.colour, edits.finishing) = (BasicEdits(), CurveEdits(), colour, FinishingEdits())
        return edits
    }()

    // One line per setting. Swift writes the numbers, since the system's JSON
    // text can change between macOS versions.
    private static func changes(_ value: Any, from normal: Any?, at path: String) -> [String] {
        if let fields = value as? [String: Any] {
            let defaults = normal as? [String: Any]
            return fields.flatMap { changes($1, from: defaults?[$0], at: path + "." + $0) }
        }
        if (value as? NSObject) == (normal as? NSObject) { return [] }
        if let list = value as? [Any] {
            let usual = (normal as? [Any])?.first
            return ["\(path)=\(list.count)"] + list.enumerated().flatMap { changes($1, from: usual, at: path + ".\($0)") }
        }
        return ["\(path)=\((value as? NSNumber).map { "\($0.doubleValue)" } ?? "\(value)")"]
    }

    static func token(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) })
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    package static let macOSBuild: String = {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }()
}
