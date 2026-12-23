import Grain

extension Checks {
    static func sliderChecks() throws {
        let exposure = SliderScale(-5...5, digits: 2)
        var drag = SliderScale.Drag()
        var value = 0.0
        func move(_ x: Double, start: Double = 60, fine: Bool = false) -> Double {
            if let next = exposure.update(&drag, value: value, startX: start, x: x, width: 112, fine: fine) {
                value = next
            }
            return value
        }
        try expect(move(60) == 0 && drag.active, "off-centre thumb grab preserves exposure")
        try expect(move(70) == 1, "thumb tracks relative motion")
        try expect(move(70, fine: true) == 1, "holding Shift mid-drag preserves position")
        try expect(move(71, fine: true) == 1.01, "fine drag moves by a hundredth")
        try expect(move(72) == 1.11, "releasing Shift restores normal speed")
        try expect(drag.end(scrub: false) == .commit && !drag.active && drag.end(scrub: false) == .idle,
                   "a completed drag commits only once")
        try expect(move(31, start: 31) == -2.5, "track click sets absolute position")
        try expect(move(41, start: 31) == -1.75, "rail follow-through is finer than the same ten-point thumb drag")
        try expect(move(-14, start: 31) == -5 && move(-12, start: 31) == -4.85,
                   "drag resumes immediately after clamping")
        try expect(drag.end(scrub: false) == .commit, "rail click and drag commit together")
        try expect(exposure.stepped(0.2, direction: 1) == 0.3 &&
                   exposure.stepped(0, direction: -1, coarse: true) == -0.33 &&
                   exposure.stepped(0, direction: 1, fine: true) == 0.01, "exposure keyboard steps")
        try expect(exposure.parse("+2.134") == 2.13 && exposure.parse(" −1,25 ") == -1.25 &&
                   exposure.parse("10") == 5, "numeric editor parses signed values and clamps")
        try expect(["", "-", "NaN", "1e309", "2.2.1"].allSatisfy { exposure.parse($0) == nil },
                   "invalid numeric entries preserve previous value")
        let tone = SliderScale(-100...100, digits: 0)
        try expect(tone.update(&drag, value: 12, startX: 31, x: 32) == nil && drag.end(scrub: true) == .edit,
                   "a numeric field click opens the editor without a commit")
        value = 12
        for x in 32...41 {
            if let next = tone.update(&drag, value: value, startX: 31, x: Double(x), fine: true) { value = next }
        }
        try expect(value == 13 && drag.end(scrub: true) == .commit, "fine scrubbing retains fractional motion")
        let temp = SliderScale(2000...10000, digits: 0, neutral: 6500)
        let layout = temp.layout(6500, width: 172)
        try expect(temp.neutral == 6500 && layout.thumb_x == 91 && temp.stepped(9990, direction: 1) == 10000,
                   "temperature reset, thumb position and upper bound")
        let middle = temp.tick(5, width: 172)
        try expect(SliderScale.row.label_height == 20 && SliderScale.row.rail_height == 16,
                   "full and compact slider metrics cross the Swift ABI")
        try expect(layout.thumb_size == 10 && layout.tip.x == 5 && layout.left_control.x == -1 &&
                   layout.tick_count == 11 && middle.x == 85.6 && middle.height == 3,
                   "Zig thumb path and ticks cross the Swift ABI")
    }
}
