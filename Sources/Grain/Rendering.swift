import CryptoKit
import Darwin
import Foundation

// Which renderer a photo's edits were made with. Version numbers are saved in
// catalogues, so never reuse one. A new renderer gets the next number.
package struct Rendering: Codable, Hashable, Sendable {
    // Apple RAW and Core Image. A photo without a saved version is always this
    // one, even after newer versions exist.
    package static let first = 1
    // Imports use this version. File import, Develop and export all follow the photo.
    package static let current = first
    // The versions this build can draw. Take one out when its renderer is deleted.
    package static let drawable: Set<Int> = [first]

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
    package var renderingVersion: Int { rendering?.version ?? Rendering.first }

    // Moves the edits to a newer version and keeps the old values. Save the
    // photo's preview first with Imaging.keepPreview.
    package mutating func updateRendering(to version: Int = Rendering.current) {
        guard version > renderingVersion else { return }
        rendering = Rendering(version: version, earlier: (rendering?.earlier ?? []) +
                              [.init(version: renderingVersion, edits: edits)])
    }

    package mutating func restoreEarlierRendering() {
        guard let rendering, let last = rendering.earlier.last else { return }
        self.rendering = Rendering(version: last.version, earlier: rendering.earlier.dropLast())
        edits = last.edits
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
    package func version(ofOlder name: String) -> Int? {
        guard name.hasPrefix(digest + "-"), name.hasSuffix(".jpg") else { return nil }
        let parts = name.dropFirst(digest.count + 1).dropLast(4).split(separator: ".", omittingEmptySubsequences: false)
        guard let last = parts.last, last == picture else { return nil }
        if parts.count == 1 { return profile == nil ? Rendering.first : nil }
        guard parts.count == 4, parts[0].first == "v", let found = Int(parts[0].dropFirst()), found <= version,
              parts[2].split(separator: "_").first.map(String.init) == profile?.name ?? "none" else { return nil }
        return found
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

// Why a preview is not what Silvergrain would draw now. Nil means it is.
package enum PreviewNotice: Equatable, Sendable {
    // The original can’t be read and the saved preview comes from another macOS or version.
    case outdated
    // This build cannot draw the photo's version. The saved preview has its edits.
    case saved
    // As above, but only a preview without the edits was saved.
    case unedited

    package var title: String {
        switch self {
        case .outdated: "Preview out of date"
        case .saved: "Saved preview"
        case .unedited: "Saved preview without your edits"
        }
    }

    package func help(for photo: Photo) -> String {
        switch self {
        case .outdated: "This saved preview is older and may differ from your export. Reconnect the original to update it."
        case .saved: photo.undrawable + " This is the last saved preview."
        case .unedited: photo.undrawable + " Your edits are kept, but this saved preview doesn’t show them."
        }
    }
}

extension Photo {
    var undrawable: String {
        renderingVersion > Rendering.current
            ? "This photo was edited in a newer Silvergrain. Update the app to edit or export it."
            : "This photo uses an older process version that Silvergrain can no longer draw."
    }
}
