import Grain

extension Checks {
    private static func groupChecks() throws {
        let all = Set(EditGroup.allCases)
        try expect(EditGroup.standard == all.subtracting([.lensProfile, .distortion, .lensVignette, .transform, .crop]),
                   "default sync keeps each frame's lens corrections, perspective and framing")

        // Every control differs from neutral. Build expectations independently of the copy engine.
        func fixture(_ groups: Set<EditGroup>) -> Edits {
            var value = Edits(), basic = BasicEdits(), colour = ColourEdits(), finish = FinishingEdits()
            if groups.contains(.profile) { basic.profile = .vivid }
            if groups.contains(.whiteBalance) { value.warmth = 0.3; value.tint = 19 }
            if groups.contains(.exposure) { value.exposure = 1.5 }
            if groups.contains(.contrast) { value.contrast = 1.3 }
            if groups.contains(.highlights) { basic.highlights = -40 }
            if groups.contains(.shadows) { basic.shadows = 10 }
            if groups.contains(.whites) { basic.whites = 12 }
            if groups.contains(.blacks) { basic.blacks = -8 }
            if groups.contains(.vibrance) { value.vibrance = 0.2 }
            if groups.contains(.saturation) { value.saturation = 1.2 }
            if groups.contains(.texture) { basic.texture = 15 }
            if groups.contains(.clarity) { basic.clarity = 4 }
            if groups.contains(.dehaze) { basic.dehaze = 25 }
            var curves = CurveEdits()
            if groups.contains(.parametricCurve) {
                curves.lights = 20; curves.darks = 10; curves.shadows = -5; curves.highlights = -12
                curves.shadowSplit = 22; curves.midtoneSplit = 48; curves.highlightSplit = 82
            }
            if groups.contains(.pointCurve) {
                curves.red.place(CurvePoint(0.3, 0.4))
                curves.green.place(CurvePoint(0.5, 0.6))
                curves.blue.place(CurvePoint(0.7, 0.8))
                curves.composite.place(CurvePoint(0.2, 0.1))
            }
            if curves != CurveEdits() { value.curves = curves }
            if groups.contains(.mixer) { colour.mixer["Red", default: .init()].hue = 13 }
            if groups.contains(.grayMixer) { colour.grayMixer = ["Red": -17, "Aqua": 42] }
            if groups.contains(.grading) {
                colour.grading["Shadows", default: .init()].saturation = 60
                colour.blending = 23; colour.balance = -14
            }
            if groups.contains(.calibration) {
                colour.primaries["Blue", default: .init()].hue = -40
                colour.shadowTint = 15
            }
            if groups.contains(.sharpening) {
                finish.sharpen = 44; finish.radius = 1.2; finish.detail = 28; finish.masking = 8
            }
            if groups.contains(.luminanceNoise) {
                finish.luminance = 10; finish.lumaDetail = 43; finish.lumaContrast = 3
            }
            if groups.contains(.colorNoise) {
                finish.chroma = 15; finish.chromaDetail = 65; finish.smoothness = 70
            }
            if groups.contains(.lensProfile) { value.lens = false }
            if groups.contains(.distortion) { finish.distortion = 9 }
            if groups.contains(.lensVignette) {
                finish.lensAmount = 23; finish.lensMidpoint = 35
            }
            if groups.contains(.transform) {
                finish.vertical = 8; finish.horizontal = 5; finish.rotation = 2; finish.aspect = 1
                finish.scale = 105; finish.offsetX = -8; finish.offsetY = 10
            }
            if groups.contains(.vignette) {
                finish.amount = 11; finish.midpoint = 30; finish.roundness = 4; finish.feather = 40
                finish.highlights = 7
            }
            if groups.contains(.grain) {
                finish.grain = 18; finish.size = 15; finish.roughness = 34
            }
            if groups.contains(.crop) {
                value.crop = .square; value.turns = 2; value.centerX = 0.3; value.centerY = 0.7
                value.framing = CropFraming(rect: [0.1, 0.2, 0.8, 0.9], angle: 3)
            }
            if basic != BasicEdits() { value.basic = basic }
            if colour != ColourEdits() { value.colour = colour }
            if finish != FinishingEdits() { value.finishing = finish }
            return value
        }

        let source = fixture(all)
        for groups in EditGroup.allCases.map({ Set([$0]) }) + [EditGroup.standard, [], all] {
            var target = Edits()
            target.apply(source, groups: groups)
            try expect(target == fixture(groups), "copy only checked groups \(groups)")
            try expect(target.modifiedGroups == groups, "identify modified settings \(groups)")
            target = source
            target.apply(Edits(), groups: groups)
            try expect(target == fixture(all.subtracting(groups)), "reset only checked groups \(groups)")
            target.sync(from: Edits(), to: fixture(groups))
            // An imported frame has its own centre, so sync does not move the centre of a preset crop.
            if groups.contains(.crop) { target.centerX = source.centerX; target.centerY = source.centerY }
            try expect(target == source, "auto sync leaves every other setting alone \(groups)")
            target.sync(from: fixture(groups), to: Edits())
            try expect(target == fixture(all.subtracting(groups)), "auto sync resets only what changed \(groups)")
        }

        var explicit = Edits()
        explicit.basic = BasicEdits()
        explicit.colour = ColourEdits()
        explicit.finishing = FinishingEdits()
        explicit.curves = CurveEdits()
        explicit.tint = 0
        explicit.vibrance = 0
        explicit.colour?.mixer["Red"] = ColourControl()
        explicit.colour?.grayMixer = ["Blue": 0]
        explicit.colour?.grading["Midtones"] = ColourControl()
        explicit.colour?.primaries["Blue"] = ColourControl()
        try expect(explicit.modifiedGroups.isEmpty, "ignore explicit neutral settings")
        var target = source
        target.apply(explicit, groups: all)
        try expect(target == explicit, "copy all preserves explicit neutral records")
        target.apply(source, groups: [.parametricCurve, .pointCurve])
        explicit.curves = source.curves
        try expect(target == explicit, "partial copy preserves untouched neutral records")
    }

    static func syncChecks() throws {
        try groupChecks()
        var framed = Edits(), targetCrop = Edits()
        framed.framing = CropFraming(rect: [0.1, 0.2, 0.8, 0.9], angle: 0)
        targetCrop.sync(from: Edits(), to: framed)
        try expect(targetCrop.framing != nil && targetCrop.framing == framed.framing, "sync imported framing")
        var square = Edits()
        square.crop = .square
        var panned = square
        panned.centerX = 0.2
        targetCrop.sync(from: square, to: panned)
        try expect(targetCrop == framed, "panning a preset preserves a sibling's imported framing")
        targetCrop.sync(from: Edits(), to: square)
        try expect(targetCrop.framing == nil && targetCrop.crop == .square, "native crop replaces imported framing")
        var before = Edits()
        before.exposure = -1
        before.tint = 40
        before.basic = BasicEdits()
        before.basic?.highlights = 50
        before.colour = ColourEdits()
        before.colour?.mixer["Red", default: .init()].hue = 12
        before.colour?.mixer["Yellow", default: .init()].luminance = 10
        before.colour?.grayMixer = ["Red": 18, "Orange": -23]

        var after = before
        after.exposure = 1.5
        after.tint = nil
        after.basic?.shadows = 27
        after.colour?.mixer.removeAll()
        after.colour?.grayMixer = ["Orange": -23, "Yellow": 17]
        after.colour?.grading["Shadows", default: .init()].saturation = 30
        after.colour?.primaries["Blue", default: .init()].hue = -40
        after.finishing = FinishingEdits()
        after.finishing?.radius = 1.8
        after.curves = CurveEdits()
        after.curves?.red.place(CurvePoint(0.3, 0.4))

        var target = before
        target.tint = -25
        target.turns = 2
        target.basic?.highlights = -20
        target.basic?.profile = .vivid
        target.finishing = FinishingEdits()
        target.finishing?.sharpen = 45
        target.finishing?.grain = 16
        target.colour?.mixer["Red"]?.saturation = 55
        target.colour?.grayMixer = ["Red": -43, "Orange": -17, "Blue": 36]
        target.colour?.grading["Shadows", default: .init()].hue = 200
        target.colour?.primaries["Blue", default: .init()].saturation = -10
        target.curves = CurveEdits()
        target.curves?.lights = 41
        target.curves?.green.place(CurvePoint(0.5, 0.6))

        let original = target
        target.sync(from: before, to: before)
        try expect(target == original, "auto sync no-op preserves all settings")
        target.sync(from: before, to: after)
        try expect(target.exposure == 1.5 && target.tint == nil && target.turns == 2, "auto sync isolates changed controls")
        try expect(target.basic?.shadows == 27 && target.basic?.highlights == -20 && target.basic?.profile == .vivid,
                   "auto sync preserves unrelated basic adjustments")
        try expect(target.finishing?.radius == 1.8 && target.finishing?.sharpen == 45 && target.finishing?.grain == 16,
                   "auto sync changes radius independently of sharpening and grain")
        try expect(target.colour?.mixer["Yellow"] == nil && target.colour?.mixer["Red"]?.hue == 0 &&
                   target.colour?.mixer["Red"]?.saturation == 55, "auto sync handles sparse mixer resets")
        try expect(target.colour?.grayMixer == ["Orange": -17, "Blue": 36, "Yellow": 17],
                   "auto sync replaces only changed B&W bands, including resets")
        try expect(target.colour?.grading["Shadows"]?.hue == 200 && target.colour?.grading["Shadows"]?.saturation == 30 &&
                   target.colour?.primaries["Blue"]?.hue == -40 && target.colour?.primaries["Blue"]?.saturation == -10,
                   "auto sync merges grading and calibration by component")
        try expect(target.curves?.red == after.curves?.red && target.curves?.green == original.curves?.green &&
                   target.curves?.lights == 41, "auto sync copies one curve independently")
        target.sync(from: after, to: before)
        try expect(target.finishing?.radius == 1 && target.finishing?.grain == 16 &&
                   target.curves?.red == PointCurve() && target.curves?.green == original.curves?.green,
                   "auto sync resets nested controls to defaults without deleting other edits")
        var single = before
        single.sync(from: before, to: Edits())
        try expect(single == Edits(), "auto sync removes empty edit groups")
    }
}
