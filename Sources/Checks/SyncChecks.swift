import Grain

extension Checks {
    static func syncChecks() throws {
        var framed = Edits(), targetCrop = Edits()
        framed.framing = CropFraming(rect: [0.1, 0.2, 0.8, 0.9], angle: 0)
        targetCrop.sync(from: Edits(), to: framed)
        try expect(targetCrop.framing != nil && targetCrop.framing == framed.framing, "sync imported framing")
        var square = Edits()
        square.crop = .square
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

        var after = before
        after.exposure = 1.5
        after.tint = nil
        after.basic?.shadows = 27
        after.colour?.mixer.removeAll()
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
