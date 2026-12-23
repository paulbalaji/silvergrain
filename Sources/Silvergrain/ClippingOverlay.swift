import SwiftUI

struct ClippingOverlay: View {
    let image: CGImage
    @ViewState private var result: (source: CGImage, mask: CGImage)?

    var body: some View {
        Color.clear
            .overlay {
                if let result, result.source === image {
                    Image(decorative: result.mask, scale: 1)
                        .resizable().interpolation(.none).scaledToFit()
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: ObjectIdentifier(image)) {
                result = nil
                guard let mask = await ClippingRenderer.shared.mask(for: image), !Task.isCancelled else { return }
                result = (image, mask)
            }
    }
}

private actor ClippingRenderer {
    static let shared = ClippingRenderer()

    func mask(for image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard !Task.isCancelled, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: format),
              let pixels = context.data?.assumingMemoryBound(to: UInt32.self) else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // The preview is now premultiplied ARGB. A full-strength channel equals alpha.
        for row in 0..<height {
            guard !Task.isCancelled else { return nil }
            for i in (row * width)..<((row + 1) * width) {
                let pixel = pixels[i]
                let alpha = pixel >> 24
                if alpha == 0 {
                    pixels[i] = 0
                } else if pixel & 0x00ffffff == 0 {
                    pixels[i] = 0xff0000ff
                } else if pixel & 255 == alpha || (pixel >> 8) & 255 == alpha || (pixel >> 16) & 255 == alpha {
                    pixels[i] = 0xffff0000
                } else {
                    pixels[i] = 0
                }
            }
        }
        return context.makeImage()
    }
}
