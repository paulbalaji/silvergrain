import Foundation
import Grain

extension Checks {
    static func legacyChecks() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "Lightroom Settings/Develop Presets/Film")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let legacy = folder.appending(path: "Studio.LRTEMPLATE")
        let xmp = root.appending(path: "Studio.xmp")
        let template = #"""
        -- A literal table with a comment, an escaped name and nested local edits.
        s = {
            id = "fixture", internalName = "Fallback",
            title = "Caf\195\169 \"Studio\" \\ 1",
            type = 'Develop',
            value = {
                settings = {
                    Exposure2012 = 7e-1, ["Contrast2012"] = -30,
                    Sharpness = 40, LensProfileEnable = false,
                    HueAdjustmentOrange = 12, AutoGrayscaleMix = false, GrayMixerBlue = -38,
                    ToneCurvePV2012Red = { 0, 8, 128, 135, 255, 247 },
                    LocalCorrections = { { Exposure2012 = 4, Tint = 29 }, { Sharpness = 130 } },
                    CameraProfile = "Camera, Flat {v2}", ProcessVersion = "6.7",
                },
                version = 0,
            },
        };
        """#
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data(template.utf8)
        try bytes.write(to: legacy)
        let xml = #"""
        <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"
            c:Name="Café &quot;Studio&quot; \ 1" c:Exposure2012="0.70" c:Contrast2012="-30"
            c:Sharpness="40" c:LensProfileEnable="0" c:HueAdjustmentOrange="12" c:GrayMixerBlue="-38">
            <c:ToneCurvePV2012Red><r:Seq><r:li>0,8</r:li><r:li>128,135</r:li><r:li>255,247</r:li></r:Seq></c:ToneCurvePV2012Red>
          </r:Description>
        </r:RDF>
        """#
        try Data(xml.utf8).write(to: xmp)
        try Data("not a preset".utf8).write(to: folder.appending(path: "notes.txt"))
        let scan = Preset.discover(in: [root, folder, legacy, xmp])
        try expect(scan.failures.isEmpty && scan.presets.count == 2, "mixed catalogue folders deduplicate overlapping paths")
        guard let old = scan.presets.first(where: { $0.id == legacy }),
              let modern = scan.presets.first(where: { $0.id == xmp }) else { throw Failure("Missing preset") }
        try expect(old.name == "Café \"Studio\" \\ 1" && old.name == modern.name,
                   "legacy escaped UTF-8 and punctuation retain distinct same-name presets")
        try expect(old.supported == modern.supported && old.supported.count == 7 &&
                   old.unsupported == ["CameraProfile", "LocalCorrections", "ProcessVersion"],
                   "legacy reports nested masks and unsupported controls")
        var fromLegacy = Edits()
        fromLegacy.tint = 17
        var fromXMP = fromLegacy
        old.apply(to: &fromLegacy)
        modern.apply(to: &fromXMP)
        try expect(fromLegacy == fromXMP && fromLegacy.tint == 17 && fromLegacy.exposure == 0.7 &&
                   fromLegacy.colour?.grayMixer == ["Blue": -38] && fromLegacy.curves?.red.points.count == 3 && !fromLegacy.lens,
                   "legacy and XMP apply identical global controls without nested overrides")
        try expect(try Data(contentsOf: legacy) == bytes, "legacy source unchanged")

        func load(_ fields: String) throws -> PresetScan {
            let source = "s={internalName='Fallback', type='Develop', value={settings={\(fields)}}}"
            try Data(source.utf8).write(to: legacy)
            return Preset.discover(in: [legacy])
        }
        let partial = try load("Exposure2012=42, ToneCurvePV2012Blue={0,0,255,10,128,0}, Saturation=-10")
        try expect(partial.presets.first?.name == "Fallback" && partial.presets.first?.supported == ["Saturation"] &&
                   partial.presets.first?.unsupported == ["Exposure2012", "ToneCurvePV2012Blue"],
                   "legacy fallback name and invalid control isolation")
        let deep = String(repeating: "{", count: 40) + String(repeating: "}", count: 40)
        let invalid = [
            "Exposure2012=1, ['Exposure2012']=2", "Tint=0, Tint=9", "Broken={", "Missing=",
            "Name='bad\\q'", "Name='bad\\999'", "Unknown=\(deep)", "Exposure2012=1e999",
            "Temperature=5000 + 20", "Tint=calculate()", "Saturation=someVariable", "Nested={ Bad=function() end }",
            "--[[\nTint=22,\n--]]\nExposure2012=0.5"
        ]
        let rejected = try invalid.allSatisfy { fields in
            let result = try load(fields)
            return result.presets.isEmpty && result.failures.count == 1
        }
        try expect(rejected, "legacy rejects duplicate keys, malformed tables, deep recursion and expressions")
        let unsupported = try load("Masks = { { Tint=13 }, { true, false } }, Exposure = 1")
        try expect(unsupported.presets.first?.unsupported == ["Exposure", "Masks"] &&
                   unsupported.presets.first?.supported.isEmpty == true, "legacy unsupported-only preset has nothing to apply")
        for source in [template + "\nreturn s", template.replacingOccurrences(of: "'Develop'", with: "'Print'")] {
            try Data(source.utf8).write(to: legacy)
            let failed = Preset.discover(in: [root])
            try expect(failed.presets.count == 1 && failed.presets.first?.id == xmp && failed.failures.count == 1,
                       "legacy wrong type or trailing statements leave valid sibling presets available")
        }
    }
}
