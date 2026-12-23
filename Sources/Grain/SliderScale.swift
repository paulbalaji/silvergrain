import Foundation

/// Maps point motion to edit units. Keep the unrounded position between events
/// so small deltas accumulate and changing Shift never moves the thumb by itself.
package struct SliderScale: Sendable {
    package let range: ClosedRange<Double>
    package let digits: Int
    private let precision: Double
    private var span: Double { range.upperBound - range.lowerBound }

    package init(_ range: ClosedRange<Double>, digits: Int) {
        self.range = range
        self.digits = digits
        precision = pow(10, Double(digits))
    }

    private func clamp(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    package func rounded(_ value: Double) -> Double {
        let result = (clamp(value) * precision).rounded() / precision
        return result == 0 ? 0 : clamp(result)
    }

    package func parse(_ text: String) -> Double? {
        let number = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        guard let value = Double(number), value.isFinite else { return nil }
        return rounded(value)
    }

    package func stepped(_ value: Double, direction: Int, coarse: Bool = false, fine: Bool = false) -> Double {
        let increment: Double
        if fine { increment = 1 / precision }
        else if range == -5...5 && digits == 2 { increment = coarse ? 0.33 : 0.1 }
        else if range.lowerBound >= 1000 { increment = coarse ? 250 : 50 }
        else if digits == 0 && span >= 200 { increment = coarse ? 20 : 5 }
        else { increment = (coarse ? 5 : 1) / precision }
        return rounded(value + Double(direction) * increment)
    }

    package func fraction(_ value: Double) -> Double {
        span > 0 ? (clamp(value) - range.lowerBound) / span : 0
    }

    package struct Drag {
        fileprivate var position: Double
        fileprivate var lastX: Double
        fileprivate let unitsPerPoint: Double
    }

    /// Rail x is measured from the first tick. A scrub on the numeric field
    /// starts relative to the current value and has no absolute track position.
    package func start(_ value: Double, x: Double, width: Double? = nil) -> Drag {
        guard let width, width > 0 else {
            return Drag(position: value, lastX: x, unitsPerPoint: max(1 / precision, span / 500))
        }
        let onThumb = abs(x - fraction(value) * width) <= 6
        let position = onThumb ? value : clamp(range.lowerBound + span * x / width)
        // Jump to a bare rail click, then ease the follow-through. Keep the
        // starting sensitivity until mouse-up, even when crossing the thumb.
        return Drag(position: position, lastX: x, unitsPerPoint: span / width * (onThumb ? 1 : 0.75))
    }

    package func move(_ drag: inout Drag, x: Double, fine: Bool) -> Double {
        let delta = (x - drag.lastX) * drag.unitsPerPoint
        drag.position = clamp(drag.position + (fine ? delta / 10 : delta))
        drag.lastX = x
        return rounded(drag.position)
    }
}
