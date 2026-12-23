import Foundation
import GrainZig

/// Swift owns parsing and bindings. Every control uses the same native slider
/// implementation for typed values, keyboard steps, gestures and drawing.
package struct SliderScale: Sendable {
    private let scale: sg_slider_scale
    package var range: ClosedRange<Double> { scale.lower...scale.upper }
    package var digits: Int { Int(scale.digits) }
    package static let row = sg_slider_row(0)
    package static func row(basicWidth: CGFloat) -> sg_slider_metrics { sg_slider_row(basicWidth) }
    package static let uniformSize = sg_slider_uniform_size()
    package static let shader: Data = {
        var length = 0
        guard let bytes = sg_slider_shader(&length) else { return Data() }
        return Data(bytes: bytes, count: length)
    }()

    package func uniforms(_ value: Double, width: Double, height: Double,
                          highlighted: Bool, stops: [SIMD4<Float>]) -> Data? {
        var data = Data(count: Self.uniformSize)
        let status = data.withUnsafeMutableBytes { output in
            stops.withUnsafeBytes { input in
                sg_slider_uniforms(scale, value, width, height, highlighted ? 1 : 0,
                                   input.bindMemory(to: Float.self).baseAddress, stops.count,
                                   output.bindMemory(to: UInt8.self).baseAddress, output.count)
            }
        }
        return status == 0 ? data : nil
    }

    package init(_ range: ClosedRange<Double>, digits: Int, neutral: Double = 0) {
        scale = sg_slider_scale(lower: range.lowerBound, upper: range.upperBound,
                                neutral: neutral, digits: UInt32(digits))
    }

    package func parse(_ text: String) -> Double? {
        let number = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        guard let value = Double(number), value.isFinite else { return nil }
        return rounded(value)
    }

    private func adjust(_ value: Double, _ direction: Int32, coarse: Bool = false, fine: Bool = false) -> Double {
        var result = 0.0
        let status = sg_slider_value(scale, value, direction, coarse ? 1 : 0, fine ? 1 : 0, &result)
        precondition(status == 0, "Invalid slider configuration")
        return result
    }

    package func rounded(_ value: Double) -> Double { adjust(value, 0) }
    package var neutral: Double { adjust(0, Int32(SG_SLIDER_RESET)) }

    package func stepped(_ value: Double, direction: Int, coarse: Bool = false, fine: Bool = false) -> Double {
        adjust(value, Int32(direction), coarse: coarse, fine: fine)
    }

    package struct Drag {
        fileprivate var state = sg_slider_drag()
        package var active: Bool { state.active != 0 }
        package init() {}

        package enum Action { case idle, commit, edit }
        package mutating func end(scrub: Bool) -> Action {
            var action: UInt32 = 0
            let status = sg_slider_end(&state, scrub ? 1 : 0, &action)
            precondition(status == 0, "Invalid slider gesture")
            switch Int(action) {
            case SG_SLIDER_COMMIT: return .commit
            case SG_SLIDER_EDIT: return .edit
            default: return .idle
            }
        }
    }

    /// The numeric field has no rail width.
    package func update(_ drag: inout Drag, value: Double, startX: Double, x: Double,
                        width: Double? = nil, fine: Bool = false) -> Double? {
        guard sg_slider_update(scale, &drag.state, value, startX, x, width ?? 0, width == nil ? 1 : 0,
                               fine ? 1 : 0) == 0, drag.state.write_value != 0 else { return nil }
        return drag.state.value
    }

    package func layout(_ value: Double, width: Double) -> sg_slider_geometry {
        var layout = sg_slider_geometry()
        let status = sg_slider_layout(scale, value, width, &layout)
        precondition(status == 0, "Invalid slider layout")
        return layout
    }

    package func tick(_ index: Int, width: Double) -> sg_slider_mark {
        var tick = sg_slider_mark()
        let status = sg_slider_tick(width, UInt32(index), &tick)
        precondition(status == 0, "Invalid slider tick")
        return tick
    }
}
