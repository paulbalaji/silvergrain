import Foundation
import Grain
import ImageIO

extension Checks {
    static func presetChecks(_ photo: Photo, engine: Imaging) async throws {
        try legacyChecks()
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
        try expect(preset.name == "Test & Verify" && preset.supported.count == 8 && preset.profileWarning == nil &&
                   preset.unsupported == ["MaskGroupBasedCorrections", "ProcessVersion", "ToneCurvePV2012"],
                   "XMP names, namespaces and unsupported controls")
        var edits = Edits()
        edits.crop = .wide
        preset.apply(to: &edits)
        try expect(edits.exposure == 0.7 && edits.contrast == 1.1 && edits.saturation == 0.75 &&
                   edits.warmth == -4500 && edits.tint == -9 && edits.vibrance == 0.35 &&
                   !edits.lens && edits.crop == .wide && edits.basic?.clarity == 10, "apply global controls only and preserve unrelated edits")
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
        try pointPresetChecks(fixture)
        try await profilePresetChecks(photo, engine: engine, folder: folder)
        let external = "<!DOCTYPE x [<!ENTITY sample SYSTEM 'file:///never-read'>]>" + xml
        try Data(external.utf8).write(to: fixture)
        let failed = Preset.discover(in: [fixture])
        try expect(failed.presets.isEmpty && failed.failures.count == 1, "reject XML document types before parsing")
    }

    private static func profilePresetChecks(_ photo: Photo, engine: Imaging, folder: URL) async throws {
        func read(_ attributes: String, _ elements: String = "") throws -> Preset {
            let xml = """
            <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/" \(attributes)>
                \(elements)
              </r:Description>
            </r:RDF>
            """
            let file = folder.appending(path: "Profile.xmp")
            try Data(xml.utf8).write(to: file)
            guard let preset = Preset.discover(in: [file]).presets.first else { throw Failure("Missing profile preset") }
            return preset
        }
        func jpeg(_ input: Photo, _ prefix: String) async throws -> Data {
            var options = ExportOptions()
            options.prefix = prefix
            let plan = try options.plan([input])
            let report = try await engine.deliver(plan[0], folder: folder, options: options)
            guard let url = report.written.first else { throw Failure("Missing profile render") }
            let bytes = try Data(contentsOf: url)
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let frame = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  frame.width == input.width, frame.height == input.height else {
                throw Failure("Expected a full-size profile render")
            }
            return bytes
        }
        let lens = try read(#"c:LensProfileEnable="1" c:LensProfileName="Private lens" c:LensProfileDigest="secret" c:EmbeddedLensProfileName="Private embedded" c:Exposure2012="1""#)
        try expect(!photo.correctable && !Imaging.supportsLensCorrection(photo.url), "JPEG has no RAW lens switch")
        for available in [false, true] {
            var supported = lens.supported, unsupported = lens.unsupported
            let report = Preset.LensReport(photo: photo, preset: lens, correctable: available,
                                           supported: &supported, unsupported: &unsupported)
            let identities = ["EmbeddedLensProfileName", "LensProfileDigest", "LensProfileName"]
            let expected = identities + ["LensProfileEnable"]
            try expect(report.appleToggleAvailable == available && report.appleToggleMapped == available &&
                       !report.profileApplied && !report.pixelEffectVerified && report.requested.sorted() == expected.sorted() &&
                       supported == (available ? ["Exposure2012", "LensProfileEnable"] : ["Exposure2012"]) &&
                       unsupported == (available ? identities : expected.sorted()),
                       "lens capability only maps the vendor switch on a supported frame")
            let encoded = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
            try expect(!encoded.contains("Private") && !encoded.contains("secret"), "lens report omits names and digests")
        }
        let off = try read(#"c:LensProfileEnable="0" c:Exposure2012="0.75""#)
        var fixture = try JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any] ?? [:]
        fixture["correctable"] = true
        var frame = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fixture))
        frame.requiresLensWarp = true
        frame.edits.lens = false
        off.apply(to: &frame)
        var mapped = off.supported, unmapped = off.unsupported
        let warp = Preset.LensReport(photo: frame, preset: off, correctable: frame.correctable,
                                     supported: &mapped, unsupported: &unmapped)
        try expect(frame.edits.lens && frame.edits.exposure == 0.75 && warp.embeddedWarpRequired &&
                   warp.appleToggleAvailable && !warp.appleToggleMapped && mapped == ["Exposure2012"] &&
                   unmapped == ["LensProfileEnable"], "mandatory DNG warp keeps Apple corrections on and reports the conflict")
        frame.edits.lens = false
        let tone = try read(#"c:Exposure2012="0.5""#)
        tone.apply(to: &frame)
        try expect(!frame.edits.lens, "a tone preset preserves an explicit native lens choice")
        lens.apply(to: &frame)
        try expect(frame.edits.lens && !lens.conflictsWithWarp(on: frame), "explicit lens enable agrees with mandatory warp")
        frame.requiresLensWarp = nil
        lens.apply(to: &frame)
        try expect(frame.requiresLensWarp == nil, "lens enable does not inspect a legacy record")
        off.apply(to: &frame)
        try expect(frame.requiresLensWarp == false && !frame.edits.lens, "lens disable resolves a legacy non-DNG once")
        fixture["url"] = folder.appending(path: "offline.dng").absoluteString
        fixture.removeValue(forKey: "requiresLensWarp")
        var offline = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fixture))
        let zero = try read(#"c:Sharpness="0""#)
        let mixedDetail = try read(#"c:Sharpness="0" c:LuminanceSmoothing="5" c:ColorNoiseReduction="0""#)
        let missing = mixedDetail.support(on: offline)
        try expect(missing.supported == ["LuminanceSmoothing"] && missing.unsupported == ["ColorNoiseReduction", "Sharpness"],
                   "unavailable RAW decoder controls stay separate from positive finishing amounts")
        let ordinary = mixedDetail.support(on: photo)
        try expect(ordinary.supported == mixedDetail.supported && ordinary.unsupported.isEmpty &&
                   tone.support(on: offline).supported == ["Exposure2012"],
                   "JPEG and omitted RAW controls keep ordinary preset support")
        var jpegFrame = photo
        zero.apply(to: &jpegFrame)
        try expect(jpegFrame.edits.finishing == nil, "zero sharpening preserves JPEG finishing defaults")
        var raw = offline
        zero.apply(to: &raw)
        let disabled = raw.edits
        try expect(disabled.modifiedGroups == [.sharpening] &&
                   disabled != jpegFrame.edits, "explicit XMP zero is a RAW sharpening edit")
        jpegFrame.edits = disabled
        try expect(jpegFrame.edits == Edits(), "pasting only RAW sharpening leaves JPEG unedited")
        jpegFrame.edits.exposure = 1
        jpegFrame.edits.apply(disabled, groups: [.sharpening])
        try expect(jpegFrame.edits.finishing == nil && jpegFrame.edits.exposure == 1,
                   "syncing RAW sharpening to JPEG preserves other edits")
        let saved = try JSONEncoder().encode(disabled)
        try expect(try JSONDecoder().decode(Edits.self, from: saved) == disabled, "RAW sharpening choice survives reopen")
        var copied = Edits()
        copied.apply(disabled, groups: [.sharpening])
        try expect(copied == disabled, "copy sharpening includes decoder choice")
        copied.apply(Edits(), groups: [.sharpening])
        try expect(copied == Edits(), "reset sharpening restores decoder default")
        tone.apply(to: &raw)
        try expect(raw.edits.finishing == disabled.finishing, "omitted sharpening preserves decoder choice")
        try read(#"c:Sharpness="40""#).apply(to: &raw)
        copied.finishing = raw.edits.finishing
        copied.sync(from: Edits(), to: disabled)
        try expect(copied == disabled, "auto sync replaces sibling amount on explicit zero")
        raw.edits.finishing?.sharpen = 0
        try expect(raw.edits.finishing == FinishingEdits(), "manual amount returns to decoder default")
        copied.sync(from: disabled, to: Edits())
        try expect(copied == Edits(), "auto sync clears explicit zero")
        let noColorNoise = try read(#"c:ColorNoiseReduction="0""#)
        raw = offline
        noColorNoise.apply(to: &raw)
        let colorOnly = raw.edits
        try expect(colorOnly.modifiedGroups == [.colorNoise], "zero colour noise is independent of sharpening")
        jpegFrame.edits = colorOnly
        try expect(jpegFrame.edits == Edits(), "RAW colour noise choice stays off JPEG copies")
        zero.apply(to: &raw)
        let both = raw.edits
        try expect(both.modifiedGroups == [.sharpening, .colorNoise] &&
                   both.finishing?.luminance == 0, "separate RAW detail presets compose")
        let reopened = try JSONDecoder().decode(Edits.self, from: JSONEncoder().encode(both))
        try expect(reopened == both, "both RAW detail requests persist")
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(both.finishing)) as? [String: Any] ?? [:]
        old.removeValue(forKey: "disableRawColorNoiseReduction")
        let oldDetail = try JSONDecoder().decode(FinishingEdits.self, from: JSONSerialization.data(withJSONObject: old))
        try expect(oldDetail == disabled.finishing, "older zero chroma amounts keep decoder defaults")
        copied = disabled
        copied.apply(colorOnly, groups: [.colorNoise])
        try expect(copied == both, "copy colour noise preserves explicit sharpening")
        copied.apply(Edits(), groups: [.colorNoise])
        try expect(copied == disabled, "reset only colour noise")
        try read(#"c:ColorNoiseReduction="25""#).apply(to: &raw)
        try expect(raw.edits.finishing?.chroma == 25, "positive XMP chroma restores manual reduction")
        copied = raw.edits
        copied.sync(from: disabled, to: both)
        try expect(copied == both, "auto sync replaces sibling chroma on explicit zero")
        copied.sync(from: both, to: disabled)
        try expect(copied == disabled, "auto sync restores decoder colour noise alone")
        raw.edits = both
        raw.edits.finishing?.chroma = 0
        try expect(raw.edits == disabled, "manual chroma reset preserves RAW sharpening")
        let noLuma = try read(#"c:LuminanceSmoothing="0""#)
        raw = offline
        noLuma.apply(to: &raw)
        let lumaOnly = raw.edits
        try expect(lumaOnly.modifiedGroups == [.luminanceNoise], "explicit zero luminance noise is a separate RAW edit")
        noLuma.apply(to: &jpegFrame)
        try expect(jpegFrame.edits == Edits(), "explicit zero luminance noise leaves JPEG unedited")
        raw.edits = both
        noLuma.apply(to: &raw)
        let allDetail = raw.edits
        let savedDetail = try JSONEncoder().encode(allDetail)
        try expect(try JSONDecoder().decode(Edits.self, from: savedDetail) == allDetail &&
                   allDetail.modifiedGroups == [.sharpening, .luminanceNoise, .colorNoise],
                   "all three RAW detail overrides persist together")
        jpegFrame.edits = allDetail
        try expect(jpegFrame.edits == Edits(), "pasting RAW detail overrides skips JPEG")
        copied = both
        copied.apply(lumaOnly, groups: [.luminanceNoise])
        try expect(copied == allDetail, "copy luminance noise preserves other decoder choices")
        copied.apply(Edits(), groups: [.luminanceNoise])
        try expect(copied == both, "older zero luminance amounts retain decoder defaults")
        try read(#"c:LuminanceSmoothing="25""#).apply(to: &raw)
        try expect(raw.edits.finishing?.luminance == 25, "positive XMP restores manual luminance noise reduction")
        copied = raw.edits
        copied.sync(from: both, to: allDetail)
        try expect(copied == allDetail, "auto sync replaces a positive sibling amount on explicit zero")
        copied.sync(from: allDetail, to: both)
        try expect(copied == both, "auto sync restores only decoder luminance noise")
        raw.edits = allDetail
        raw.edits.finishing?.luminance = 0
        try expect(raw.edits == both, "manual luminance reset keeps sharpening and colour noise overrides")
        for prior in [true, false] {
            offline.edits.lens = prior
            off.apply(to: &offline)
            try expect(offline.requiresLensWarp == nil && offline.edits.lens == prior &&
                       offline.edits.exposure == 0.75 && off.conflictsWithWarp(on: offline),
                       "legacy offline DNG preserves its lens choice while other controls apply")
        }
        fixture["url"] = folder.appending(path: "offline.NEF").absoluteString
        fixture["requiresLensWarp"] = false
        fixture["camera"] = "NIKON ZR"
        var zr = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fixture))
        try expect(off.conflictsWithWarp(on: zr), "legacy NEF placeholder is unknown before preset application")
        for prior in [true, false] {
            zr.edits.lens = prior
            off.apply(to: &zr)
            try expect(zr.requiresLensWarp == nil && zr.edits.lens == prior && zr.edits.exposure == 0.75,
                       "legacy offline ZR retains its lens choice and accepts other controls")
        }
        var replaced = zr
        replaced.edits.lens = true
        try Data("replacement".utf8).write(to: replaced.url)
        off.apply(to: &replaced)
        try expect(replaced.requiresLensWarp == nil && replaced.edits.lens && off.conflictsWithWarp(on: replaced),
                   "a different file at the original path cannot supply lens metadata")
        try FileManager.default.removeItem(at: replaced.url)
        try FileManager.default.copyItem(at: photo.url, to: replaced.url)
        off.apply(to: &replaced)
        try expect(replaced.requiresLensWarp == false && !replaced.edits.lens && !off.conflictsWithWarp(on: replaced),
                   "the original bytes are inspected when restored")
        try FileManager.default.removeItem(at: replaced.url)
        zr.requiresLensWarp = true
        off.apply(to: &zr)
        try expect(zr.edits.lens && off.conflictsWithWarp(on: zr), "known required ZR warp survives disconnection")
        zr.edits.lens = false
        tone.apply(to: &zr)
        try expect(!zr.edits.lens, "manual ZR override survives unrelated presets")
        fixture["nefWarpChecked"] = true
        var optional = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fixture))
        optional.edits.lens = true
        off.apply(to: &optional)
        try expect(!optional.edits.lens && !off.conflictsWithWarp(on: optional), "checked ZR without required warp allows disable")
        fixture.removeValue(forKey: "nefWarpChecked")
        fixture["camera"] = "NIKON Z 8"
        var other = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fixture))
        other.edits.lens = true
        off.apply(to: &other)
        try expect(!other.edits.lens, "legacy non-ZR NEF still maps lens disable offline")
        var unavailable = photo
        unavailable.requiresLensWarp = true
        for prior in [true, false] {
            unavailable.edits.lens = prior
            off.apply(to: &unavailable)
            try expect(unavailable.edits.lens == prior, "warp conflict without a vendor switch preserves the existing choice")
        }
        let invalidLens = try read(#"c:LensProfileEnable="9""#)
        var supported = invalidLens.supported, unsupported = invalidLens.unsupported
        let rejected = Preset.LensReport(photo: photo, preset: invalidLens, correctable: true,
                                         supported: &supported, unsupported: &unsupported)
        try expect(!rejected.appleToggleMapped && unsupported == ["LensProfileEnable"],
                   "available Apple corrections cannot validate an invalid request")

        var fixed = photo
        fixed.edits.warmth = -450
        fixed.edits.tint = 7
        let neutral = try await jpeg(photo, "neutral-wb")
        for (i, detail) in ["", #"c:Temperature="3600" c:Tint="+23""#].enumerated() {
            let preset = try read(#"c:WhiteBalance="As Shot" "# + detail)
            var target = fixed
            preset.apply(to: &target)
            let output = try await jpeg(target, "as-shot-\(i)")
            try expect(preset.supported == ["WhiteBalance"] && preset.unsupported.isEmpty &&
                       target.edits.warmth == 0 && target.edits.tint == nil && output == neutral,
                       "As Shot restores the frame neutral and ignores source temperature and tint")
        }
        var unchanged = fixed
        try read(#"c:Exposure2012="1""#).apply(to: &unchanged)
        try expect(unchanged.edits.warmth == -450 && unchanged.edits.tint == 7,
                   "omitting white balance preserves the target corrections")
        let baseline = try await jpeg(fixed, "baseline")
        let cases = [
            (#"c:CameraProfile="Unknown Fixture""#, ["CameraProfile"]),
            (#"c:CameraProfileDigest="fixture-digest""#, ["CameraProfileDigest"]),
            (#"c:CameraProfile="Vivid" c:CameraProfileDigest="fixture-digest""#, ["CameraProfile", "CameraProfileDigest"]),
            (#"c:ProfileName="Unknown Fixture""#, ["ProfileName"])
        ]
        for (index, item) in cases.enumerated() {
            let preset = try read(item.0)
            var candidate = fixed
            preset.apply(to: &candidate.edits)
            let report = preset.profileReport(after: candidate.edits)
            let output = try await jpeg(candidate, "unsupported-\(index)")
            try expect(preset.profileWarning != nil && preset.unsupported == item.1 && preset.supported.isEmpty &&
                       report.requested == item.1 && report.applied.isEmpty && report.nativeLook == "Standard" &&
                       candidate.edits == fixed.edits && output == baseline,
                       "unsupported \(item.1) preserves fixed white balance and full-size JPEG bytes")
        }
        var edited = fixed
        var basic = BasicEdits()
        basic.profile = .mono
        edited.edits.basic = basic
        let native = try await jpeg(edited, "native")
        try expect(native != baseline, "native monochrome look changes rendered JPEG")

        let mixed = try read(#"c:Exposure2012="0.50" c:CameraProfileDigest="123""#,
                             "<c:CameraProfile>Vivid</c:CameraProfile>")
        mixed.apply(to: &edited.edits)
        try expect(mixed.profileWarning?.contains("Vivid") == true && mixed.supported == ["Exposure2012"] &&
                   mixed.unsupported == ["CameraProfile", "CameraProfileDigest"] &&
                   edited.edits.basic?.profile == .mono && edited.edits.exposure == 0.5,
                   "a matching built-in name cannot substitute for a requested camera profile")
        let ambiguous = try read(#"c:CameraProfile="First""#, "<c:CameraProfile>Second</c:CameraProfile>")
        try expect(ambiguous.profileWarning != nil && ambiguous.profileWarning?.contains("First") == false &&
                   ambiguous.unsupported == ["CameraProfile"], "conflicting profile names are never guessed")
        let look = try read("", #"<c:Look><r:Description c:Name="Look" c:Exposure2012="3"/></c:Look>"#)
        try expect(look.profileWarning != nil && look.unsupported == ["Look"] && look.supported.isEmpty,
                   "creative profile contents cannot leak into global edits")
        let parameters = """
        <c:Look><r:Description><c:Parameters>
          <r:Description c:ConvertToGrayscale="True" c:Clarity2012="8" c:Exposure2012="3"/>
        </c:Parameters></r:Description></c:Look>
        """
        var treatment = Edits()
        let monochrome = try read(#"c:CameraProfile="Unknown Fixture""#, parameters)
        var hinted = fixed
        monochrome.apply(to: &hinted.edits)
        let report = monochrome.profileReport(after: hinted.edits)
        let rendered = try await jpeg(hinted, "hinted")
        try expect(report.requested == ["CameraProfile", "Look"] && report.applied.isEmpty &&
                   report.nativeLook == "Monochrome" && hinted.edits.warmth == fixed.edits.warmth &&
                   hinted.edits.tint == fixed.edits.tint && rendered == native,
                   "monochrome hint matches the native render without applying the requested profiles")
        monochrome.apply(to: &treatment)
        try expect(monochrome.supported == ["ConvertToGrayscale"] && monochrome.unsupported == ["CameraProfile", "Look"] &&
                   monochrome.profileWarning?.contains("monochrome") == true && treatment.basic?.profile == .mono &&
                   treatment.basic?.clarity == 0 && treatment.exposure == 0,
                   "Look parameters supply only a monochrome hint and retain unsupported profile warnings")
        let compact = """
        <c:Parameters r:parseType="Resource">
          <c:ConvertToGrayscale>1</c:ConvertToGrayscale><c:Exposure2012>3</c:Exposure2012>
        </c:Parameters>
        """
        func resource(_ body: String) -> String {
            "<c:Look r:parseType=\"Resource\">\(body)</c:Look>"
        }
        let explicit = #"<c:Parameters><r:Description c:ConvertToGrayscale="True"/></c:Parameters>"#
        for (i, xml) in [resource(compact), resource(explicit),
                         "<c:Look><r:Description>\(compact)</r:Description></c:Look>"].enumerated() {
            let preset = try read("", xml)
            var target = fixed
            preset.apply(to: &target.edits)
            let output = try await jpeg(target, "resource-\(i)")
            try expect(preset.supported == ["ConvertToGrayscale"] && preset.unsupported == ["Look"] &&
                       output == native, "compact Look supplies only a monochrome hint")
        }
        for body in [compact + compact, "<c:Mask>\(compact)</c:Mask>", "<r:Description>\(compact)</r:Description>"] {
            let preset = try read("", resource(body))
            try expect(preset.supported.isEmpty && preset.unsupported == ["Look"],
                       "ambiguous or masked compact parameters cannot change treatment")
        }

        let legacyGrade = """
        c:SplitToningShadowHue="0" c:SplitToningShadowSaturation="100" c:SplitToningBalance="-50"
        c:SplitToningHighlightHue="160" c:SplitToningHighlightSaturation="20"
        """
        let modern = """
        c:ColorGradeShadowHue="240" c:ColorGradeShadowSat="80" c:ColorGradeBalance="30"
        c:ColorGradeHighlightHue="25" c:ColorGradeHighlightSat="45"
        """
        let grade = try read(modern)
        let split = try read(legacyGrade)
        var graded = fixed
        grade.apply(to: &graded.edits)
        let reference = try await jpeg(graded, "grade")
        for (i, attributes) in [legacyGrade + " " + modern, modern + " " + legacyGrade].enumerated() {
            let preset = try read(attributes)
            var target = fixed
            preset.apply(to: &target.edits)
            let output = try await jpeg(target, "aliases-\(i)")
            try expect(grade.supported.count == 5 && split.supported.count == 5 &&
                       preset.supported == grade.supported && preset.unsupported == split.supported &&
                       target.edits == graded.edits && output == reference && output != baseline,
                       "valid Colour Grading overrides conflicting Split Toning in either order")
        }
        let invalidGrade = try read(#"c:SplitToningBalance="10" c:ColorGradeBalance="110""#)
        let equal = try read(#"c:SplitToningBalance="10" c:ColorGradeBalance="10""#)
        try expect(invalidGrade.supported == ["SplitToningBalance"] && invalidGrade.unsupported == ["ColorGradeBalance"] &&
                   equal.supported.count == 2 && equal.unsupported.isEmpty,
                   "invalid or matching Colour Grading leaves valid legacy controls intact")
        let colour = try read(#"c:ConvertToGrayscale="False""#, parameters)
        var bands = Edits()
        try read(#"c:GrayMixerRed="60" c:GrayMixerOrange="-50" c:LuminanceAdjustmentRed="5""#).apply(to: &bands)
        let manual = try read(#"c:AutoGrayscaleMix="False" c:GrayMixerRed="0" c:GrayMixerAqua="-101""#,
                              "<c:GrayMixerBlue>+31.5</c:GrayMixerBlue>")
        manual.apply(to: &bands)
        try expect(manual.supported == ["GrayMixerBlue", "GrayMixerRed"] && manual.unsupported == ["GrayMixerAqua"] &&
                   bands.colour?.grayMixer == ["Orange": -50, "Blue": 31.5] &&
                   bands.colour?.mixer["Red"]?.luminance == 5 && bands.basic == nil,
                   "manual B&W presets reset explicit zeros and preserve omitted bands, colour and treatment")
        let automaticMix = try read(#"c:AutoGrayscaleMix="True""#)
        try expect(automaticMix.unsupported == ["AutoGrayscaleMix"], "automatic B&W mix remains unsupported")
        var resetMix = Edits()
        try read(#"c:GrayMixerBlue="-20""#).apply(to: &resetMix)
        try read(#"c:GrayMixerBlue="0""#).apply(to: &resetMix)
        try expect(resetMix == Edits(), "resetting the final B&W band clears the empty colour record")
        var sliders = fixed
        try read(#"c:ConvertToGrayscale="True" c:Vibrance="-100" c:Saturation="100""#).apply(to: &sliders)
        let mixedMono = try await jpeg(sliders, "mono-sliders")
        try expect(mixedMono == native && sliders.edits.vibrance == -1 && sliders.edits.saturation == 2,
                   "Monochrome stores global colour controls without changing the exported JPEG")
        colour.apply(to: &sliders)
        let restored = try await jpeg(sliders, "restored-colour")
        var direct = fixed
        try read(#"c:Vibrance="-100" c:Saturation="100""#).apply(to: &direct)
        let explicitColour = try await jpeg(direct, "explicit-colour")
        try expect(sliders.edits.vibrance == -1 && sliders.edits.saturation == 2 &&
                   restored == explicitColour && restored != baseline,
                   "returning to colour restores both XMP controls")
        colour.apply(to: &treatment)
        try expect(treatment == Edits(), "explicit colour overrides the monochrome Look and resets native monochrome")
        for preset in [try read("", "<c:ConvertToGrayscale>1</c:ConvertToGrayscale>"),
                       try read("", #"<c:Look><r:Description c:ConvertToGrayscale="True"/></c:Look>"#)] {
            var plain = Edits()
            preset.apply(to: &plain)
            try expect(plain.basic?.profile == .mono, "outer or direct Look monochrome flag is mapped")
        }
        let mask = "<c:MaskGroupBasedCorrections>\(parameters)</c:MaskGroupBasedCorrections>"
        let masked = try read("", "<c:Look><r:Description>\(mask)</r:Description></c:Look>")
        let invalid = try read(#"c:ConvertToGrayscale="unknown""#, parameters)
        let repeated = try read("", parameters + parameters)
        try expect(masked.supported.isEmpty && invalid.supported.isEmpty && repeated.supported.isEmpty,
                   "masked, malformed and ambiguous monochrome hints are ignored")
        let file = folder.appending(path: "Profile.lrtemplate")
        let legacy = "s={type='Develop',value={settings={CameraProfile='Unknown Legacy',LensProfileEnable=true}}}"
        try Data(legacy.utf8).write(to: file)
        let preset = Preset.discover(in: [file]).presets.first
        try expect(preset?.profileWarning?.contains("Unknown Legacy") == true &&
                   preset?.unsupported == ["CameraProfile"] && preset?.supported == ["LensProfileEnable"],
                   "legacy camera profiles stay distinct from the lens correction toggle")
    }

    private static func pointPresetChecks(_ fixture: URL) throws {
        func read(_ content: String) throws -> Preset {
            let xml = """
            <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/">
                \(content)
              </r:Description>
            </r:RDF>
            """
            try Data(xml.utf8).write(to: fixture)
            guard let preset = Preset.discover(in: [fixture]).presets.first else { throw Failure("Missing curve preset") }
            return preset
        }
        func curve(_ suffix: String, _ middle: String) -> String {
            """
            <c:ToneCurvePV2012\(suffix)>
              <r:Seq><r:li>0, 8</r:li>\(middle)<r:li>255, 247</r:li></r:Seq>
            </c:ToneCurvePV2012\(suffix)>
            """
        }
        let red = curve("Red", "<r:li>127, 81</r:li><r:li>128, 84</r:li>")
        let rgb = curve("", "<r:li>128,135</r:li>")
        let original = try read(red + rgb + curve("Blue", "<r:li>128, 113</r:li>") + curve("Green", ""))
        var edits = Edits()
        original.apply(to: &edits)
        guard let curves = edits.curves else { throw Failure("No point curves applied") }
        try expect(original.unsupported.isEmpty && original.supported.count == 4 &&
                   curves.red.points.count == 4 && curves.red.points[2].y == 84.0/255 &&
                   curves.composite.points[1].y == 135.0/255 && curves.blue.points[1].y == 113.0/255 &&
                   curves.green.points.first?.y == 8.0/255, "XMP composite and RGB point curves with adjacent knots")
        let partial = try read(curve("Green", "<r:li>80, 60</r:li>") + "<c:ParametricLights>12</c:ParametricLights>" +
                               "<c:MaskGroupBasedCorrections><r:Description>\(red)</r:Description></c:MaskGroupBasedCorrections>")
        edits.curves?.highlights = 45
        partial.apply(to: &edits)
        try expect(partial.supported == ["ParametricLights", "ToneCurvePV2012Green"] &&
                   partial.unsupported == ["MaskGroupBasedCorrections"] && edits.curves?.highlights == 45 &&
                   edits.curves?.lights == 12 && edits.curves?.green.points.count == 3 &&
                   edits.curves?.red == curves.red && edits.curves?.blue == curves.blue && edits.curves?.composite == curves.composite,
                   "XMP merges only supplied curves and skips nested masks")
        let clipped = try read(red.replacingOccurrences(of: "0, 8", with: "4, 8")
            .replacingOccurrences(of: "255, 247", with: "250, 247"))
        var extended = Edits()
        clipped.apply(to: &extended)
        let points = extended.curves?.red.points ?? []
        try expect(points.count == 6 && points[0].x == 0 && points[0].y == points[1].y &&
                   points[1].x == 4.0/255 && points[4].x == 250.0/255 && points[4].y == points[5].y && points[5].x == 1,
                   "clipped point curves preserve input endpoints and extend their output")
        let invalid = [red + red, red.replacingOccurrences(of: "r:Seq", with: "r:Bag"),
                       red.replacingOccurrences(of: "0, 8", with: "127, 8"),
                       red.replacingOccurrences(of: "255, 247", with: "128, 247"),
                       red.replacingOccurrences(of: "127, 81", with: "<r:Description>127, 81</r:Description>"),
                       curve("Red", "<r:li>128, 12</r:li><r:li>40, 1</r:li>"),
                       curve("Red", "<r:li>128, 256</r:li>"), curve("Red", "<r:li>120,,44</r:li>")]
        let skipped = try invalid.allSatisfy { content in
            let malformed = try read(content + rgb)
            malformed.apply(to: &edits)
            return malformed.supported == ["ToneCurvePV2012"] && malformed.unsupported == ["ToneCurvePV2012Red"] &&
                  edits.curves?.red == curves.red
        }
        try expect(skipped, "XMP rejects malformed, repeated and nested point lists without discarding valid channels")
    }
}
