import Grain

extension Checks {
    static func sliderChecks() throws {
        let exposure = SliderScale(-5...5, digits: 2)
        var drag = exposure.start(0, x: 54, width: 100)
        try expect(exposure.move(&drag, x: 54, fine: false) == 0, "off-centre thumb grab preserves exposure")
        try expect(exposure.move(&drag, x: 64, fine: false) == 1, "thumb tracks relative motion")
        try expect(exposure.move(&drag, x: 64, fine: true) == 1, "holding Shift mid-drag preserves position")
        try expect(exposure.move(&drag, x: 65, fine: true) == 1.01, "fine drag moves by a hundredth")
        try expect(exposure.move(&drag, x: 66, fine: false) == 1.11, "releasing Shift restores normal speed")
        var click = exposure.start(1, x: 25, width: 100)
        try expect(exposure.move(&click, x: 25, fine: false) == -2.5, "track click sets absolute position")
        try expect(exposure.move(&click, x: 35, fine: false) == -1.75, "rail follow-through is finer than the same ten-point thumb drag")
        try expect(exposure.move(&click, x: -20, fine: false) == -5 &&
                   exposure.move(&click, x: -18, fine: false) == -4.85, "drag resumes immediately after clamping")
        try expect(exposure.stepped(0.2, direction: 1) == 0.3 &&
                   exposure.stepped(0, direction: -1, coarse: true) == -0.33 &&
                   exposure.stepped(0, direction: 1, fine: true) == 0.01, "exposure keyboard steps")
        try expect(exposure.parse("+2.134") == 2.13 && exposure.parse(" −1,25 ") == -1.25 &&
                   exposure.parse("10") == 5, "numeric editor parses signed values and clamps")
        try expect(["", "-", "NaN", "1e309", "2.2.1"].allSatisfy { exposure.parse($0) == nil },
                   "invalid numeric entries preserve previous value")
        let tone = SliderScale(-100...100, digits: 0)
        var scrub = tone.start(12, x: 31)
        for x in 32...40 { _ = tone.move(&scrub, x: Double(x), fine: true) }
        try expect(tone.move(&scrub, x: 41, fine: true) == 13, "fine scrubbing retains fractional motion")
        let temp = SliderScale(2000...10000, digits: 0)
        try expect(temp.fraction(6500) == 0.5625 && temp.stepped(9990, direction: 1) == 10000,
                   "temperature uses its actual range")
    }
}
