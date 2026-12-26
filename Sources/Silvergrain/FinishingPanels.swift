import SwiftUI
import Grain

struct DetailPanel: View {
    @Environment(\.inspectorLayout) private var layout
    @Binding var value: FinishingEdits
    let lib: Library
    let photo: Photo
    @ViewState private var zoom = true
    @ViewState private var noise = true

    // A preset can explicitly disable RAW processing at the displayed default.
    // Writing zero again clears that override through the amount's setter.
    func amount(_ title: String, _ key: WritableKeyPath<FinishingEdits, Double>,
                maximum: Double = 100, colors: [Color] = []) -> DevelopSlider {
        var reset = value
        reset[keyPath: key] = 0
        return DevelopSlider(title, value: $value[dynamicMember: key], range: 0...maximum,
                             colors: colors, resetWhenNeutral: reset != value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { zoom.toggle() } label: {
                HStack {
                    Image(systemName: "scope")
                    Spacer()
                    DisclosureMark(open: zoom)
                }.frame(height: 20).contentShape(Rectangle())
            }.help("Show or hide detail preview")
            if zoom {
                Color(white: 0.13).aspectRatio(1, contentMode: .fit)
                    .overlay {
                        FrameView(engine: lib.viewer, photo: photo, edge: 2048, originalRevision: lib.revision(for: photo))
                            .frame(width: layout.detailMagnified, height: layout.detailMagnified)
                    }
                    .clipped().border(.black).padding(.horizontal, layout.detailInset).padding(.bottom, 10)
            }
            PanelRule()
            PanelTitle("Sharpening")
            VStack(spacing: 0) {
                amount("Amount", \.sharpen, maximum: 150,
                       colors: [.gray, .gray, Color(red: 0.6, green: 0.32, blue: 0.32)])
                DevelopSlider("Radius", value: $value.radius, range: 0.5...3, neutral: 1, digits: 1)
                    .available(when: value.sharpen > 0)
                DevelopSlider("Detail", value: $value.detail, range: 0...100, neutral: 25)
                    .available(when: value.sharpen > 0)
                DevelopSlider("Masking", value: $value.masking, range: 0...100)
                    .available(when: value.sharpen > 0)
            }.adjustmentGroup("Sharpening")
            PanelRule().padding(.top, 4)
            Button { noise.toggle() } label: {
                HStack {
                    Text("Manual Noise Reduction")
                    Spacer()
                    DisclosureMark(open: noise)
                }.frame(height: 28).contentShape(Rectangle())
            }
            if noise {
                VStack(spacing: 0) {
                    amount("Luminance", \.luminance)
                    DevelopSlider("Detail", value: $value.lumaDetail, range: 0...100, neutral: 50)
                        .available(when: value.luminance > 0)
                    DevelopSlider("Contrast", value: $value.lumaContrast, range: 0...100)
                        .available(when: value.luminance > 0)
                }.adjustmentGroup("Luminance Noise Reduction")
                PanelRule(soft: true).padding(.vertical, 4)
                VStack(spacing: 0) {
                    amount("Colour", \.chroma)
                    DevelopSlider("Detail", value: $value.chromaDetail, range: 0...100, neutral: 50)
                        .available(when: value.chroma > 0)
                    DevelopSlider("Smoothness", value: $value.smoothness, range: 0...100, neutral: 50)
                        .available(when: value.chroma > 0)
                }.adjustmentGroup("Colour Noise Reduction")
            }
        }
    }
}

struct LensPanel: View {
    @Binding var value: FinishingEdits
    @Binding var lens: Bool
    let photo: Photo
    @ViewState private var manual = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Button("Profile") { manual = false }.foregroundStyle(manual ? Color(white: 0.78) : .white)
                Divider().frame(height: 12)
                Button("Manual") { manual = true }.foregroundStyle(manual ? Color.white : Color(white: 0.78))
            }.frame(maxWidth: .infinity).frame(height: 24)
            PanelRule()
            if manual {
                PanelTitle("Distortion")
                DevelopSlider("Amount", value: $value.distortion).adjustmentGroup("Lens Distortion")
                PanelRule(soft: true).padding(.top, 5)
                PanelTitle("Vignetting")
                DevelopSlider("Amount", value: $value.lensAmount).adjustmentGroup("Lens Vignetting")
                DevelopSlider("Midpoint", value: $value.lensMidpoint, range: 0...100, neutral: 50)
                    .available(when: value.lensAmount != 0)
            } else {
                if photo.correctable {
                    Toggle("Enable Profile Corrections", isOn: $lens).padding(.vertical, 9)
                    PanelRule(soft: true)
                    PanelTitle("Lens Profile")
                    let lensName = photo.lens.isEmpty ? "Built-in" : photo.lens
                    Text(lensName).lineLimit(2).truncationMode(.middle).help(lensName)
                        .padding(.leading, 67).padding(.bottom, 7)
                } else {
                    Label("No lens profile to adjust", systemImage: "info.circle").padding(.vertical, 9)
                }
            }
        }
    }
}

struct TransformPanel: View {
    @Binding var value: FinishingEdits

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelTitle("Transform")
            DevelopSlider("Vertical", value: $value.vertical)
            DevelopSlider("Horizontal", value: $value.horizontal)
            DevelopSlider("Rotate", value: $value.rotation, range: -10...10, digits: 1)
            DevelopSlider("Aspect", value: $value.aspect)
            DevelopSlider("Scale", value: $value.scale, range: 50...150, neutral: 100)
            DevelopSlider("X Offset", value: $value.offsetX, digits: 1)
            DevelopSlider("Y Offset", value: $value.offsetY, digits: 1)
        }
    }
}

struct EffectsPanel: View {
    @Binding var value: FinishingEdits

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelTitle("Post-Crop Vignetting")
            VStack(spacing: 0) {
                DevelopSlider("Amount", value: $value.amount)
                DevelopSlider("Midpoint", value: $value.midpoint, range: 0...100, neutral: 50)
                    .available(when: value.amount != 0)
                DevelopSlider("Roundness", value: $value.roundness)
                    .available(when: value.amount != 0)
                DevelopSlider("Feather", value: $value.feather, range: 0...100, neutral: 50)
                    .available(when: value.amount != 0)
                DevelopSlider("Highlights", value: $value.highlights, range: 0...100)
                    .available(when: value.amount < 0)
            }.adjustmentGroup("Post-Crop Vignetting")
            PanelRule().padding(.top, 4)
            PanelTitle("Grain")
            VStack(spacing: 0) {
                DevelopSlider("Amount", value: $value.grain, range: 0...100)
                DevelopSlider("Size", value: $value.size, range: 0...100, neutral: 25)
                    .available(when: value.grain > 0)
                DevelopSlider("Roughness", value: $value.roughness, range: 0...100, neutral: 50)
                    .available(when: value.grain > 0)
            }.adjustmentGroup("Grain")
        }
    }
}

private extension View {
    func available(when enabled: Bool) -> some View {
        disabled(!enabled).opacity(enabled ? 1 : 0.45)
    }
}
