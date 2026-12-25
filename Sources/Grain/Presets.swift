import CoreImage
import Foundation

package struct PresetScan: Sendable {
    package fileprivate(set) var presets = [Preset]()
    package fileprivate(set) var failures = [String]()
}

package struct Preset: Identifiable, Sendable {
    package static let adobeSettings = URL.applicationSupportDirectory.appending(path: "Adobe/CameraRaw/Settings")
    package static let legacySettings = URL.applicationSupportDirectory.appending(path: "Adobe/Lightroom/Develop Presets")
    package static let defaultLocations = [adobeSettings, legacySettings]
    package static let extensions = ["xmp", "lrtemplate"]
    package let id: URL
    package let name: String
    package let supported: [String]
    package let unsupported: [String]
    // Local UI only. Never include imported profile names or digests in diagnostics.
    package let profileWarning: String?
    private let asShot: Bool
    private let controls: [String: Double]
    private let pointCurves: [Channel: PointCurve]

    private enum Channel: String, Sendable {
        case composite = "ToneCurvePV2012"
        case red = "ToneCurvePV2012Red"
        case green = "ToneCurvePV2012Green"
        case blue = "ToneCurvePV2012Blue"
    }

    package static func discover(in roots: [URL] = defaultLocations) -> PresetScan {
        let files = FileManager.default
        var result = PresetScan()
        var paths = Set<URL>()
        for root in roots {
            guard root.isFileURL else {
                result.failures.append("Choose local files or folders.")
                continue
            }
            if defaultLocations.contains(root) && !files.fileExists(atPath: root.path) { continue }
            do {
                if try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    var unreadable = false
                    guard let entries = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                         errorHandler: { _, _ in unreadable = true; return true }) else {
                        throw Failure("Cannot read folder.")
                    }
                    for case let file as URL in entries where extensions.contains(file.pathExtension.lowercased()) {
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
    private static let grayscale = "ConvertToGrayscale"
    private static let profileFields = ["CameraProfile", "CameraProfileDigest", "ProfileName", "Look"]

    // An explicit XMP zero disables a RAW decoder stage. Positive values
    // use Silvergrain's finishing filters even on reduced RAWs.
    package func support(on photo: Photo) -> (supported: [String], unsupported: [String]) {
        guard photo.isRaw, id.pathExtension.lowercased() == "xmp",
              controls["Sharpness"] == 0 || controls["LuminanceSmoothing"] == 0 || controls["ColorNoiseReduction"] == 0
        else { return (supported, unsupported) }
        let filter = CIRAWFilter(imageURL: photo.url)
        var mapped = supported, unavailable = unsupported
        for (key, available) in [("Sharpness", filter?.isSharpnessSupported),
                                 ("LuminanceSmoothing", filter?.isLuminanceNoiseReductionSupported),
                                 ("ColorNoiseReduction", filter?.isColorNoiseReductionSupported)] {
            if controls[key] == 0, available != true, let index = mapped.firstIndex(of: key) {
                unavailable.append(mapped.remove(at: index))
            }
        }
        return (mapped, unavailable.sorted())
    }

    // Apple exposes one vendor correction switch, independent of Adobe profile identity.
    // Mapping the switch proves neither profile selection nor a change to pixels.
    package struct LensReport: Encodable, Sendable {
        package let requested: [String]
        package let appleToggleAvailable, appleToggleMapped, embeddedWarpRequired: Bool
        package let profileApplied = false
        package let pixelEffectVerified = false

        package init(photo: Photo, preset: Preset?, correctable: Bool, supported: inout [String], unsupported: inout [String]) {
            let toggle = "LensProfileEnable"
            let fields = [toggle, "LensProfileName", "LensProfileDigest", "LensProfileFilename",
                          "LensProfileSetup", "LensProfileIsEmbedded", "EmbeddedLensProfileName",
                          "EmbeddedLensProfileDigest", "EmbeddedLensProfileSetup"]
            requested = fields.filter { supported.contains($0) || unsupported.contains($0) }
            appleToggleAvailable = correctable
            embeddedWarpRequired = photo.requiresLensWarp == true
            appleToggleMapped = correctable && supported.contains(toggle) && preset?.conflictsWithWarp(on: photo) != true
            if !appleToggleMapped, let index = supported.firstIndex(of: toggle) {
                unsupported.append(supported.remove(at: index))
                unsupported.sort()
            }
        }
    }

    package struct ProfileReport: Encodable, Sendable {
        package let requested, applied: [String]
        package let nativeLook: String
    }

    // The effective Silvergrain look is separate from camera and creative profiles.
    // For example, a monochrome hint can render even when its Look is unsupported.
    package func profileReport(after edits: Edits) -> ProfileReport {
        let requested = Self.profileFields.filter { supported.contains($0) || unsupported.contains($0) }
        return ProfileReport(requested: requested, applied: requested.filter(supported.contains),
                             nativeLook: (edits.basic?.profile ?? .standard).rawValue)
    }

    private static let metadata: Set<String> = [
        "Name", "ShortName", "SortName", "Description", "Group", "Copyright", "UUID", "Version",
        "PresetType", "HasSettings", "Cluster", "ContactInfo"
    ]

    // Accept only one ordered RDF sequence of 8-bit input/output pairs.
    // Never flatten a nested mask or part of a malformed curve into a global edit.
    private static func pointCurve(_ node: XMLNode) -> PointCurve? {
        func children(_ element: XMLElement) -> [XMLNode] {
            (element.children ?? []).filter {
                $0.kind != .text || $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) != ""
            }
        }
        guard let property = node as? XMLElement, property.attributes?.isEmpty != false else { return nil }
        let content = children(property)
        guard content.count == 1, let sequence = content.first as? XMLElement,
              sequence.uri == rdf, sequence.localName == "Seq", sequence.attributes?.isEmpty != false else { return nil }
        let items = children(sequence)
        guard (2...256).contains(items.count) else { return nil }
        var pairs = [(UInt8, UInt8)]()
        for item in items {
            guard let entry = item as? XMLElement, entry.uri == rdf, entry.localName == "li",
                  entry.attributes?.isEmpty != false, entry.children?.allSatisfy({ $0.kind == .text }) == true,
                  let pair = entry.stringValue?.split(separator: ",", omittingEmptySubsequences: false),
                  pair.count == 2, let x = UInt8(pair[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                  let y = UInt8(pair[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            pairs.append((x, y))
        }
        return pointCurve(pairs)
    }

    private static func pointCurve(_ pairs: [(UInt8, UInt8)]) -> PointCurve? {
        guard (2...256).contains(pairs.count), let first = pairs.first, let last = pairs.last else { return nil }
        // Imported black and white points may clip horizontally. Our curve editor
        // anchors the end knots, so extend the nearest output to the input limit.
        var knots = pairs
        if first.0 > 0 { knots.insert((0, first.1), at: 0) }
        if last.0 < 255 { knots.append((255, last.1)) }
        var result = PointCurve()
        var previous = -1
        for (x, y) in knots {
            guard Int(x) > previous else { return nil }
            result.place(CurvePoint(Double(x) / 255, Double(y) / 255))
            previous = Int(x)
        }
        guard result.points.count == knots.count else { return nil }
        return result
    }

    // Lightroom can put the treatment in the Look parameter description.
    // Follow only that direct path, never recursive descriptions or masks.
    private static func monochromeLook(_ look: XMLElement) -> Bool {
        var nodes: [XMLElement] = [look]
        for (key, uri) in [("Description", rdf), ("Parameters", crs), ("Description", rdf)] {
            guard let current = nodes.last else { return false }
            let children = current.elements(forLocalName: key, uri: uri)
            // parseType="Resource" puts the properties on this node, without
            // an intervening rdf:Description. Never accept both spellings at once.
            if uri == rdf, let type = current.attribute(forLocalName: "parseType", uri: rdf) {
                guard type.stringValue == "Resource", children.isEmpty else { return false }
                continue
            }
            guard children.count <= 1 else { return false }
            guard let child = children.first else { break }
            nodes.append(child)
        }
        var treatment: String?
        for element in nodes {
            let fields: [XMLNode] = (element.attributes ?? []) + (element.children ?? [])
            for field in fields where field.uri == crs && field.localName == grayscale {
                guard treatment == nil, let value = field.stringValue,
                      field.children?.contains(where: { $0.kind == .element }) != true else { return false }
                treatment = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
        }
        return treatment == "true" || treatment == "1"
    }

    private init(url: URL) throws {
        let invalid = Failure("Invalid or unsupported preset.")
        let limit = 8 * 1024 * 1024
        let suffix = url.pathExtension.lowercased()
        guard Self.extensions.contains(suffix),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit, !data.contains(0) else { throw invalid }
        if suffix == "lrtemplate" {
            try self.init(url: url, legacy: LegacyTemplate(data))
            return
        }
        guard let xml = String(data: data, encoding: .utf8),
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
        var curves = [Channel: PointCurve]()
        var ignored = Set<String>()
        var looks = [XMLElement]()
        var title: String?
        for description in rdf.elements(forLocalName: "Description", uri: Self.rdf) {
            for node in (description.attributes ?? []) + (description.children ?? []) {
                guard node.uri == Self.crs, let key = node.localName else { continue }
                if key == "Look", let look = node as? XMLElement {
                    looks.append(look)
                    ignored.insert(key)
                    continue
                }
                if let channel = Channel(rawValue: key) {
                    guard curves[channel] == nil, !ignored.contains(key), let curve = Self.pointCurve(node) else {
                        curves[channel] = nil
                        ignored.insert(key)
                        continue
                    }
                    curves[channel] = curve
                    continue
                }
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
        if fields[Self.grayscale] == nil, !ignored.contains(Self.grayscale), fields["Look"] == nil,
           looks.count == 1, let look = looks.first, Self.monochromeLook(look) {
            fields[Self.grayscale] = "1"
        }
        try self.init(url: url, title: title, fields: fields, curves: curves, unmapped: ignored)
    }

    private init(url: URL, legacy: LegacyTemplate) throws {
        var fields = [String: String]()
        var curves = [Channel: PointCurve]()
        var ignored = Set<String>()
        for (key, value) in legacy.settings {
            if let channel = Channel(rawValue: key), let pairs = value.points, let curve = Self.pointCurve(pairs) {
                curves[channel] = curve
            } else if let text = value.text {
                if key == "LensProfileEnable", text == "true" || text == "false" {
                    fields[key] = text == "true" ? "1" : "0"
                } else {
                    fields[key] = text
                }
            } else {
                // A nested setting (e.g. a mask) must never become a global edit.
                ignored.insert(key)
            }
        }
        try self.init(url: url, title: legacy.title, fields: fields, curves: curves, unmapped: ignored)
    }

    private init(url: URL, title: String?, fields: [String: String], curves: [Channel: PointCurve],
                 unmapped: Set<String>) throws {
        var ignored = unmapped
        var settings = [String: Double]()
        if let value = fields[Self.grayscale], !ignored.contains(Self.grayscale) {
            switch value.lowercased() {
            case "true", "1": settings[Self.grayscale] = 1
            case "false", "0": settings[Self.grayscale] = 0
            default: ignored.insert(Self.grayscale)
            }
        }
        // Camera Raw profiles are independent of our native looks and the lens
        // correction toggle. Even an identical display name cannot select one.
        let requested = ignored.contains("CameraProfile") ? nil : fields["CameraProfile"]
        for key in Self.profileFields where fields[key] != nil { ignored.insert(key) }
        let treatment = settings[Self.grayscale] == 1 ? "Silvergrain will approximate the monochrome treatment." :
            "Only supported settings will be applied."
        if ignored.contains("CameraProfile") || ignored.contains("CameraProfileDigest") {
            let name = (requested ?? "").prefix(120).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let label = name.isEmpty ? "" : " “\(name)”"
            profileWarning = "Unsupported camera profile\(label). \(treatment)"
        } else if ignored.contains("Look") || ignored.contains("ProfileName") {
            profileWarning = "Unsupported creative profile. \(treatment)"
        } else {
            profileWarning = nil
        }
        // In an As Shot recipe the numeric pair describes the source camera’s
        // neutral. The RAW decoder already uses the target frame’s neutral.
        let asShot = fields["WhiteBalance"] == "As Shot" && !ignored.contains("WhiteBalance")
        for (key, text) in fields where !ignored.contains(key) && key != "WhiteBalance" && key != Self.grayscale {
            if asShot && (key == "Temperature" || key == "Tint") { continue }
            // Silvergrain only uses manual B&W Mix values.
            if key == "AutoGrayscaleMix", ["false", "0"].contains(text.lowercased()) { continue }
            guard let value = Double(text), value.isFinite else { ignored.insert(key); continue }
            switch key {
            case "Exposure2012" where (-5...5).contains(value): settings[key] = value
            case "Contrast2012" where (-100...100).contains(value): settings[key] = 1 + value / 200
            case "Saturation" where (-100...100).contains(value): settings[key] = 1 + value / 100
            case "Vibrance" where (-100...100).contains(value): settings[key] = value / 100
            case "Temperature" where (2000...10000).contains(value): settings[key] = value - 6500
            case "Tint" where (-150...150).contains(value): settings[key] = value
            case "LensProfileEnable" where value == 0 || value == 1: settings[key] = value
            default:
                var sample = Edits()
                if Self.applyExtra(key, value, to: &sample) { settings[key] = value }
                else { ignored.insert(key) }
            }
        }
        // Old and new names can target the same slider. Resolve conflicts
        // after validation so an invalid setting cannot displace a valid one.
        for (legacy, current) in [
            ("SplitToningShadowHue", "ColorGradeShadowHue"),
            ("SplitToningShadowSaturation", "ColorGradeShadowSat"),
            ("SplitToningHighlightHue", "ColorGradeHighlightHue"),
            ("SplitToningHighlightSaturation", "ColorGradeHighlightSat"),
            ("SplitToningBalance", "ColorGradeBalance"),
        ] {
            if let old = settings[legacy], let new = settings[current], old != new {
                settings[legacy] = nil
                ignored.insert(legacy)
            }
        }
        if !asShot, let mode = fields["WhiteBalance"],
           mode != "Custom" || settings["Temperature"] == nil || settings["Tint"] == nil {
            ignored.insert("WhiteBalance")
        }
        guard asShot || !settings.isEmpty || !curves.isEmpty || !ignored.isEmpty else { throw Failure("No preset settings.") }
        id = url
        name = title.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        self.asShot = asShot
        controls = settings
        pointCurves = curves
        supported = (Array(settings.keys) + curves.keys.map(\.rawValue) + (asShot ? ["WhiteBalance"] : [])).sorted()
        unsupported = ignored.sorted()
    }

    private static func applyExtra(_ key: String, _ value: Double, to edits: inout Edits) -> Bool {
        var basic = edits.basic ?? BasicEdits()
        if key == grayscale {
            if value == 1 { basic.profile = .mono }
            else if basic.profile == .mono { basic.profile = .standard }
            edits.basic = basic == BasicEdits() ? nil : basic
            return true
        }
        var curves = edits.curves ?? CurveEdits()
        var colour = edits.colour ?? ColourEdits()
        var finishing = edits.finishing ?? FinishingEdits()
        if basic.setXMP(key, value: value) { edits.basic = basic }
        else if curves.setXMP(key, value: value) { edits.curves = curves }
        else if colour.setXMP(key, value: value) { edits.colour = colour == ColourEdits() ? nil : colour }
        else if finishing.setXMP(key, value: value) { edits.finishing = finishing }
        else { return false }
        return true
    }

    // Lightroom can disable a separate profile while retaining a mandatory embedded warp.
    // Apple's single switch cannot express those choices independently.
    package func conflictsWithWarp(on photo: Photo) -> Bool {
        guard controls["LensProfileEnable"] == 0 else { return false }
        return photo.requiresLensWarp == true || photo.unresolvedWarp
    }

    package func apply(to photo: inout Photo) {
        if controls["LensProfileEnable"] == 0 { photo.resolveLensWarp() }
        let prior = photo.edits.lens
        apply(to: &photo.edits)
        if id.pathExtension.lowercased() == "xmp" {
            if photo.isRaw {
                if controls["Sharpness"] == 0 { photo.edits.finishing?.disableRawSharpening = true }
                if controls["LuminanceSmoothing"] == 0 { photo.edits.finishing?.disableRawLuminanceNoiseReduction = true }
                if controls["ColorNoiseReduction"] == 0 { photo.edits.finishing?.disableRawColorNoiseReduction = true }
            } else if photo.edits.finishing == FinishingEdits() {
                // A no-op on the JPEG must not outrank an edited RAW sibling.
                photo.edits.finishing = nil
            }
        }
        if conflictsWithWarp(on: photo) {
            photo.edits.lens = (photo.requiresLensWarp == true && photo.correctable) || prior
        }
    }

    package func apply(to edits: inout Edits) {
        for (key, value) in controls { _ = Self.applyExtra(key, value, to: &edits) }
        if !pointCurves.isEmpty {
            var curves = edits.curves ?? CurveEdits()
            for (channel, curve) in pointCurves {
                switch channel {
                case .composite: curves.composite = curve
                case .red: curves.red = curve
                case .green: curves.green = curve
                case .blue: curves.blue = curve
                }
            }
            edits.curves = curves
        }
        if let value = controls["Exposure2012"] { edits.exposure = value }
        if let value = controls["Contrast2012"] { edits.contrast = value }
        if let value = controls["Saturation"] { edits.saturation = value }
        if let value = controls["Vibrance"] { edits.vibrance = value }
        if asShot {
            edits.warmth = 0
            edits.tint = nil
        } else {
            if let value = controls["Temperature"] { edits.warmth = value }
            if let value = controls["Tint"] { edits.tint = value }
        }
        if let value = controls["LensProfileEnable"] { edits.lens = value == 1 }
    }
}
