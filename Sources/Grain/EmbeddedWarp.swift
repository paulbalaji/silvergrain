import CoreImage
import GrainZig

// Apply embedded optics to the upright, uncorrected
// Apple RAW frame. CI samples at pixel centres with the y axis pointing up.
enum EmbeddedWarp {
    private static let q3 = try? CIKernel.kernels(withMetalString: """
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

    private static let zr = try? CIKernel.kernels(withMetalString: """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    using namespace coreimage;
    [[ stitchable ]] float4 radial(coreimage::sampler im, float3 geometry, float4 k, float3 red, float3 blue, destination dest) {
        float2 p = dest.coord() - geometry.xy;
        float r = length(p) * geometry.z;
        float scale = k.x * (1.0 + r*r * (k.y + r*(k.z+r*k.w)));
        float3 powers = float3(1.0,r*r,r*r*r);
        float2 src = p * scale;
        float R = im.sample(im.transform(geometry.xy + src*(1.0+dot(red,powers)))).r;
        float G = im.sample(im.transform(geometry.xy + src)).g;
        float B = im.sample(im.transform(geometry.xy + src*(1.0+dot(blue,powers)))).b;
        return float4(R,G,B,1.0);
    }
    """).first

    static func apply(_ filter: CIRAWFilter, url: URL) -> CIImage? {
        let nikon: Bool
        switch (url.pathExtension.lowercased(), filter.nativeSize.width, filter.nativeSize.height) {
        case ("dng", 9520, 6336): nikon = false
        case ("nef", 6048, 4032): nikon = true
        default: return nil
        }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        var v = [Double](repeating: 0, count: nikon ? 12 : 17)
        let supported = data.withUnsafeBytes { bytes in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
            return nikon ? sg_zr_geometry(base, bytes.count, &v) : sg_q3_geometry(base, bytes.count, &v)
        }
        guard supported, let kernel = nikon ? zr : q3 else { return nil }
        filter.isLensCorrectionEnabled = false
        guard !filter.isLensCorrectionEnabled, let frame = filter.outputImage else { return nil }
        let extent = frame.extent
        let width = nikon ? 6048 : v[0]
        let height = nikon ? 4032 : v[1]
        let scale = max(extent.width, extent.height) / max(width, height)
        guard scale > 0, abs(extent.width - scale * width) < 1,
              abs(extent.height - scale * height) < 1 else { return nil }
        func channel(_ i: Int) -> CIVector {
            CIVector(x: v[i], y: v[i + 1], z: v[i + 2], w: v[i + 3])
        }
        let geometry: CIVector
        let coefficients: [CIVector]
        if nikon {
            // NEF shifts refer to the crop centre, in continuous pixel coordinates.
            let cx = extent.minX + (width / 2 + v[0]) * scale
            let cy = extent.maxY - (height / 2 + v[1]) * scale
            geometry = CIVector(x: cx, y: cy, z: 2 / (hypot(width, height) * scale))
            coefficients = [channel(2), CIVector(x: v[6], y: v[7], z: v[8]), CIVector(x: v[9], y: v[10], z: v[11])]
        } else {
            // DNG uses pixel indices. A quarter turn puts fractional padding on the left.
            let cx = extent.minX + (v[2] + 0.5) * scale
            let cy = extent.maxY - (v[3] + 0.5) * scale
            let radius = v[4] * scale
            let padding = height > width ? extent.width - width * scale : 0
            geometry = CIVector(x: cx, y: cy, z: 1 / (radius * radius), w: padding)
            coefficients = [channel(5), channel(9), channel(13)]
        }
        // Decode once across full-size tiles. The parsers bound displacement
        // to 12% of centre distance. Allow two more pixels for rounding and interpolation.
        let source = scale == 1 ? frame.insertingIntermediate(cache: true) : frame
        let cx = geometry.x, cy = geometry.y
        return kernel.apply(extent: extent, roiCallback: { _, tile in
            let dx = max(abs(tile.minX - cx), abs(tile.maxX - cx))
            let dy = max(abs(tile.minY - cy), abs(tile.maxY - cy))
            return tile.insetBy(dx: -2 - 0.12 * dx, dy: -2 - 0.12 * dy).intersection(extent)
        }, arguments: [source, geometry, coefficients[0], coefficients[1], coefficients[2]])
    }
}
