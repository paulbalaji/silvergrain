import Foundation
import GrainZig

// The ARW supplies distortion. Only the centred shading models from
// the local RAW lens profile cross into Zig.
package struct SonyShading {
    package let samples: [Double]
    package let zoom: Bool

    private static let primeLens = "FE 50mm F2.5 G"
    private static let zoomLens = "FE 24-105mm F4 G OSS"

    static func supports(_ photo: Photo) -> Bool {
        let lens = photo.lens.trimmingCharacters(in: .whitespacesAndNewlines)
        switch photo.cameraSettings.iso {
        case 250: return lens == primeLens
        case 100: return lens == zoomLens
        default: return false
        }
    }

    static func read(for raw: Data, from resources: URL) throws -> SonyShading {
        let id = raw.withUnsafeBytes { bytes in
            sg_a7iv_import_lens(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        let lens: String
        switch id {
        case 1: lens = primeLens
        case 2: lens = zoomLens
        default: throw Failure("Sharpening and noise reduction are not available for this Sony α7 IV lens or capture setting.")
        }
        let profile = resources.appending(path: "LensProfiles/1.0/Sony/SONY (Sony \(lens)) - RAW.lcp")
        guard let data = try? Imaging.readCameraFile(profile, limit: 1 << 20),
              let shading = try? SonyShading(data), shading.zoom == (id == 2) else {
            throw Failure("Cannot read the matching \(lens) lens profile from Lightroom Classic.")
        }
        return shading
    }

    private static let camera = "http://ns.adobe.com/photoshop/1.0/camera-profile"
    private static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private static let invalid = Failure("The Sony lens profile is invalid or does not match this photo.")

    package init(_ data: Data) throws {
        let camera = Self.camera, rdf = Self.rdf, invalid = Self.invalid
        guard data.count <= 1 << 20, !data.contains(0), let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw invalid }
        let document = try XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement(), root.uri == "adobe:ns:meta/", root.localName == "xmpmeta"
        else { throw invalid }

        func child(_ element: XMLElement, _ uri: String, _ name: String) throws -> XMLElement {
            let elements = (element.children ?? []).compactMap { $0 as? XMLElement }
            guard elements.count == 1, elements[0].uri == uri, elements[0].localName == name else { throw invalid }
            return elements[0]
        }
        func field(_ element: XMLElement, _ name: String) -> String? {
            element.attribute(forLocalName: name, uri: camera)?.stringValue
        }
        func number(_ element: XMLElement, _ name: String) throws -> Double {
            guard let text = field(element, name), let value = Double(text), value.isFinite else { throw invalid }
            return value
        }

        let record = try child(child(root, rdf, "RDF"), rdf, "Description")
        let profiles = try child(record, "http://ns.adobe.com/photoshop/1.0/", "CameraProfiles")
        let sequence = try child(profiles, rdf, "Seq")
        let allowed: Set<String> = ["Version", "ScaleFactor", "RadialDistortParam1",
                                    "RadialDistortParam2", "RadialDistortParam3"]
        var rows = [[Double]]()
        let items = sequence.elements(forLocalName: "li", uri: rdf)
        guard let first = items.first,
              let lens = field(try child(first, rdf, "Description"), "Lens") else { throw invalid }
        zoom = lens == Self.zoomLens
        guard zoom || lens == Self.primeLens else { throw invalid }
        for item in items {
            let row = try child(item, rdf, "Description")
            guard field(row, "Make") == "SONY", field(row, "Lens") == lens,
                  field(row, "CameraRawProfile") == "True", field(row, "SensorFormatFactor") == "1",
                  field(row, "PreferMetadataDistort") == "True" else { throw invalid }
            let perspective = try child(row, camera, "PerspectiveModel")
            // The first records contain only distortion coefficients.
            if perspective.children?.contains(where: { $0.kind == .element }) != true { continue }
            let model = try child(perspective, rdf, "Description")
            let shading = try child(model, camera, "VignetteModel")
            guard !zoom || field(row, "FocusDistance") == "3", perspective.attributes?.isEmpty != false,
                  field(model, "Version") == "2", (model.attributes ?? []).allSatisfy({
                      $0.uri == camera && allowed.contains($0.localName ?? "")
                  }), shading.attributes?.count == 3, shading.children?.isEmpty != false else { throw invalid }
            rows.append(try [number(row, "FocalLength"), number(row, "ApertureValue"),
                             number(shading, "VignetteModelParam1"), number(shading, "VignetteModelParam2"),
                             number(shading, "VignetteModelParam3")])
        }
        rows.sort { ($0[0], $0[1]) < ($1[0], $1[1]) }
        guard !rows.isEmpty else { throw invalid }
        samples = rows.flatMap { $0 }
    }
}
