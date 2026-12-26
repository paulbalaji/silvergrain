import Grain
import SwiftUI

extension Binding where Value == [String: ColourControl] {
    func channel(_ name: String) -> Binding<ColourControl> {
        Binding<ColourControl>(
            get: { wrappedValue[name] ?? .init() },
            set: { wrappedValue[name] = $0 == ColourControl() ? nil : $0 }
        )
    }
}

extension Binding where Value == ColourEdits {
    func grayBand(_ name: String) -> Binding<Double> {
        Binding<Double>(
            get: { wrappedValue.grayMixer?[name] ?? 0 },
            set: { wrappedValue.setGrayMixer(name, value: $0) }
        )
    }
}

private func swatch(_ degrees: Double, saturation: Double = 0.82, brightness: Double = 0.78) -> Color {
    Color(hue: (degrees + 360).truncatingRemainder(dividingBy: 360) / 360,
          saturation: saturation, brightness: brightness)
}

struct MixerPanel: View {
    @Binding var value: ColourEdits
    let monochrome: Bool
    @ViewState private var tab = "Hue"
    private let sections = ["Hue", "Saturation", "Luminance"]

    var body: some View {
        if monochrome {
            VStack(spacing: 0) {
                ForEach(ColourEdits.names.indices, id: \.self) { index in
                    let name = ColourEdits.names[index]
                    DevelopSlider(name, value: $value.grayBand(name), colors: luminanceColors(ColourEdits.hues[index]))
                }
            }
        } else {
            hsl
        }
    }

    private func luminanceColors(_ hue: Double) -> [Color] {
        [swatch(hue, brightness: 0.22), swatch(hue), swatch(hue, saturation: 0.24, brightness: 1)]
    }

    private var hsl: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach(sections + ["All"], id: \.self) { name in
                    if name != "Hue" {
                        Spacer(minLength: 0)
                        Divider().frame(height: 11)
                        Spacer(minLength: 0)
                    }
                    Button(name) { tab = name }
                        .foregroundStyle(tab == name ? Color.white : Color(white: 0.75))
                }
            }.lineLimit(1).minimumScaleFactor(0.9).buttonStyle(.plain).frame(height: 27)
            PanelRule()
            ForEach(sections, id: \.self) { section in
                if tab == section || tab == "All" {
                    PanelTitle(section)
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
                            DevelopSlider(name, value: band.luminance, colors: luminanceColors(hue))
                        }
                    }.adjustmentGroup("Colour Mixer " + section)
                }
            }
        }
    }
}

struct CalibrationPanel: View {
    @Binding var value: ColourEdits

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelTitle("Shadows")
            DevelopSlider("Tint", value: $value.shadowTint, colors: [swatch(120), swatch(300)])
            ForEach(ColourEdits.primaryNames.indices, id: \.self) { index in
                let name = ColourEdits.primaryNames[index]
                let primary = $value.primaries.channel(name)
                let hue = Double(index * 120)
                PanelRule(soft: true).padding(.top, 4)
                PanelTitle("\(name) Primary")
                VStack(spacing: 0) {
                    DevelopSlider("Hue", value: primary.hue, colors: [swatch(hue - 40), swatch(hue + 40)])
                    DevelopSlider("Saturation", value: primary.saturation, colors: [.gray, swatch(hue)])
                }.adjustmentGroup(name + " Primary")
            }
        }
    }
}

struct GradingPanel: View {
    @Binding var value: ColourEdits
    @ViewState private var selected = "Three-way"
    @Environment(\.inspectorLayout) private var layout

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Text("Adjust").foregroundStyle(.secondary)
                tab("Three-way", "circle.grid.3x3.fill")
                Divider().frame(height: 13)
                tab("Shadows", "circle")
                tab("Midtones", "circle.inset.filled")
                tab("Highlights", "circle.fill")
                Divider().frame(height: 13)
                tab("Global", "circle.lefthalf.filled")
            }.buttonStyle(.plain).padding(.vertical, 3).frame(maxWidth: .infinity)
            if selected == "Three-way" {
                wheel("Midtones")
                HStack(spacing: 0) {
                    wheel("Shadows").frame(maxWidth: .infinity)
                    wheel("Highlights").frame(maxWidth: .infinity)
                }
            } else {
                let band = $value.grading.channel(selected)
                wheel(selected, single: true)
                VStack(spacing: 0) {
                    DevelopSlider("Hue", value: band.hue, range: 0...360,
                                  colors: stride(from: 0.0, through: 360, by: 60).map { swatch($0) })
                    DevelopSlider("Saturation", value: band.saturation, range: 0...100,
                                  colors: [.gray, swatch(band.wrappedValue.hue)])
                    DevelopSlider("Luminance", value: band.luminance)
                }.adjustmentGroup("Colour Grading " + selected)
            }
            if selected != "Global" {
                PanelRule()
                VStack(spacing: 0) {
                    DevelopSlider("Blending", value: $value.blending, range: 0...100, neutral: 50)
                    DevelopSlider("Balance", value: $value.balance)
                }.padding(.vertical, 4)
            }
        }
    }

    private func tab(_ name: String, _ image: String) -> some View {
        Button { selected = name } label: {
            Group {
                if name == "Three-way" {
                    VStack(spacing: 1) {
                        Circle().stroke(lineWidth: 1.8).frame(width: 5, height: 5)
                        HStack(spacing: 2) {
                            ForEach(0..<2, id: \.self) { _ in Circle().stroke(lineWidth: 1.8).frame(width: 5, height: 5) }
                        }
                    }
                } else { Image(systemName: image).font(.system(size: 15)) }
            }.frame(width: 16, height: 16)
                .foregroundStyle(selected == name ? Color.white : Color(white: 0.7))
        }.accessibilityLabel(name).help(name)
    }

    private func wheel(_ name: String, single: Bool = false) -> some View {
        GradeWheel(label: name, size: single ? layout.singleWheel : layout.wheel, showRail: !single,
                   control: $value.grading.channel(name))
    }
}

private struct GradeWheel: View {
    let label: String
    let size: CGFloat
    let showRail: Bool
    @Binding var control: ColourControl
    @Environment(\.finishEdit) private var finishEdit
    @GestureState private var pressed = false

    private var radius: Double { size * 0.5 }
    private var radians: Double { control.hue * .pi / 180 }
    private var colours: [Color] {
        stride(from: 360.0, through: 0, by: -30).map { swatch($0, saturation: 0.96, brightness: 0.55) }
    }

    var body: some View {
        VStack(spacing: 7) {
            Text(label).foregroundStyle(Color(white: 0.76)).shadow(color: .black, radius: 1, y: 1)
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
            .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true }.onChanged { drag in
                let x = drag.location.x - radius
                let y = radius - drag.location.y
                var updated = control
                updated.saturation = min(100, hypot(x, y) / radius * 100).rounded()
                updated.hue = (atan2(y, x) * 180 / .pi + 360).rounded().truncatingRemainder(dividingBy: 360)
                control = updated
            }.onEnded { _ in finishEdit() })
            .simultaneousGesture(TapGesture(count: 2).onEnded { control = ColourControl(); finishEdit() })
            .pointer(.crosshair, dragging: pressed ? .closedHand : nil, round: true)
            .help("\(label) · Hue \(Int(control.hue))° · Saturation \(Int(control.saturation)) · Double-click to reset")
            .padding(.vertical, 8)
            if showRail {
                DevelopRail("Luminance", value: $control.luminance, range: -100...100)
                    .adjustmentGroup("Colour Grading " + label)
                    .frame(width: size)
                    .accessibilityLabel("\(label) luminance")
                    .help("Luminance \(Int(control.luminance))")
            }
        }
    }
}
