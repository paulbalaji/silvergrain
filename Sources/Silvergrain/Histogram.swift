import SwiftUI
import Grain
import GrainZig

struct Histogram: View {
    let lib: Library
    let photo: Photo
    var curveBackground = false
    @ViewState private var plotted: (key: HistogramKey, plot: HistogramPlot)?
    @ViewState private var failed: HistogramKey?

    var body: some View {
        let key = HistogramKey(url: photo.url, originalRevision: photo.retryPreviewOnReconnect(edge: 512) ? lib.revision(for: photo) : 0,
                               digest: photo.digest, edits: photo.edits)
        let plot = plotted?.key.digest == key.digest ? plotted?.plot : nil
        #if TIMING
        let input = WindowTiming.input
        #endif
        Canvas { context, size in
            if !curveBackground {
                for part in 1...3 {
                    let x = size.width * CGFloat(part) / 4
                    context.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: size.height)), with: .color(.white.opacity(0.19)))
                }
            }
            guard let plot else { return }
            #if TIMING
            if !curveBackground { WindowTiming.drewHistogram() }
            #endif
            // Leave room inside the inspector border for distinct 0 and 255 bars.
            let inset: CGFloat = curveBackground ? 0 : 1
            let width = size.width - inset * 2
            let bar: CGFloat = curveBackground ? 1 : 2
            let height = size.height - inset
            func channelPath(_ channel: Int) -> Path {
                func y(_ index: Int) -> CGFloat {
                    height * (1 - 0.94 * CGFloat(plot.levels[channel * 256 + index]))
                }
                var path = Path()
                path.move(to: CGPoint(x: inset + bar, y: height))
                for index in 1...254 {
                    let x = inset + bar + (width - 2 * bar) * CGFloat(index - 1) / 253
                    path.addLine(to: CGPoint(x: x, y: y(index)))
                }
                path.addLine(to: CGPoint(x: size.width - inset - bar, y: height))
                path.closeSubpath()
                for end in [0, 255] {
                    let x = end == 0 ? inset : size.width - inset - bar
                    path.addRect(CGRect(x: x, y: y(end), width: bar, height: height - y(end)))
                }
                return path
            }

            // Explicit overlaps keep a neutral preview grey across display profiles.
            let red = channelPath(0), green = channelPath(1), blue = channelPath(2)
            context.fill(red, with: .color(Color(red: 0.68, green: 0.19, blue: 0.17)))
            context.fill(green, with: .color(Color(red: 0.19, green: 0.56, blue: 0.24)))
            context.fill(blue, with: .color(Color(red: 0.19, green: 0.31, blue: 0.70)))
            var inRed = context, inGreen = context
            inRed.clip(to: red)
            inGreen.clip(to: green)
            inRed.fill(green, with: .color(Color(red: 0.79, green: 0.68, blue: 0.27)))
            inRed.fill(blue, with: .color(Color(red: 0.69, green: 0.34, blue: 0.64)))
            inGreen.fill(blue, with: .color(Color(red: 0.21, green: 0.66, blue: 0.71)))
            inRed.clip(to: green)
            inRed.fill(blue, with: .color(Color(white: 0.78)))
        }
        .background(Color(white: 0.075))
        .overlay { if failed == key { Text("Preview unavailable").foregroundStyle(.secondary) } }
        .accessibilityLabel("RGB histogram of current preview")
        .accessibilityValue(plot?.summary ?? "")
        .help(plot?.summary ?? "sRGB preview")
        .task(id: key, priority: .utility) {
            failed = nil
            if plotted?.key == key { return }
            #if TIMING
            let requested = CACurrentMediaTime()
            defer { WindowTiming.waited(.histogram, requested, CACurrentMediaTime(), !Task.isCancelled) }
            #endif
            do {
                let result = try await HistogramCache.shared.channels(for: photo, key: key, viewer: lib.viewer, editing: plot != nil)
                try Task.checkCancellation()
                #if TIMING
                if !curveBackground { WindowTiming.plotted(photo: photo.id, input: input, requested: requested) }
                #endif
                plotted = (key, result)
            } catch {
                if !Task.isCancelled { failed = key; plotted = nil }
            }
        }
    }
}

private struct HistogramKey: Hashable {
    let url: URL
    let originalRevision: Int
    let digest: String
    let edits: Edits
}

private struct HistogramPlot: Sendable {
    let levels: [Float]
    let summary: String

    init(bins: [UInt32], pixels: Int) throws {
        var heights = [Float](repeating: 0, count: bins.count)
        guard sg_histogram_plot(bins, bins.count, &heights, bins.count) == 0 else {
            throw Failure("Could not scale the histogram.")
        }
        levels = heights
        func endpoint(_ index: Int) -> String {
            ["R", "G", "B"].enumerated().map { channel, name in
                let count = bins[channel * 256 + index]
                let percent = Double(count) * 100 / Double(pixels)
                let value = percent > 0 && percent < 0.01 ? "<0.01%" : String(format: "%.2f%%", percent)
                return name + " " + value
            }.joined(separator: "   ")
        }
        summary = "sRGB preview · smoothed square-root scale\n0     " + endpoint(0) + "\n255  " + endpoint(255)
    }
}

private actor HistogramCache {
    static let shared = HistogramCache()
    private var entries = [HistogramKey: HistogramPlot]()

    func channels(for photo: Photo, key: HistogramKey, viewer: Imaging, editing: Bool) async throws -> HistogramPlot {
        if let cached = entries[key] { return cached }
        // Coalesce scrubbing, but don't delay cached results or a new selection.
        if editing {
            try await Task.sleep(for: .milliseconds(80))
            if let cached = entries[key] { return cached }
        }
        let image = try await viewer.preview(photo, edge: 512)
        try Task.checkCancellation()
        let width = image.width, height = image.height
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let colourSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colourSpace, bitmapInfo: format),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw Failure("Could not read the preview.")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        try Task.checkCancellation()
        let bins = try [UInt32](unsafeUninitializedCapacity: 3 * 256) { output, initialized in
            let status = withExtendedLifetime(context) {
                sg_histogram(bytes, width * height * 4, output.baseAddress, output.count)
            }
            guard status == 0 else { throw Failure("Could not build the histogram.") }
            initialized = output.count
        }
        let plot = try HistogramPlot(bins: bins, pixels: width * height)
        // Imaging leaves offline approximations uncached. Their clipping can differ after reconnect.
        if viewer.cachedPreview(photo, edge: 512) === image {
            if entries.count >= 64, let victim = entries.keys.first { entries.removeValue(forKey: victim) }
            entries[key] = plot
        }
        return plot
    }
}
