import Grain
import Metal
import StudioMetal
import SwiftUI

private struct BasicWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct FinishEditKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    var basicWidth: CGFloat {
        get { self[BasicWidthKey.self] }
        set { self[BasicWidthKey.self] = newValue }
    }

    var finishEdit: @MainActor () -> Void {
        get { self[FinishEditKey.self] }
        set { self[FinishEditKey.self] = newValue }
    }
}

struct DevelopRail: View {
    private let slider: DevelopSlider

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
         neutral: Double = 0, digits: Int = 0, colors: [Color] = []) {
        slider = DevelopSlider(title, value: value, range: range, neutral: neutral,
                               digits: digits, colors: colors, compact: true)
    }

    var body: some View { slider }
}

struct DevelopSlider: View {
    private let title: String
    @Binding private var value: Double
    private let scale: SliderScale
    private let colors: [Color]
    private let compact: Bool
    private let resetWhenNeutral: Bool
    @Environment(\.self) private var environment
    @Environment(\.finishEdit) private var finishEdit
    @Environment(\.targetAdjustment) private var targetAdjustment
    @Environment(\.activeAdjustment) private var activeAdjustment
    @Environment(\.basicWidth) private var basicWidth
    @ViewState private var drag = SliderScale.Drag()
    @GestureState private var pressed = false
    @ViewState private var editing = false
    @ViewState private var hovering = false
    @ViewState private var rendered: (RailRequest, CGImage)?
    @FocusState private var focused: Bool

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
         neutral: Double = 0, digits: Int = 0, colors: [Color] = [], compact: Bool = false,
         resetWhenNeutral: Bool = false) {
        self.title = title
        _value = value
        self.scale = SliderScale(range, digits: digits, neutral: neutral)
        self.colors = colors
        self.compact = compact
        self.resetWhenNeutral = resetWhenNeutral
    }

    private var label: String {
        let amount = scale.rounded(value)
        let sign = scale.range.lowerBound < 0 && amount > 0 ? "+" : ""
        return sign + String(format: "%.*f", scale.digits, amount)
    }

    // Keep the editable field ungrouped so decimal input stays unambiguous.
    private var readout: String {
        guard basicWidth > 0 else { return label }
        let amount = scale.rounded(value)
        if scale.range.lowerBound >= 1000 { return amount.formatted() }
        guard amount != 0 else { return label }
        return (amount < 0 ? "− " : "+ ") + String(format: "%.*f", scale.digits, abs(amount))
    }

    private func commit(_ amount: Double) {
        guard value != amount else { return }
        value = amount
        finishEdit()
    }

    private func reset() {
        focused = true
        if resetValue() { finishEdit() }
    }

    func resetValue() -> Bool {
        guard value != scale.neutral || resetWhenNeutral else { return false }
        value = scale.neutral
        return true
    }

    private func step(_ direction: Int, coarse: Bool = false, fine: Bool = false) {
        commit(scale.stepped(value, direction: direction, coarse: coarse, fine: fine))
    }

    var body: some View {
        let row = SliderScale.row(basicWidth: basicWidth)
        HStack(spacing: row.gap) {
            if !compact {
                let active = activeAdjustment == title
                // Long names use the panel margin, so the rail keeps its length and the text its size.
                ViewThatFits(in: .horizontal) {
                    Text(title)
                    Text(title).tracking(-0.5)
                }
                .fontWeight(active ? .medium : .regular)
                .foregroundStyle(active ? Color.white : Color(white: 0.8))
                .lineLimit(1)
                .frame(width: row.label_width + 8, height: row.label_height, alignment: .trailing).contentShape(Rectangle())
                .padding(.leading, -8)
                .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { gesture in
                    focused = true
                    switch gesture {
                    case .first: reset()
                    case .second: targetAdjustment(title, $value, scale.range, scale.digits)
                    }
                })
                .help("Click to target \(title) for + and −. Double-click to reset.")
            }
            GeometryReader { geo in
                ZStack {
                    rail(geo.size).allowsHitTesting(false)
                    Color.clear
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(slide(width: geo.size.width))
                .simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
                .onHover { hovering = $0 }
                .pointer(.resizeLeftRight, dragging: pressed ? .resizeLeftRight : nil)
                .accessibilityElement().accessibilityLabel(title).accessibilityValue(label)
                .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
            }
            if !compact {
                Group {
                    if editing {
                        SliderEntry(label: label, scale: scale) { amount in
                            editing = false
                            if let amount { commit(amount) }
                        }
                        .pointer(.iBeam)
                    } else {
                        Text(readout).monospacedDigit()
                            .fixedSize()
                            .foregroundStyle(scale.rounded(value) == scale.neutral ? Color(white: 0.78) : .white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .contentShape(Rectangle()).gesture(slide(width: nil))
                            .pointer(.resizeLeftRight, dragging: pressed ? .resizeLeftRight : nil)
                            .help("Click to type a value or drag to adjust. Hold Shift for fine control.")
                    }
                }.frame(width: row.field_width, height: row.field_height)
            }
        }
        .padding(.trailing, row.trailing)
        .font(.system(size: 12)).frame(height: compact ? row.rail_height : row.label_height)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
            guard !editing else { return .ignored }
            step(key.key == .upArrow ? 1 : -1, coarse: key.modifiers.contains(.shift),
                 fine: key.modifiers.contains(.option))
            return .handled
        }
    }

    private struct RailRequest: Equatable {
        let size: CGSize
        let displayScale: CGFloat
        let scheme: ColorScheme
        let contrast: ColorSchemeContrast
        let range: ClosedRange<Double>
        let value: Double
        let highlighted: Bool
        let colors: [Color]
    }

    private func rail(_ size: CGSize) -> some View {
        let request = RailRequest(size: size, displayScale: environment.displayScale,
                                  scheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
                                  range: scale.range, value: value, highlighted: drag.active || hovering, colors: colors)
        return Group {
            if let rendered, rendered.0 == request {
                Image(decorative: rendered.1, scale: request.displayScale)
                    .resizable().interpolation(.none)
            } else {
                fallbackRail(width: size.width)
            }
        }
        .frame(width: size.width, height: size.height)
        .task(id: request) {
            guard !Task.isCancelled, SliderSurface.ready, rendered?.0 != request,
                  let parameters = scale.uniforms(
                    request.value, width: size.width, height: size.height, highlighted: request.highlighted,
                    stops: request.colors.map { color in
                        let c = color.resolve(in: environment)
                        return SIMD4(c.red, c.green, c.blue, c.opacity)
                    }
                  ) else { return }
            let width = UInt(ceil(size.width * request.displayScale))
            let height = UInt(ceil(size.height * request.displayScale))
            guard let data = await SGSliderRenderer.render(parameters, width: width, height: height),
                  !Task.isCancelled,
                  let image = SliderSurface.image(data, width: Int(width), height: Int(height)) else { return }
            rendered = (request, image)
        }
    }

    private func fallbackRail(width: Double) -> some View {
        let layout = scale.layout(value, width: width)
        let thumb = Path { path in
            path.move(to: CGPoint(x: layout.tip.x, y: layout.tip.y))
            path.addLine(to: CGPoint(x: layout.right_shoulder.x, y: layout.right_shoulder.y))
            path.addQuadCurve(to: CGPoint(x: layout.right_base.x, y: layout.right_base.y),
                              control: CGPoint(x: layout.right_control.x, y: layout.right_control.y))
            path.addLine(to: CGPoint(x: layout.left_base.x, y: layout.left_base.y))
            path.addQuadCurve(to: CGPoint(x: layout.left_shoulder.x, y: layout.left_shoulder.y),
                              control: CGPoint(x: layout.left_control.x, y: layout.left_control.y))
            path.closeSubpath()
        }
        return ZStack(alignment: .leading) {
            track(width: width, height: layout.track_height, inset: layout.track_inset,
                  ticks: Int(layout.tick_count))
            thumb
                .fill(LinearGradient(colors: [Color(white: 0.84), Color(white: 0.58), Color(white: 0.34)],
                                     startPoint: .top, endPoint: .bottom))
                .brightness(drag.active || hovering ? 0.12 : 0)
                .overlay(thumb.stroke(.black, lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: 1, y: 1)
                .frame(width: layout.thumb_size, height: layout.thumb_size).offset(x: layout.thumb_x)
        }
    }

    private func track(width: Double, height: Double, inset: Double, ticks: Int) -> some View {
        let stops = colors.isEmpty ? [Color(white: 0.17), Color(white: 0.33), Color(white: 0.59)] : colors
        return Capsule().fill(.black.opacity(0.62)).frame(height: height)
            .overlay {
                Capsule().fill(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
                    .opacity(colors.isEmpty ? 1 : 0.72).padding(inset)
            }
            .shadow(color: .white.opacity(0.13), radius: 0, y: 0.5)
            .overlay(alignment: .leading) {
                ForEach(0..<ticks, id: \.self) { i in
                    let tick = scale.tick(i, width: width)
                    Rectangle().fill(.black.opacity(0.42)).frame(width: tick.width, height: tick.height)
                        .offset(x: tick.x, y: tick.y)
                }
            }
    }

    private func slide(width: Double?) -> some Gesture {
        DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true }.onChanged { event in
            if let next = scale.update(&drag, value: value, startX: event.startLocation.x,
                                       x: event.location.x, width: width, fine: NSEvent.modifierFlags.contains(.shift)) {
                value = next
            }
            if drag.active { focused = true }
        }.onEnded { _ in
            switch drag.end(scrub: width == nil) {
            case .commit: finishEdit()
            case .edit:
                focused = true
                editing = true
            case .idle: break
            }
        }
    }
}

@MainActor private enum SliderSurface {
    static let ready = SGSliderRenderer.prepare(shader: SliderScale.shader, uniformSize: UInt(SliderScale.uniformSize))
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func image(_ data: Data, width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: format), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Exercise the same pipeline as the live rail, without a visible window.
@MainActor func checkSliderMetal() throws -> Bool {
    guard MTLCreateSystemDefaultDevice() != nil else { return false }
    guard SliderSurface.ready else { throw Failure("Metal slider pipeline unavailable.") }
    let scale = SliderScale(-5...5, digits: 2)
    func render(_ value: Double, highlighted: Bool) throws -> Data {
        let stops: [SIMD4<Float>] = [[1, 0, 0, 1], [0, 0, 1, 1]]
        guard let parameters = scale.uniforms(value, width: 112, height: 20, highlighted: highlighted, stops: stops),
              let bytes = SGSliderRenderer.sample(parameters, width: 224, height: 40),
              bytes.count == 224 * 40 * 4,
              let image = SliderSurface.image(bytes, width: 224, height: 40),
              let displayed = image.dataProvider?.data else { throw Failure("Metal slider sample failed.") }
        return displayed as Data
    }
    let middle = try render(0, highlighted: false)
    let right = try render(5, highlighted: true)
    // BGRA, with points mapped to two pixels. Check transparency, a tick,
    // both ends of the gradient, and movement of the opaque silver thumb.
    func index(_ x: Int, _ y: Int) -> Int { (y * 2 * 224 + x * 2) * 4 }
    let left = index(10, 10), blue = index(100, 10), centre = index(56, 10), end = index(106, 10)
    guard middle[3] == 0, middle[index(6, 6) + 3] > 0,
          middle[left + 2] > middle[left], middle[blue] > middle[blue + 2],
          middle[centre + 3] == 255, middle[centre + 1] > 90,
          right[centre + 1] < 10, right[end + 1] > middle[centre + 1] else {
        throw Failure("Metal slider geometry or colour mismatch.")
    }
    return true
}

/// AppKit provides explicit select-all on first activation on macOS 14.
private struct SliderEntry: NSViewRepresentable {
    let label: String
    let scale: SliderScale
    let end: (Double?) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: label)
        field.delegate = context.coordinator
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        field.alignment = .right
        field.isBordered = false
        field.backgroundColor = .black.withAlphaComponent(0.4)
        field.focusRingType = .none
        DispatchQueue.main.async { field.selectText(nil) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let entry: SliderEntry
        private var cancelled = false
        init(_ entry: SliderEntry) { self.entry = entry }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            entry.end(cancelled ? nil : entry.scale.parse(field.stringValue))
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                cancelled = true
                control.window?.makeFirstResponder(nil)
                return true
            }
            guard let event = NSApp.currentEvent, event.type == .keyDown,
                  event.keyCode == 126 || event.keyCode == 125 else { return false }
            let value = entry.scale.parse(textView.string) ?? entry.scale.parse(entry.label) ?? 0
            let next = entry.scale.stepped(value, direction: event.keyCode == 126 ? 1 : -1,
                                           coarse: event.modifierFlags.contains(.shift),
                                           fine: event.modifierFlags.contains(.option))
            textView.string = String(format: "%.*f", entry.scale.digits, next)
            textView.selectAll(nil)
            return true
        }
    }
}
