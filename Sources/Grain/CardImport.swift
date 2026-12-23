import Foundation

package enum CardImport {
    // Mounted camera media gets a prompt. Other volumes remain available via the manual picker.
    package static func volume(containing source: URL) -> URL? {
        guard let values = try? source.resourceValues(forKeys: [
            .volumeURLKey, .volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsEjectableKey
        ]), values.volumeIsLocal == true,
              values.volumeIsRemovable == true || values.volumeIsEjectable == true,
              let root = values.volume, cameraFolder(on: root) != nil else { return nil }
        return root
    }

    package static func cameraFolder(on volume: URL) -> URL? {
        let folder = volume.appending(component: "DCIM", directoryHint: .isDirectory)
        guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        return folder
    }

    // Previewing an import never creates a folder.
    package static func destination(in shoot: URL, photographer: String?) throws -> URL {
        guard let photographer else { return shoot }
        let name = photographer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil, name.utf8.count <= 255 else {
            throw Failure("Enter a photographer name that can be used as one folder name.")
        }
        return shoot.appending(component: name, directoryHint: .isDirectory)
    }

    package static func prepare(in shoot: URL, photographer: String?, cards: Set<URL>) throws -> URL {
        let root = shoot.standardizedFileURL.resolvingSymlinksInPath()
        let dest = try destination(in: root, photographer: photographer)
        let manager = FileManager.default
        for card in cards {
            guard cameraFolder(on: card) != nil else { throw Failure("The memory card was disconnected.") }
            let volume = card.standardizedFileURL.resolvingSymlinksInPath()
            if dest.pathComponents.starts(with: volume.pathComponents) {
                throw Failure("Choose a destination outside the source card.")
            }
        }
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw Failure("Choose an available shoot folder.")
        }
        if photographer != nil {
            if manager.fileExists(atPath: dest.path) {
                let values = try dest.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                guard values.isSymbolicLink != true && values.isDirectory == true else {
                    throw Failure("The photographer folder must be a directory inside the shoot.")
                }
            } else {
                try manager.createDirectory(at: dest, withIntermediateDirectories: false)
            }
        }
        return dest
    }
}
