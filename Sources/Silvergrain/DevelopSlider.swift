import Grain
import SwiftUI

private struct FinishEditKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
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
    private let neutral: Double
    private let colors: [Color]
    private let compact: Bool
    @Environment(\.finishEdit) private var finishEdit
    @Environment(\.targetAdjustment) private var targetAdjustment
    @Environment(\.activeAdjustment) private var activeAdjustment
    @ViewState private var drag: SliderScale.Drag?
    @ViewState private var changed = false
    @ViewState private var editing = false
    @ViewState private var hovering = false
    @FocusState private var focused: Bool

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
         neutral: Double = 0, digits: Int = 0, colors: [Color] = [], compact: Bool = false) {
        self.title = title
        _value = value
        self.scale = SliderScale(range, digits: digits)
        self.neutral = neutral
        self.colors = colors
        self.compact = compact
    }

    private var label: String {
        let amount = scale.rounded(value)
        let sign = scale.range.lowerBound < 0 && amount > 0 ? "+" : ""
        return sign + String(format: "%.*f", scale.digits, amount)
    }

    private func commit(_ amount: Double) {
        guard value != amount else { return }
        value = amount
        finishEdit()
    }

    private func reset() {
        focused = true
        commit(neutral)
    }

    private func step(_ direction: Int, coarse: Bool = false, fine: Bool = false) {
        commit(scale.stepped(value, direction: direction, coarse: coarse, fine: fine))
    }

    var body: some View {
        HStack(spacing: 7) {
            if !compact {
                let active = activeAdjustment == title
                Text(title)
                    .fontWeight(active ? .semibold : .regular)
                    .foregroundStyle(active ? Color.white : Color(white: 0.78))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.65), radius: 0.6, y: 1)
                    .frame(width: 60, height: 20, alignment: .trailing).contentShape(Rectangle())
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
                let span = max(1, geo.size.width - 12)
                let x = 6 + span * scale.fraction(value)
                ZStack(alignment: .leading) {
                    track(span: span)
                    SliderThumb()
                        .fill(LinearGradient(colors: [Color(white: 0.84), Color(white: 0.58), Color(white: 0.34)],
                                             startPoint: .top, endPoint: .bottom))
                        .brightness(drag != nil || hovering ? 0.12 : 0)
                        .overlay(SliderThumb().stroke(.black, lineWidth: 1))
                        .shadow(color: .black.opacity(0.55), radius: 1, y: 1)
                        .frame(width: 10, height: 10).offset(x: x - 5)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(slide(span: span))
                .simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
                .onHover { hovering = $0 }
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
                    } else {
                        Text(label).monospacedDigit()
                            .foregroundStyle(scale.rounded(value) == neutral ? Color(white: 0.7) : .white)
                            .shadow(color: .black.opacity(0.75), radius: 0.6, y: 1)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .contentShape(Rectangle()).gesture(slide(span: nil))
                            .help("Click to type a value or drag to adjust. Hold Shift for fine control.")
                    }
                }.frame(width: 40, height: 18)
            }
        }
        .font(.system(size: 11.5)).frame(height: compact ? 16 : 20)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
            guard !editing else { return .ignored }
            step(key.key == .upArrow ? 1 : -1, coarse: key.modifiers.contains(.shift),
                 fine: key.modifiers.contains(.option))
            return .handled
        }
    }

    private func track(span: Double) -> some View {
        let stops = colors.isEmpty ? [Color(white: 0.17), Color(white: 0.33), Color(white: 0.59)] : colors
        return Capsule().fill(.black.opacity(0.62)).frame(height: 4)
            .overlay {
                Capsule().fill(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
                    .opacity(colors.isEmpty ? 1 : 0.72).padding(0.9)
            }
            .shadow(color: .white.opacity(0.13), radius: 0, y: 0.5)
            .overlay(alignment: .leading) {
                ForEach(0..<11, id: \.self) { i in
                    Rectangle().fill(.black.opacity(0.42)).frame(width: 0.8, height: i % 5 == 0 ? 3 : 2)
                        .offset(x: 5.6 + span * Double(i) / 10, y: -4)
                }
            }
    }

    private func slide(span: Double?) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { event in
            let inset = span == nil ? 0.0 : 6.0
            if drag == nil {
                // A numeric click opens the editor. Only turn it into a scrub after motion.
                if span == nil && abs(event.translation.width) < 2 { return }
                focused = true
                drag = scale.start(value, x: event.startLocation.x - inset, width: span)
            }
            guard var state = drag else { return }
            let next = scale.move(&state, x: event.location.x - inset, fine: NSEvent.modifierFlags.contains(.shift))
            drag = state
            if next != scale.rounded(value) {
                value = next
                changed = true
            }
        }.onEnded { _ in
            if drag != nil {
                drag = nil
                if changed {
                    changed = false
                    finishEdit()
                }
            } else if span == nil {
                focused = true
                editing = true
            }
        }
    }
}

private struct SliderThumb: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - 0.6, y: rect.midY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - 3, y: rect.maxY),
                              control: CGPoint(x: rect.maxX + 1, y: rect.maxY - 1))
            path.addLine(to: CGPoint(x: rect.minX + 3, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX + 0.6, y: rect.midY),
                              control: CGPoint(x: rect.minX - 1, y: rect.maxY - 1))
            path.closeSubpath()
        }
    }
}

/// AppKit provides explicit select-all on first activation on macOS 14.
private struct SliderEntry: NSViewRepresentable {
    let label: String
    let scale: SliderScale
    let end: (Double?) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: label)
        field.delegate = context.coordinator
        field.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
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
