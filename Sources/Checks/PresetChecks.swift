import Foundation
import Grain

extension Checks {
    static func presetChecks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "Collection")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = folder.appending(path: "Test.XMP")
        let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"
                c:Exposure2012="+0.70" c:Contrast2012="20" c:Saturation="-25" c:ProcessVersion="15.4"
                c:AsShotTemperature="7100" c:ContactInfo="" c:ShowInPresets="True" c:SupportsAmount2="False"
                c:RequiresRGBTables="False" c:CameraModelRestriction="" c:WhiteBalance="Custom"
                c:Temperature="2000" c:Tint="-9" c:LensProfileEnable="0" c:Clarity2012="10">
              <c:Name><rdf:Alt><rdf:li xml:lang="x-default">Test &amp; Verify</rdf:li></rdf:Alt></c:Name>
              <c:Vibrance>35</c:Vibrance>
              <c:MaskGroupBasedCorrections><rdf:Description c:Exposure2012="3"/></c:MaskGroupBasedCorrections>
              <c:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li></rdf:Seq></c:ToneCurvePV2012>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(xml.utf8).write(to: fixture)
        try Data("ignored".utf8).write(to: folder.appending(path: "notes.txt"))
        let scan = Preset.discover(in: [root, fixture])
        try expect(scan.presets.count == 1 && scan.failures.isEmpty, "discover nested XMP once across overlapping inputs")
        guard let preset = scan.presets.first else { throw Failure("Expected a preset") }
        try expect(preset.name == "Test & Verify" && preset.supported.count == 7 &&
                   preset.unsupported == ["Clarity2012", "MaskGroupBasedCorrections", "ProcessVersion", "ToneCurvePV2012"],
                   "XMP names, namespaces and unsupported controls")
        var edits = Edits()
        edits.crop = .wide
        preset.apply(to: &edits)
        try expect(edits.exposure == 0.7 && edits.contrast == 1.1 && edits.saturation == 0.75 &&
                   edits.warmth == -4500 && edits.tint == -9 && edits.vibrance == 0.35 &&
                   !edits.lens && edits.crop == .wide, "apply global controls only and preserve unrelated edits")
        try expect(try Data(contentsOf: fixture) == Data(xml.utf8), "preset source bytes unchanged")
        let changed = xml.replacingOccurrences(of: "+0.70", with: "nan")
            .replacingOccurrences(of: "2000", with: "1e999")
            .replacingOccurrences(of: "<c:Vibrance>35", with: "<c:Vibrance><rdf:li>10</rdf:li>")
        try Data(changed.utf8).write(to: fixture)
        let updated = Preset.discover(in: [fixture])
        guard let invalid = updated.presets.first else { throw Failure("Expected a partially supported preset") }
        var existing = Edits()
        existing.exposure = 1.5
        invalid.apply(to: &existing)
        try expect(existing.exposure == 1.5 && existing.warmth == 0 && existing.vibrance == nil &&
                   Set(invalid.unsupported).isSuperset(of: ["Exposure2012", "Temperature", "Vibrance", "WhiteBalance"]),
                   "rescan excludes nonfinite and nested values")
        let automatic = xml.replacingOccurrences(of: "Custom", with: "Auto")
            .replacingOccurrences(of: "2000", with: "10000")
        try Data(automatic.utf8).write(to: fixture)
        let auto = Preset.discover(in: [fixture]).presets.first
        auto?.apply(to: &existing)
        try expect(auto?.unsupported.contains("WhiteBalance") == true && existing.warmth == 3500,
                   "white balance modes remain distinct from raw temperature and tint values")
        let external = "<!DOCTYPE x [<!ENTITY sample SYSTEM 'file:///never-read'>]>" + xml
        try Data(external.utf8).write(to: fixture)
        let failed = Preset.discover(in: [fixture])
        try expect(failed.presets.isEmpty && failed.failures.count == 1, "reject XML document types before parsing")
    }
}
