import Foundation
import zlib

// Fixed SDR Looks for original-file TIFF exports. The caller supplies the XMP.
// Zig's enhanced_profile.init validates the unpacked table and builds the spline.
package struct SDRLook: Sendable {
    package let name: String
    package let table: [UInt8]
    package let points: [Float]
    package var monochrome: Bool { name == "Adobe Monochrome" }

    private static let crs = "http://ns.adobe.com/camera-raw-settings/1.0/"
    private static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private static let invalid = Failure("Invalid or unsupported fixed SDR Look.")

    package init(_ data: Data) throws {
        let invalid = Self.invalid
        guard data.count <= 1 << 20, !data.contains(0), let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw invalid }
        let document = try XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever])
        guard var root = document.rootElement() else { throw invalid }
        if root.uri == "adobe:ns:meta/", root.localName == "xmpmeta" {
            let records = root.elements(forLocalName: "RDF", uri: Self.rdf)
            guard records.count == 1 else { throw invalid }
            root = records[0]
        }
        let descriptions = root.elements(forLocalName: "Description", uri: Self.rdf).filter { record in
            ((record.attributes ?? []) + (record.children ?? [])).contains { $0.uri == Self.crs }
        }
        guard root.uri == Self.rdf, root.localName == "RDF", descriptions.count == 1 else { throw invalid }
        let record = descriptions[0]
        var fields = [String: String]()
        var seen = Set<String>()
        var title: String?
        var curve: [Float]?
        for node in (record.attributes ?? []) + (record.children ?? []) {
            if node.kind != .element && node.kind != .attribute { continue }
            if node.kind == .attribute && node.uri != Self.crs { continue }
            guard node.uri == Self.crs, let key = node.localName, seen.insert(key).inserted else { throw invalid }
            switch key {
            case "Name":
                guard let element = node as? XMLElement else { throw invalid }
                let names = element.elements(forLocalName: "Alt", uri: Self.rdf)
                    .flatMap { $0.elements(forLocalName: "li", uri: Self.rdf) }
                    .filter { $0.attribute(forName: "xml:lang")?.stringValue == "x-default" }
                guard names.count == 1, names[0].children?.contains(where: { $0.kind == .element }) != true
                else { throw invalid }
                title = names[0].stringValue
            case "ShortName", "SortName", "Description", "Group":
                continue
            case "ToneCurvePV2012":
                curve = try Self.curve(node)
            case "ToneCurvePV2012Red", "ToneCurvePV2012Green", "ToneCurvePV2012Blue":
                guard try Self.curve(node) == [0, 0, 1, 1] else { throw invalid }
            default:
                guard (node as? XMLElement)?.attributes?.isEmpty != false,
                      node.children?.contains(where: { $0.kind == .element }) != true,
                      let value = node.stringValue else { throw invalid }
                fields[key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        func identifier(_ text: String) -> Bool {
            text.utf8.count == 32 && text.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        guard let title, let curve, let id = fields["LookTable"], identifier(id),
              let encoded = fields["Table_\(id)"] else { throw invalid }
        let allowed: Set<String> = [
            "PresetType", "Cluster", "UUID", "SupportsAmount", "SupportsColor", "SupportsMonochrome",
            "SupportsHighDynamicRange", "SupportsNormalDynamicRange", "SupportsSceneReferred",
            "SupportsOutputReferred", "CameraModelRestriction", "Copyright", "ContactInfo", "Version",
            "ProcessVersion", "ConvertToGrayscale", "CameraProfile", "LookTable", "HasSettings",
            "Clarity2012", "Table_\(id)"
        ]
        guard allowed.isSuperset(of: fields.keys),
              fields["PresetType"] == "Look", fields["CameraProfile"] == "Adobe Standard",
              fields["SupportsAmount"] == "False", fields["HasSettings"] == "True",
              fields["CameraModelRestriction", default: ""].isEmpty,
              ["SupportsNormalDynamicRange", "SupportsColor", "SupportsSceneReferred"].allSatisfy({
                  fields[$0, default: "True"] == "True"
              }) else { throw invalid }

        switch title {
        case "Adobe Color":
            guard fields["ConvertToGrayscale"] == "False", fields["Clarity2012"] == nil else { throw invalid }
        case "Adobe Monochrome":
            // The native renderer handles +8 Clarity separately on supported inputs.
            guard fields["ConvertToGrayscale"] == "True", Int(fields["Clarity2012"] ?? "") == 8,
                  identifier(fields["UUID"] ?? "") else { throw invalid }
        default: throw invalid
        }
        name = title
        table = try Self.unpack(encoded)
        points = curve
    }

    private static func curve(_ node: XMLNode) throws -> [Float] {
        func children(_ element: XMLElement) -> [XMLNode] {
            (element.children ?? []).filter {
                $0.kind != .text || $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) != ""
            }
        }
        guard let property = node as? XMLElement, property.attributes?.isEmpty != false else { throw invalid }
        let contents = children(property)
        guard contents.count == 1, let seq = contents.first as? XMLElement,
              seq.uri == rdf, seq.localName == "Seq", seq.attributes?.isEmpty != false else { throw invalid }
        let entries = children(seq)
        guard (2...256).contains(entries.count) else { throw invalid }
        var points = [Float]()
        var previous = -1
        for entry in entries {
            guard let item = entry as? XMLElement, item.uri == rdf, item.localName == "li",
                  item.attributes?.isEmpty != false, item.children?.allSatisfy({ $0.kind == .text }) == true,
                  let pair = item.stringValue?.split(separator: ",", omittingEmptySubsequences: false),
                  pair.count == 2, let x = UInt8(pair[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                  let y = UInt8(pair[1].trimmingCharacters(in: .whitespacesAndNewlines)),
                  Int(x) > previous else { throw invalid }
            points.append(Float(x) / 255)
            points.append(Float(y) / 255)
            previous = Int(x)
        }
        guard points.first == 0, previous == 255 else { throw invalid }
        return points
    }

    // Match Scripts/enhanced_profile.py. Base85 groups and words are little-endian.
    private static func unpack(_ text: String) throws -> [UInt8] {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?`'|()[]{}@%$#".utf8)
        let digits = text.utf8.filter { ![9, 10, 13, 32].contains($0) }
        var bytes = [UInt8]()
        for start in stride(from: 0, to: digits.count, by: 5) {
            let end = min(start + 5, digits.count)
            let count = end - start - 1
            var word: UInt64 = 0
            for byte in digits[start..<end].reversed() {
                guard let index = alphabet.firstIndex(of: byte) else { throw invalid }
                word = word * 85 + UInt64(index)
            }
            guard count > 0, word < (UInt64(1) << (8 * count)) else { throw invalid }
            for i in 0..<count {
                bytes.append(UInt8(truncatingIfNeeded: word >> (8 * i)))
            }
        }
        let size = 24 + 36 * 16 * 16 * 12
        guard bytes.count > 4,
              bytes.withUnsafeBytes({ $0.loadUnaligned(as: UInt32.self) }) == UInt32(size).littleEndian
        else { throw invalid }
        var table = [UInt8](repeating: 0, count: size)
        var length = uLongf(size)
        var consumed = uLong(bytes.count - 4)
        let status = bytes.withUnsafeBufferPointer { source in
            uncompress2(&table, &length, source.baseAddress?.advanced(by: 4), &consumed)
        }
        guard status == Z_OK, length == size, consumed == bytes.count - 4 else { throw invalid }
        return table
    }
}
