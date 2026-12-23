import Foundation

package struct PresetScan: Sendable {
    package fileprivate(set) var presets = [Preset]()
    package fileprivate(set) var failures = [String]()
}

package struct Preset: Identifiable, Sendable {
    package static let adobeSettings = URL.applicationSupportDirectory.appending(path: "Adobe/CameraRaw/Settings")
    package let id: URL
    package let name: String
    package let supported: [String]
    package let unsupported: [String]
    private let controls: [String: Double]

    package static func discover(in roots: [URL] = [adobeSettings]) -> PresetScan {
        let files = FileManager.default
        var result = PresetScan()
        var paths = Set<URL>()
        for root in roots {
            guard root.isFileURL else {
                result.failures.append("Choose local files or folders.")
                continue
            }
            if root == adobeSettings && !files.fileExists(atPath: root.path) { continue }
            do {
                if try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    var unreadable = false
                    guard let entries = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                         errorHandler: { _, _ in unreadable = true; return true }) else {
                        throw Failure("Cannot read folder.")
                    }
                    for case let file as URL in entries where file.pathExtension.lowercased() == "xmp" {
                        paths.insert(file.standardizedFileURL)
                    }
                    if unreadable { result.failures.append("Some preset folders could not be read.") }
                } else {
                    paths.insert(root.standardizedFileURL)
                }
            } catch { result.failures.append("Cannot read \(root.lastPathComponent).") }
        }
        for path in paths.sorted(by: { $0.path < $1.path }) {
            do { result.presets.append(try Preset(url: path)) }
            catch { result.failures.append("Cannot load \(path.lastPathComponent).") }
        }
        return result
    }

    private static let crs = "http://ns.adobe.com/camera-raw-settings/1.0/"
    private static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private static let metadata: Set<String> = [
        "Name", "ShortName", "SortName", "Description", "Group", "Copyright", "UUID", "Version",
        "PresetType", "HasSettings", "Cluster", "ContactInfo"
    ]

    private init(url: URL) throws {
        let invalid = Failure("Invalid or unsupported XMP.")
        let limit = 8 * 1024 * 1024
        guard url.pathExtension.lowercased() == "xmp",
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit,
              !data.contains(0), let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw invalid }

        let document = try XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement() else { throw invalid }
        let rdf: XMLElement
        if root.uri == Self.rdf && root.localName == "RDF" {
            rdf = root
        } else if root.uri == "adobe:ns:meta/", root.localName == "xmpmeta",
                  let element = root.elements(forLocalName: "RDF", uri: Self.rdf).first {
            rdf = element
        } else { throw invalid }

        // Only the outer Description contains global controls. Masks and profiles
        // may contain nested descriptions with identical field names.
        var fields = [String: String]()
        var ignored = Set<String>()
        var title: String?
        for description in rdf.elements(forLocalName: "Description", uri: Self.rdf) {
            for node in (description.attributes ?? []) + (description.children ?? []) {
                guard node.uri == Self.crs, let key = node.localName else { continue }
                let text = node.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if key == "Name" {
                    let alt = (node as? XMLElement)?.elements(forLocalName: "Alt", uri: Self.rdf).first
                    title = alt?.elements(forLocalName: "li", uri: Self.rdf).first?.stringValue ?? text
                }
                if Self.metadata.contains(key) || key.hasPrefix("AsShot") ||
                    key.hasPrefix("ShowIn") || key.hasPrefix("Supports") { continue }
                if key == "CameraModelRestriction" && text.isEmpty { continue }
                if key == "RequiresRGBTables" && ["false", "0"].contains(text.lowercased()) { continue }
                if node.children?.contains(where: { $0.kind == .element }) == true || fields[key] != nil {
                    ignored.insert(key)
                } else {
                    fields[key] = text
                }
            }
        }
        var settings = [String: Double]()
        for (key, text) in fields where !ignored.contains(key) && key != "WhiteBalance" {
            guard let value = Double(text), value.isFinite else { ignored.insert(key); continue }
            switch key {
            case "Exposure2012" where (-4...4).contains(value): settings[key] = value
            case "Contrast2012" where (-100...100).contains(value): settings[key] = 1 + value / 200
            case "Saturation" where (-100...100).contains(value): settings[key] = 1 + value / 100
            case "Vibrance" where (-100...100).contains(value): settings[key] = value / 100
            case "Temperature" where (2000...10000).contains(value): settings[key] = value - 6500
            case "Tint" where (-150...150).contains(value): settings[key] = value
            case "LensProfileEnable" where value == 0 || value == 1: settings[key] = value
            default: ignored.insert(key)
            }
        }
        if let mode = fields["WhiteBalance"],
           mode != "Custom" || settings["Temperature"] == nil || settings["Tint"] == nil {
            ignored.insert("WhiteBalance")
        }
        guard !settings.isEmpty || !ignored.isEmpty else { throw invalid }
        id = url
        name = title.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        controls = settings
        supported = settings.keys.sorted()
        unsupported = ignored.sorted()
    }

    package func apply(to edits: inout Edits) {
        if let value = controls["Exposure2012"] { edits.exposure = value }
        if let value = controls["Contrast2012"] { edits.contrast = value }
        if let value = controls["Saturation"] { edits.saturation = value }
        if let value = controls["Vibrance"] { edits.vibrance = value }
        if let value = controls["Temperature"] { edits.warmth = value }
        if let value = controls["Tint"] { edits.tint = value }
        if let value = controls["LensProfileEnable"] { edits.lens = value == 1 }
    }
}
