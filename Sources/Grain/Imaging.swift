import CoreImage
import ImageIO
import Metal
import UniformTypeIdentifiers

package struct ExportOptions: Sendable {
    package var format = ExportFormat.jpeg
    package var longEdge = 0
    package var quality = 0.92
    package var prefix = ""
    package init() {}

    func stem(for photo: Photo, index: Int) throws -> String {
        let stem = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.contains("/"), !stem.contains(":"), !stem.utf8.contains(0) else {
            throw Failure("Choose a prefix without path separators.")
        }
        if stem.isEmpty { return photo.url.deletingPathExtension().lastPathComponent }
        return stem + String(format: "-%04d", index + 1)
    }
}

package actor Imaging {
    let context: CIContext
    let previews: URL
    private var activePreview: (file: URL, frame: CGImage)?
    static let raw = ["dng", "cr3", "cr2", "nef", "arw", "raf", "orf", "rw2"]
    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    package init(previews: URL) {
        self.previews = previews
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            context = CIContext(options: [.cacheIntermediates: false])
        }
    }

    func cache(_ digest: String, lens: Bool) -> URL {
        previews.appending(path: "\(digest)-\(lens ? 1 : 0).jpg")
    }

    static func thumbnail(_ source: CGImageSource, edge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge
        ] as CFDictionary)
    }

    func decode(_ url: URL, edge: Int, lens: Bool) throws -> CIImage {
        let failed = Failure("Cannot decode \(url.lastPathComponent) on this Mac.")
        if Self.raw.contains(url.pathExtension.lowercased()) {
            guard let filter = CIRAWFilter(imageURL: url) else { throw failed }
            if filter.isLensCorrectionSupported { filter.isLensCorrectionEnabled = lens }
            if edge > 0 {
                filter.scaleFactor = Float(min(1, CGFloat(edge) / max(filter.nativeSize.width, filter.nativeSize.height)))
            }
            guard let output = filter.outputImage else { throw failed }
            return output
        }
        if edge > 0 {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = Self.thumbnail(source, edge: edge) else { throw failed }
            return CIImage(cgImage: image)
        }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { throw failed }
        return image
    }

    func render(_ source: CIImage, edits: Edits, edge: Int, geometryOnly: Bool = false) throws -> CGImage {
        var image = source.oriented([.up, .right, .down, .left][edits.turns % 4])
        if let finishing = edits.finishing { image = finishing.geometry(image) }
        if let ratio = edits.crop.ratio {
            let rect = image.extent
            let w = floor(min(rect.width, rect.height * ratio))
            let h = floor(min(rect.height, rect.width / ratio))
            image = image.cropped(to: CGRect(
                x: rect.minX + round((rect.width - w) * edits.centerX),
                y: rect.minY + round((rect.height - h) * (1 - edits.centerY)),
                width: w, height: h))
        }
        if edits.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: edits.exposure])
        }
        if edits.warmth != 0 || (edits.tint ?? 0) != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + edits.warmth, y: edits.tint ?? 0),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)
            ])
        }
        if let vibrance = edits.vibrance, vibrance != 0 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": vibrance])
        }
        if edits.saturation != 1 || edits.contrast != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: edits.contrast, kCIInputSaturationKey: edits.saturation
            ])
        }
        if let basic = edits.basic { image = basic.apply(image) }
        if let curves = edits.curves { image = curves.apply(image) }
        if let colour = edits.colour { image = colour.apply(image) }
        if !geometryOnly, let finishing = edits.finishing { image = finishing.apply(image) }
        let bounds = image.extent
        image = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let longest = max(bounds.width, bounds.height)
        if edge > 0, longest > CGFloat(edge) {
            image = image.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: CGFloat(edge) / longest, kCIInputAspectRatioKey: 1
            ])
        }
        let size = image.extent.size
        let rect = CGRect(x: 0, y: 0, width: size.width.rounded(), height: size.height.rounded())
        guard let result = context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: Self.rgb) else {
            throw Failure("Could not render image.")
        }
        return result
    }

    func jpeg(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Failure("Cannot create JPEG.")
        }
        // Encode rendered pixels only. Never pass through source EXIF or Develop XMP.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("Cannot encode JPEG.") }
        return data as Data
    }

    package func preview(_ photo: Photo, edge: Int, original: Bool = false, geometryOnly: Bool = false) throws -> CGImage {
        try Task.checkCancellation()
        let edits = original ? Edits() : photo.edits
        let file = cache(photo.digest, lens: edits.lens)
        let source: CIImage
        // Keep one decoded Develop frame for slider changes. Grid thumbnails never evict it.
        if edge == 2048, let activePreview, activePreview.file == file {
            source = CIImage(cgImage: activePreview.frame)
        } else if let existing = CGImageSourceCreateWithURL(file as CFURL, nil),
           let frame = Self.thumbnail(existing, edge: edge) {
            if edge == 2048 { activePreview = (file, frame) }
            source = CIImage(cgImage: frame)
        } else {
            // A reinserted card can reuse the path. Never cache its frame under another original's digest.
            guard try Self.digest(photo.url) == photo.digest else {
                throw Failure("Original changed since import. Preview skipped.")
            }
            let frame = try render(decode(photo.url, edge: 2048, lens: edits.lens), edits: Edits(), edge: 2048)
            try? jpeg(frame, quality: 0.94).write(to: file, options: .atomic)
            source = CIImage(cgImage: frame)
        }
        try Task.checkCancellation()
        return try render(source, edits: edits, edge: edge, geometryOnly: geometryOnly)
    }

    func writeJPEG(_ photo: Photo, to destination: URL, options: ExportOptions) throws {
        guard try Self.digest(photo.url) == photo.digest else {
            throw Failure("Original changed since import. Export skipped.")
        }
        let full = try decode(photo.url, edge: 0, lens: photo.edits.lens)
        let result = try render(full, edits: photo.edits, edge: options.longEdge)
        try Task.checkCancellation()
        try jpeg(result, quality: options.quality).write(to: destination, options: .withoutOverwriting)
    }
}
