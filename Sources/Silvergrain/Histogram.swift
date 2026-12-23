import SwiftUI
import Grain
import GrainZig

struct Histogram: View {
    let viewer: Imaging
    let photo: Photo
    @ViewState private var digest = ""
    @ViewState private var bins = [UInt32]()
    @ViewState private var failed = false

    var body: some View {
        Canvas { context, size in
            for part in 1...3 {
                let x = size.width * CGFloat(part) / 4
                context.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: size.height)), with: .color(.white.opacity(0.19)))
            }
            guard digest == photo.digest, let peak = bins.max(), peak > 0 else { return }
            context.blendMode = .plusLighter
            for (channel, colour) in [Color.red, .green, .blue].enumerated() {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for index in 0..<256 {
                    let count = bins[channel * 256 + index]
                    let level = sqrt(CGFloat(count) / CGFloat(peak))
                    path.addLine(to: CGPoint(x: size.width * CGFloat(index) / 255, y: size.height * (1 - 0.95 * level)))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                context.fill(path, with: .color(colour.opacity(0.55)))
            }
        }
        .background(Color(white: 0.075))
        .overlay { if failed { Text("Preview unavailable").foregroundStyle(.secondary) } }
        .accessibilityLabel("RGB histogram of current preview")
        .help("sRGB preview · square-root scale")
        .task(id: HistogramKey(digest: photo.digest, edits: photo.edits)) {
            failed = false
            do {
                // Let the image itself render first during fast scrubbing or culling.
                try await Task.sleep(for: .milliseconds(80))
                let result = try await HistogramCache.shared.channels(for: photo, viewer: viewer)
                try Task.checkCancellation()
                bins = result
                digest = photo.digest
            } catch {
                if !Task.isCancelled { failed = true; bins = [] }
            }
        }
    }
}

private struct HistogramKey: Hashable {
    let digest: String
    let edits: Edits
}

private actor HistogramCache {
    static let shared = HistogramCache()
    private var entries = [HistogramKey: [UInt32]]()

    func channels(for photo: Photo, viewer: Imaging) async throws -> [UInt32] {
        let key = HistogramKey(digest: photo.digest, edits: photo.edits)
        if let cached = entries[key] { return cached }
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
        let bins = try [UInt32](unsafeUninitializedCapacity: 3 * 256) { output, initialized in
            let status = withExtendedLifetime(context) {
                sg_histogram(bytes, width * height * 4, output.baseAddress, output.count)
            }
            guard status == 0 else { throw Failure("Could not build the histogram.") }
            initialized = output.count
        }
        if entries.count >= 64, let victim = entries.keys.first { entries.removeValue(forKey: victim) }
        entries[key] = bins
        return bins
    }
}
