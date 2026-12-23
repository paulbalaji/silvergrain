import SwiftUI
import Grain

struct DetailPanel: View {
    @Binding var value: FinishingEdits

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Sharpening").foregroundStyle(.secondary).padding(.bottom, 3)
            DevelopSlider("Amount", value: $value.sharpen, range: 0...150)
            DevelopSlider("Radius", value: $value.radius, range: 0.5...3, neutral: 1, digits: 1)
                .available(when: value.sharpen > 0)
            DevelopSlider("Detail", value: $value.detail, range: 0...100, neutral: 25)
                .available(when: value.sharpen > 0)
            DevelopSlider("Masking", value: $value.masking, range: 0...100)
                .available(when: value.sharpen > 0)
            Divider().padding(.vertical, 5)
            Text("Manual Noise Reduction").foregroundStyle(.secondary).padding(.bottom, 3)
            DevelopSlider("Luminance", value: $value.luminance, range: 0...100)
            DevelopSlider("Detail", value: $value.lumaDetail, range: 0...100, neutral: 50)
                .available(when: value.luminance > 0)
            DevelopSlider("Contrast", value: $value.lumaContrast, range: 0...100)
                .available(when: value.luminance > 0)
            Divider().padding(.vertical, 5)
            DevelopSlider("Color", value: $value.chroma, range: 0...100)
            DevelopSlider("Detail", value: $value.chromaDetail, range: 0...100, neutral: 50)
                .available(when: value.chroma > 0)
            DevelopSlider("Smoothness", value: $value.smoothness, range: 0...100, neutral: 50)
                .available(when: value.chroma > 0)
        }
    }
}

struct LensPanel: View {
    @Binding var value: FinishingEdits

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Manual Corrections").foregroundStyle(.secondary).padding(.bottom, 3)
            DevelopSlider("Distortion", value: $value.distortion)
            DevelopSlider("Vignetting", value: $value.lensAmount)
            DevelopSlider("Midpoint", value: $value.lensMidpoint, range: 0...100, neutral: 50)
                .available(when: value.lensAmount != 0)
        }
    }
}

struct TransformPanel: View {
    @Binding var value: FinishingEdits

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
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
        VStack(alignment: .leading, spacing: 3) {
            Text("Post-Crop Vignetting").foregroundStyle(.secondary).padding(.bottom, 3)
            DevelopSlider("Amount", value: $value.amount)
            DevelopSlider("Midpoint", value: $value.midpoint, range: 0...100, neutral: 50)
                .available(when: value.amount != 0)
            DevelopSlider("Roundness", value: $value.roundness)
                .available(when: value.amount != 0)
            DevelopSlider("Feather", value: $value.feather, range: 0...100, neutral: 50)
                .available(when: value.amount != 0)
            DevelopSlider("Highlights", value: $value.highlights, range: 0...100)
                .available(when: value.amount < 0)
            Divider().padding(.vertical, 5)
            Text("Grain").foregroundStyle(.secondary).padding(.bottom, 3)
            DevelopSlider("Amount", value: $value.grain, range: 0...100)
            DevelopSlider("Size", value: $value.size, range: 0...100, neutral: 25)
                .available(when: value.grain > 0)
            DevelopSlider("Roughness", value: $value.roughness, range: 0...100, neutral: 50)
                .available(when: value.grain > 0)
        }
    }
}

private extension View {
    func available(when enabled: Bool) -> some View {
        disabled(!enabled).opacity(enabled ? 1 : 0.45)
    }
}
