import CoreImage
import GrainZig

// Apply embedded optics to the upright, uncorrected
// Apple RAW frame. CI samples at pixel centres with the y axis pointing up.
final class EmbeddedWarp {
    private lazy var rectilinear = try? CIKernel.kernels(withMetalString: """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    using namespace coreimage;
    [[ stitchable ]] float4 radial(coreimage::sampler im, float4 geometry, float4 r, float4 g, float4 b, destination dest) {
        float2 p = dest.coord() - geometry.xy;
        float2 src = geometry.xy + float2(geometry.w, 0);
        float t = min(dot(p, p) * geometry.z, 1.0);
        float4 basis = float4(1, t, t*t, t*t*t);
        float red = im.sample(im.transform(src + p*dot(basis,r))).r;
        float green = im.sample(im.transform(src + p*dot(basis,g))).g;
        float blue = im.sample(im.transform(src + p*dot(basis,b))).b;
        return float4(red, green, blue, 1.0);
    }
    """).first

    func apply(_ filter: CIRAWFilter, url: URL, lens: Bool, edge: Int) -> CIImage? {
        let nikon: Bool
        switch (url.pathExtension.lowercased(), filter.nativeSize.width, filter.nativeSize.height) {
        case ("dng", 9520, 6336): nikon = false
        case ("nef", 6048, 4032): nikon = true
        default: return nil
        }
        guard lens || (!nikon && edge == 2048 && filter.orientation == .left) else { return nil }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        var v = [Double](repeating: 0, count: 17)
        let supported = data.withUnsafeBytes { bytes in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
            return nikon ? sg_zr_rectilinear(base, bytes.count, &v) : sg_q3_geometry(base, bytes.count, &v)
        }
        guard supported else { return nil }
        filter.isLensCorrectionEnabled = false
        guard !filter.isLensCorrectionEnabled, let frame = filter.outputImage else { return nil }
        let extent = frame.extent
        let width = v[0]
        let height = v[1]
        let scale = max(extent.width, extent.height) / max(width, height)
        guard scale > 0, abs(extent.width - scale * width) < 1,
              abs(extent.height - scale * height) < 1 else { return nil }
        // A quarter turn puts the decoder's fractional padding on the left,
        // even when lens correction is off. Keep the original sample spacing.
        let padding = height > width ? extent.width - width * scale : 0
        if !lens {
            guard extent.height == 2048, padding > 0 else { return frame }
            return frame.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -padding, y: 0))
                .cropped(to: extent)
        }
        guard let kernel = rectilinear else { return nil }
        func channel(_ i: Int) -> CIVector {
            CIVector(x: v[i], y: v[i + 1], z: v[i + 2], w: v[i + 3])
        }
        // Pixel indices refer to the active crop.
        let cx = extent.minX + (v[2] + 0.5) * scale
        let cy = extent.maxY - (v[3] + 0.5) * scale
        let radius = v[4] * scale
        let geometry = CIVector(x: cx, y: cy, z: 1 / (radius * radius), w: padding)
        // Decode once across full-size tiles. The parsers bound displacement
        // to 12% of centre distance. Allow two more pixels for rounding and interpolation.
        let decoded = scale == 1 ? frame.insertingIntermediate(cache: true) : frame
        // Nikon can sample just outside the decoded crop. Extend the
        // last complete row instead of sampling partial preview padding.
        let source: CIImage
        if nikon {
            let rows = min(extent.height, floor(height * scale))
            guard rows >= 1 else { return nil }
            source = decoded.clamped(to: CGRect(x: extent.minX, y: extent.minY, width: extent.width, height: rows))
        } else {
            source = decoded
        }
        return kernel.apply(extent: extent, roiCallback: { _, tile in
            let dx = max(abs(tile.minX - cx), abs(tile.maxX - cx))
            let dy = max(abs(tile.minY - cy), abs(tile.maxY - cy))
            return tile.insetBy(dx: -2 - 0.12 * dx, dy: -2 - 0.12 * dy).intersection(extent)
        }, arguments: [source, geometry, channel(5), channel(9), channel(13)])
    }
}
