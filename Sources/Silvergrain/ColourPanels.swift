import Grain
import SwiftUI

private extension Binding where Value == [String: ColourControl] {
    func channel(_ name: String) -> Binding<ColourControl> {
        Binding<ColourControl>(
            get: { wrappedValue[name] ?? .init() },
            set: { wrappedValue[name] = $0 == ColourControl() ? nil : $0 }
        )
    }
}

private func swatch(_ degrees: Double, saturation: Double = 0.82, brightness: Double = 0.78) -> Color {
    Color(hue: (degrees + 360).truncatingRemainder(dividingBy: 360) / 360,
          saturation: saturation, brightness: brightness)
}

struct MixerPanel: View {
    @Binding var value: ColourEdits
    @ViewState private var tab = "Hue"
    private let sections = ["Hue", "Saturation", "Luminance"]

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                ForEach(sections + ["All"], id: \.self) { name in
                    if name != "Hue" { Divider().frame(height: 11) }
                    Button(name) { tab = name }
                        .foregroundStyle(tab == name ? Color.primary : .secondary)
                }
            }.buttonStyle(.plain).padding(.vertical, 4)
            ForEach(sections, id: \.self) { section in
                if tab == section || tab == "All" {
                    Text(section).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(ColourEdits.names.indices, id: \.self) { index in
                        let name = ColourEdits.names[index]
                        let hue = ColourEdits.hues[index]
                        let band = $value.mixer.channel(name)
                        switch section {
                        case "Hue":
                            DevelopSlider(name, value: band.hue, colors: [swatch(hue - 32), swatch(hue + 32)])
                        case "Saturation":
                            DevelopSlider(name, value: band.saturation, colors: [.gray, swatch(hue)])
                        default:
                            DevelopSlider(name, value: band.luminance, colors: [
                                swatch(hue, brightness: 0.22), swatch(hue), swatch(hue, saturation: 0.24, brightness: 1)
                            ])
                        }
                    }
                }
            }
        }
    }
}

struct CalibrationPanel: View {
    @Binding var value: ColourEdits

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shadows").foregroundStyle(.secondary)
            DevelopSlider("Tint", value: $value.shadowTint, colors: [swatch(120), swatch(300)])
            ForEach(ColourEdits.primaryNames.indices, id: \.self) { index in
                let name = ColourEdits.primaryNames[index]
                let primary = $value.primaries.channel(name)
                let hue = Double(index * 120)
                Text("\(name) Primary").foregroundStyle(.secondary).padding(.top, 3)
                DevelopSlider("Hue", value: primary.hue, colors: [swatch(hue - 40), swatch(hue + 40)])
                DevelopSlider("Saturation", value: primary.saturation, colors: [.gray, swatch(hue)])
            }
        }
    }
}

struct GradingPanel: View {
    @Binding var value: ColourEdits
    @ViewState private var selected = "Three-way"

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Text("Adjust").foregroundStyle(.secondary)
                tab("Three-way", "circle.grid.2x2")
                Divider().frame(height: 13)
                tab("Shadows", "circle")
                tab("Midtones", "circle.lefthalf.filled")
                tab("Highlights", "circle.fill")
                Divider().frame(height: 13)
                tab("Global", "circle.dotted")
            }.buttonStyle(.plain).padding(.vertical, 3)
            if selected == "Three-way" {
                wheel("Midtones", size: 90)
                HStack(spacing: 0) {
                    wheel("Shadows", size: 90).frame(maxWidth: .infinity)
                    wheel("Highlights", size: 90).frame(maxWidth: .infinity)
                }
            } else {
                let band = $value.grading.channel(selected)
                wheel(selected, size: 156)
                DevelopSlider("Hue", value: band.hue, range: 0...360,
                              colors: stride(from: 0.0, through: 360, by: 60).map { swatch($0) })
                DevelopSlider("Saturation", value: band.saturation, range: 0...100,
                              colors: [.gray, swatch(band.wrappedValue.hue)])
                DevelopSlider("Luminance", value: band.luminance)
            }
            if selected != "Global" {
                Divider()
                DevelopSlider("Blending", value: $value.blending, range: 0...100, neutral: 50)
                DevelopSlider("Balance", value: $value.balance)
            }
        }
    }

    private func tab(_ name: String, _ image: String) -> some View {
        Button { selected = name } label: {
            Image(systemName: image).font(.system(size: 15)).frame(width: 16)
                .foregroundStyle(selected == name ? Color.primary : .secondary)
        }.accessibilityLabel(name).help(name)
    }

    private func wheel(_ name: String, size: CGFloat) -> some View {
        GradeWheel(label: name, size: size, control: $value.grading.channel(name))
    }
}

private struct GradeWheel: View {
    let label: String
    let size: CGFloat
    @Binding var control: ColourControl
    @Environment(\.finishEdit) private var finishEdit

    private var radius: Double { size * 0.5 }
    private var radians: Double { control.hue * .pi / 180 }
    private var colours: [Color] {
        stride(from: 360.0, through: 0, by: -30).map { swatch($0, saturation: 0.96, brightness: 0.55) }
    }

    var body: some View {
        VStack(spacing: 7) {
            Text(label).foregroundStyle(.secondary)
            ZStack {
                Circle().fill(AngularGradient(colors: colours, center: .center))
                Circle().fill(RadialGradient(colors: [.gray, .clear], center: .center, startRadius: 0, endRadius: radius))
                Circle().stroke(Color.black.opacity(0.6), lineWidth: 2)
                    .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 0.8).padding(1))
                    .frame(width: 12, height: 12)
                    .offset(x: cos(radians) * radius * control.saturation / 100,
                            y: -sin(radians) * radius * control.saturation / 100)
                Circle().fill(swatch(control.hue, saturation: control.saturation > 0 ? 0.9 : 0, brightness: 0.6))
                    .frame(width: 8, height: 8)
                    .offset(x: cos(radians) * (radius + 8), y: -sin(radians) * (radius + 8))
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let x = drag.location.x - radius
                let y = radius - drag.location.y
                var updated = control
                updated.saturation = min(100, hypot(x, y) / radius * 100).rounded()
                updated.hue = (atan2(y, x) * 180 / .pi + 360).rounded().truncatingRemainder(dividingBy: 360)
                control = updated
            }.onEnded { _ in finishEdit() })
            .simultaneousGesture(TapGesture(count: 2).onEnded { control = ColourControl(); finishEdit() })
            .help("\(label) · Hue \(Int(control.hue))° · Saturation \(Int(control.saturation)) · Double-click to reset")
            .padding(.vertical, 8)
            if size < 120 {
                Slider(value: $control.luminance, in: -100...100, onEditingChanged: { if !$0 { finishEdit() } })
                    .tint(.gray).controlSize(.mini).frame(width: size)
                    .accessibilityLabel("\(label) luminance")
                    .help("Luminance \(Int(control.luminance))")
            }
        }
    }
}
