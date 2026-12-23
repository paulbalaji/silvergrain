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

struct DevelopSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let neutral: Double
    let digits: Int
    let colors: [Color]
    @Environment(\.finishEdit) var finishEdit
    @ViewState private var editing = false
    @ViewState private var entry = ""
    @FocusState private var focused: Bool

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
         neutral: Double = 0, digits: Int = 0, colors: [Color] = []) {
        self.title = title
        _value = value
        self.range = range
        self.neutral = neutral
        self.digits = digits
        self.colors = colors
    }

    private var width: Double { range.upperBound - range.lowerBound }
    private var step: Double { pow(10, -Double(digits)) }
    private var label: String {
        let sign = range.lowerBound < 0 && value > 0 ? "+" : ""
        return sign + String(format: "%.*f", digits, value)
    }

    func set(_ amount: Double) {
        guard amount.isFinite else { return }
        value = min(range.upperBound, max(range.lowerBound, (amount / step).rounded() * step))
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(title).foregroundStyle(Color(white: 0.82)).frame(width: 79, alignment: .trailing)
                .lineLimit(1).minimumScaleFactor(0.78)
                .onTapGesture(count: 2) { value = neutral; finishEdit() }
            GeometryReader { geo in
                let span = max(1, geo.size.width - 10)
                let x = 5 + span * max(0, min(1, (value - range.lowerBound) / width))
                ZStack(alignment: .leading) {
                    Rectangle().fill(LinearGradient(colors: colors.isEmpty ? [Color(white: 0.12), Color(white: 0.58)] : colors,
                                                    startPoint: .leading, endPoint: .trailing))
                        .frame(height: 4).border(.black.opacity(0.65), width: 0.6).padding(.horizontal, 4)
                    ForEach(0..<11, id: \.self) { i in
                        Rectangle().fill(Color.black.opacity(0.5)).frame(width: 0.6, height: i == 5 ? 4 : 2)
                            .offset(x: 5 + span * Double(i) / 10, y: -5)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.75))
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(.black, lineWidth: 0.8))
                        .frame(width: 9, height: 9).rotationEffect(.degrees(45)).offset(x: x - 4.5)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    set(range.lowerBound + (event.location.x - 5) / span * width)
                }.onEnded { _ in finishEdit() })
                .accessibilityElement().accessibilityLabel(title).accessibilityValue(label)
                .accessibilityAdjustableAction { direction in
                    set(value + (direction == .increment ? step : -step))
                    finishEdit()
                }
            }
            if editing {
                TextField(title, text: $entry)
                    .focused($focused).textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .frame(width: 42).background(Color.black.opacity(0.4))
                    .onAppear { focused = true }
                    .onSubmit {
                        if let amount = Double(entry) { set(amount); finishEdit() }
                        editing = false
                    }.onExitCommand { editing = false }
                    .onChange(of: focused) { if !focused { editing = false } }
            } else {
                Text(label).monospacedDigit().foregroundStyle(value == neutral ? .secondary : .primary)
                    .frame(width: 42, alignment: .trailing).contentShape(Rectangle())
                    .onTapGesture { entry = label; editing = true }
            }
        }.font(.system(size: 11)).frame(height: 19)
        .help("Click the value to type. Double-click the label to reset.")
    }
}
