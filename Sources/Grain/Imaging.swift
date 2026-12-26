import CoreImage
import GrainZig
import ImageIO
import Metal
import os
import UniformTypeIdentifiers

package struct ExportOptions: Sendable {
    package var format = ExportFormat.jpeg
    package var longEdge = 0
    package var quality = 0.92
    package var maxJPEGBytes: Int?
    // Lightroom Classic's resources folder. Set only to match its Adobe Color rendering.
    package var lightroom: URL?
    package var prefix = ""
    package var startNumber = 1
    package var padSequence = true
    package init() {}

    package static func byteLimit(kilobytes: Int) -> Int? {
        let bytes = sg_delivery_bytes(Int64(kilobytes))
        return bytes > 0 ? Int(bytes) : nil
    }

    func stem(for photo: Photo, index: Int) throws -> String {
        let stem = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.contains("/"), !stem.contains(":"), !stem.utf8.contains(0) else {
            throw Failure("Choose a prefix without path separators.")
        }
        if stem.isEmpty { return photo.url.deletingPathExtension().lastPathComponent }
        var digits = [UInt8](repeating: 0, count: 19)
        let count = sg_delivery_sequence(Int64(startNumber), index, padSequence, &digits, 19)
        guard count > 0 else { throw Failure("Choose a positive start number that fits the whole sequence.") }
        return stem + "-" + String(decoding: digits.prefix(count), as: UTF8.self)
    }
}

extension Photo {
    static func proxyRevision(_ camera: String, _ url: URL, size: CGSize, lens: Bool) -> String? {
        let format = url.pathExtension.lowercased()
        if lens && camera == "NIKON ZR" && format == "nef" { return "zr-2" }
        if camera == "LEICA Q3" && format == "dng" {
            if lens { return "optics" }
            if max(size.width, size.height) == 9520 && min(size.width, size.height) == 6336 { return "q3-0" }
        }
        if Imaging.raw.contains(format),
           sg_raw_preview_padding(max(size.width, size.height), min(size.width, size.height)) {
            return lens ? "edge-1" : "edge-0"
        }
        return nil
    }

    fileprivate func proxyRevision(lens: Bool) -> String? {
        Self.proxyRevision(camera, url, size: CGSize(width: width, height: height), lens: lens)
    }

    // Import writes a lens-on proxy even for RAW decoders without a
    // lens switch. Never substitute it for required or unknown optics.
    fileprivate func canBorrowImportProxy(lens: Bool) -> Bool {
        guard !lens, isRaw, !correctable, requiresLensWarp == false, !unresolvedWarp else { return false }
        switch proxyRevision(lens: true) {
        case nil, "edge-1": return true
        default: return false
        }
    }

    // Lens-off RAW previews may need the original even without a proxy revision.
    // Import only writes the lens-on preview.
    package func retryPreviewOnReconnect(edge: Int, original: Bool = false) -> Bool {
        let lens = original || edits.lens
        return needsRawPreview(edge: edge) || proxyRevision(lens: lens) != nil || (isRaw && !lens)
    }

    // A normally stable thumbnail can fail if both the proxy and the original
    // are unavailable. Retry once per audit without invalidating other cells.
    package func retryFailedThumbnail(edge: Int, failedAt: Int?, revision: Int) -> Bool {
        guard isRaw, edge == 640, let failedAt else { return false }
        return failedAt != revision
    }

    package func needsRawPreview(edge: Int) -> Bool {
        isRaw && (edge == 2048 || edge == 512)
    }
}

package actor Imaging {
    let context: CIContext
    let previews: URL

    struct RawDetail: Equatable {
        let disableSharpening: Bool
        let disableLuminanceNoiseReduction: Bool
        let disableColorNoiseReduction: Bool

        init(_ edits: FinishingEdits? = nil) {
            disableSharpening = edits?.disableRawSharpening == true
            disableLuminanceNoiseReduction = edits?.disableRawLuminanceNoiseReduction == true
            disableColorNoiseReduction = edits?.disableRawColorNoiseReduction == true
        }
    }

    // The actor owns one RAW decoder. Changing exposure must never bake
    // the new value into the shared, exposure-neutral JPEG on disk.
    private struct RawPreview {
        let digest: String
        let stamp: FileStamp
        let url: URL
        let filter: CIRAWFilter
        let detail: RawDetail
        let base: Float
        var decoded: (exposure: Double, lens: Bool, frame: CIImage)?
    }
    // Each imaging actor lazily compiles its own Core Image kernels.
    private let embeddedWarp = EmbeddedWarp()
    private var activeRAW: RawPreview?
    private var activePreview: (file: URL, frame: CGImage)?
    // Share finished pixels across SwiftUI views, including when zoom or a
    // workspace switch recreates the view. Never hold the lock during rendering.
    private struct Frame: Sendable {
        let digest: String
        let edits: Edits
        let image: CGImage
    }
    private nonisolated let frames = OSAllocatedUnfairLock(initialState: [Int: [Frame]]())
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

    func cache(_ digest: String, lens: Bool, revision: String? = nil) -> URL {
        let key = revision ?? (lens ? "1" : "0")
        return previews.appending(path: "\(digest)-\(key).jpg")
    }

    static func thumbnail(_ source: CGImageSource, edge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge
        ] as CFDictionary)
    }

    func decode(_ url: URL, edge: Int, lens: Bool, exposure: Double = 0, detail: RawDetail = RawDetail()) throws -> CIImage {
        let failed = Failure("Cannot decode \(url.lastPathComponent) on this Mac.")
        if Self.raw.contains(url.pathExtension.lowercased()) {
            guard let filter = CIRAWFilter(imageURL: url) else { throw failed }
            if exposure != 0 { filter.exposure += Float(exposure) }
            guard let output = rawFrame(filter, url: url, edge: edge, lens: lens, detail: detail) else { throw failed }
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

    private func rawFrame(_ filter: CIRAWFilter, url: URL, edge: Int, lens: Bool, detail: RawDetail) -> CIImage? {
        let size = filter.nativeSize
        let longest = max(size.width, size.height)
        guard longest > 0 else { return nil }
        if detail.disableSharpening, filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        if detail.disableLuminanceNoiseReduction, filter.isLuminanceNoiseReductionSupported {
            filter.luminanceNoiseReductionAmount = 0
        }
        if detail.disableColorNoiseReduction, filter.isColorNoiseReductionSupported { filter.colorNoiseReductionAmount = 0 }
        if edge > 0 { filter.scaleFactor = Float(min(1, CGFloat(edge) / longest)) }
        if filter.isLensCorrectionSupported {
            if let frame = embeddedWarp.apply(filter, url: url, lens: lens, edge: edge) { return frame }
            filter.isLensCorrectionEnabled = lens
        }
        guard let frame = filter.outputImage, !frame.extent.isEmpty else { return nil }
        // Extend only the incomplete edge. Rescaling the entire preview
        // changes fine detail, and some decoders already report opaque alpha.
        var inside = Self.extent(frame)
        if edge == 2048, sg_raw_preview_padding(size.width, size.height),
           sg_raw_preview_interior(&inside, filter.orientation.rawValue) {
            let rect = CGRect(x: inside.x, y: inside.y, width: inside.width, height: inside.height)
            return frame.clamped(to: rect).cropped(to: frame.extent)
        }
        return frame
    }

    private func rawPreview(_ photo: Photo, edits: Edits, detail: RawDetail) throws -> (frame: CIImage, nativeEdge: Double)? {
        guard let stamp = try? FileStamp(photo.url), !stamp.placeholder else { return nil }
        if activeRAW?.digest != photo.digest || activeRAW?.stamp != stamp || activeRAW?.url != photo.url ||
            activeRAW?.detail != detail {
            activeRAW = nil
            // A mounted volume can still be unreadable. A verified digest
            // mismatch is different: never develop a replacement file.
            guard let digest = try? stamp.verifiedDigest(photo.url) else {
                try Task.checkCancellation()
                return nil
            }
            guard digest == photo.digest else {
                throw Failure("Original changed since import. Preview skipped.")
            }
            guard let filter = CIRAWFilter(imageURL: photo.url) else { return nil }
            activeRAW = RawPreview(digest: photo.digest, stamp: stamp, url: photo.url,
                                   filter: filter, detail: detail, base: filter.exposure)
        }
        guard let raw = activeRAW else { return nil }
        let native = raw.filter.nativeSize
        let nativeEdge = Double(max(native.width, native.height))
        if let decoded = raw.decoded, decoded.exposure == edits.exposure, decoded.lens == edits.lens {
            return (decoded.frame, nativeEdge)
        }
        raw.filter.exposure = raw.base + Float(edits.exposure)
        guard let source = rawFrame(raw.filter, url: raw.url, edge: 2048, lens: edits.lens, detail: detail) else { return nil }
        // Reuse the demosaiced pixels across the histogram, Navigator and
        // downstream slider edits. Only the last exposure is retained.
        let frame = source.insertingIntermediate(cache: true)
        activeRAW?.decoded = (edits.exposure, edits.lens, frame)
        return (frame, nativeEdge)
    }

    private static func planned(_ status: Int32) throws {
        guard status == 0 else { throw Failure("Invalid render settings.") }
    }

    private static func extent(_ image: CIImage) -> sg_render_rect {
        let rect = image.extent
        return sg_render_rect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    private static func framed(_ source: CIImage, _ framing: CropFraming) -> CIImage {
        let r = source.extent, box = framing.rect
        let size = sg_render_framed_size((box[2] - box[0]) * r.width, (box[3] - box[1]) * r.height)
        let width = size.width, height = size.height
        if let orientation = framing.sensorOrientation {
            let bounds = sg_render_bounds(left: box[0], top: box[1], right: box[2], bottom: box[3])
            let region = sg_render_framed_region(bounds, r.width, r.height, Int64(orientation))
            let crop = CGRect(x: r.minX + region.x, y: r.maxY - region.y - region.height,
                              width: region.width, height: region.height)
            let transform = CGAffineTransform(scaleX: width / crop.width, y: height / crop.height)
                .translatedBy(x: -crop.minX, y: -crop.minY)
            return source.clamped(to: crop).transformed(by: transform)
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let cx = r.minX + (box[0] + box[2]) * r.width / 2
        let cy = r.maxY - (box[1] + box[3]) * r.height / 2
        // Core Image's y axis points upwards. Move the crop centre to the
        // output centre and straighten before clipping the rotated corners.
        let transform = CGAffineTransform(translationX: width / 2, y: height / 2)
            .rotated(by: framing.angle * .pi / 180)
            .translatedBy(x: -cx, y: -cy)
        return source.clampedToExtent().transformed(by: transform)
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    package func render(_ source: CIImage, edits: Edits, edge: Int, geometryOnly: Bool = false,
                        nativeEdge: Double = 0, format: CIFormat = .RGBA8,
                        outputSpace: CGColorSpace = Imaging.rgb) throws -> CGImage {
        // Zig decides each step. Swift supplies the extents only Core Image knows, then executes.
        var settings = sg_render_settings(
            turns: Int64(edits.turns), exposure: edits.exposure, contrast: edits.contrast,
            saturation: edits.saturation, warmth: edits.warmth, tint: edits.tint ?? 0,
            vibrance: edits.vibrance ?? 0, has_tint: edits.tint == nil ? 0 : 1,
            has_vibrance: edits.vibrance == nil ? 0 : 1, has_finishing: edits.finishing == nil ? 0 : 1,
            geometry_only: geometryOnly ? 1 : 0, monochrome: edits.basic?.profile == .mono ? 1 : 0)
        var steps = sg_render_steps()
        try Self.planned(sg_render_plan(&settings, &steps))
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        let orientation = orientations[Int(steps.quarter_turns)]
        var image: CIImage
        if let framing = edits.framing {
            let corrected = edits.finishing?.optics(source) ?? source
            image = Self.framed(corrected, framing).oriented(orientation)
        } else {
            image = source.oriented(orientation)
            if let finishing = edits.finishing { image = finishing.optics(image) }
        }
        if let finishing = edits.finishing { image = finishing.projection(image) }
        if edits.framing == nil, let ratio = edits.crop.ratio {
            var extent = Self.extent(image), crop = sg_render_rect()
            try Self.planned(sg_render_crop(&extent, ratio, edits.centerX, edits.centerY, &crop))
            image = image.cropped(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height))
        }
        if steps.apply_exposure == 1 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: steps.exposure])
        }
        if steps.apply_temperature == 1 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: steps.neutral_temperature, y: steps.neutral_tint),
                "inputTargetNeutral": CIVector(x: steps.target_temperature, y: steps.target_tint)
            ])
        }
        if steps.apply_vibrance == 1 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": steps.vibrance])
        }
        if steps.apply_controls == 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: steps.contrast, kCIInputSaturationKey: steps.saturation
            ])
        }
        if let basic = edits.basic { image = try basic.apply(image, grayMixer: edits.colour?.grayMixer) }
        if let curves = edits.curves { image = try curves.apply(image) }
        if var colour = edits.colour {
            if edits.basic?.profile == .mono { colour.mixer = [:] }
            image = try colour.apply(image)
        }
        if steps.apply_finishing == 1, let finishing = edits.finishing {
            let decoded = source.extent
            image = finishing.apply(image, nativeEdge: nativeEdge, decodedEdge: max(decoded.width, decoded.height))
        }
        var bounds = Self.extent(image), fit = sg_render_fit()
        try Self.planned(sg_render_fit_edge(&bounds, Int64(edge), &fit))
        image = image.transformed(by: CGAffineTransform(translationX: fit.translate_x, y: fit.translate_y))
        if fit.resize == 1 {
            func scaled(_ input: CIImage) -> CIImage {
                input.applyingFilter("CILanczosScaleTransform", parameters: [
                    kCIInputScaleKey: fit.scale, kCIInputAspectRatioKey: 1
                ])
            }
            // Ask Core Image for its rounded bounds, then extend edge pixels so
            // the Lanczos kernel doesn't mix transparency into the JPEG border.
            let extent = scaled(image).extent
            image = scaled(image.clampedToExtent()).cropped(to: extent)
        }
        let size = image.extent.size
        var output = sg_render_rect()
        try Self.planned(sg_render_output(size.width, size.height, &output))
        let rect = CGRect(x: output.x, y: output.y, width: output.width, height: output.height)
        // CIColorCurves can round opaque alpha down one half-float step.
        // The comparison format measures RGB on an opaque canvas.
        if format == .RGBA16 { image = image.settingAlphaOne(in: rect) }
        guard let result = context.createCGImage(image, from: rect, format: format, colorSpace: outputSpace) else {
            throw Failure("Could not render image.")
        }
        return result
    }

    func jpeg(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Failure("Cannot create image destination.")
        }
        // Encode rendered pixels only. Never pass through source EXIF or Develop XMP.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("Cannot encode image.") }
        return data as Data
    }

    private func exportJPEG(_ image: CGImage, options: ExportOptions) throws -> Data {
        guard let limit = options.maxJPEGBytes else { return try jpeg(image, quality: options.quality) }
        var search = sg_jpeg_search()
        var quality = sg_jpeg_begin(&search, options.quality)
        guard limit > 0, quality > 0 else { throw Failure("Invalid JPEG size or quality.") }
        var best: Data?
        // Reuse the rendered pixels. Drain ImageIO temporaries between attempts on large frames.
        while quality > 0 {
            try Task.checkCancellation()
            let candidate = try autoreleasepool { try jpeg(image, quality: quality) }
            let fits = candidate.count <= limit
            if fits { best = candidate }
            quality = sg_jpeg_next(&search, fits)
        }
        guard let best else {
            throw Failure("JPEG exceeds the file size limit. Increase the limit or reduce the long edge.")
        }
        return best
    }

    package nonisolated func cachedPreview(_ photo: Photo, edge: Int, original: Bool = false) -> CGImage? {
        let edits = original ? Edits() : photo.edits
        return frames.withLock { cache in
            cache[edge]?.last { $0.digest == photo.digest && $0.edits == edits }?.image
        }
    }

    package func preview(_ photo: Photo, edge: Int, original: Bool = false, geometryOnly: Bool = false) throws -> CGImage {
        try Task.checkCancellation()
        // Reserve space for the filmstrip and two recent Navigator and Develop
        // frames each. Metering and arbitrary sizes never enter the display cache.
        let display = !geometryOnly && (edge == 640 || edge == 512 || edge == 2048)
        if display, let image = cachedPreview(photo, edge: edge, original: original) { return image }
        // Keep the returned image and active frame, release temporary filter graphs per edit.
        var cacheable = display
        let image = try autoreleasepool {
            // Filmstrip and grid keep using small cached proxies. Develop,
            // Navigator and the histogram share the original's RAW settings.
            // Switching to the JPEG at exactly zero EV causes a visible jump.
            let edits = original ? Edits() : photo.edits
            if photo.needsRawPreview(edge: edge) {
                let detail = RawDetail(geometryOnly ? nil : edits.finishing)
                if let source = try rawPreview(photo, edits: edits, detail: detail) {
                    try Task.checkCancellation()
                    var remaining = edits
                    remaining.exposure = 0
                    return try render(source.frame, edits: remaining, edge: edge, geometryOnly: geometryOnly,
                                      nativeEdge: source.nativeEdge)
                }
                // A disconnected source can still use a neutral proxy. Retry
                // the original on the next request after reconnection.
                cacheable = false
            }
            return try makePreview(photo, edits: edits, edge: edge, geometryOnly: geometryOnly, cacheable: &cacheable)
        }
        try Task.checkCancellation()
        if cacheable {
            let frame = Frame(digest: photo.digest, edits: original ? Edits() : photo.edits, image: image)
            frames.withLock { cache in
                let limit = edge == 640 ? 24 : 2
                if cache[edge]?.count == limit { cache[edge]?.removeFirst() }
                cache[edge, default: []].append(frame)
            }
        }
        return image
    }

    private func makePreview(_ photo: Photo, edits: Edits, edge: Int, geometryOnly: Bool,
                             cacheable: inout Bool) throws -> CGImage {
        // Crop and add grain before reducing the proxy to the grid or filmstrip size.
        let needsDetail = edits.framing != nil || edits.crop.ratio != nil || (edits.finishing?.grain ?? 0) > 0
        let proxyEdge = needsDetail ? 2048 : edge
        let nativeEdge = Double(max(photo.width, photo.height))
        let revision = photo.proxyRevision(lens: edits.lens)
        let file = cache(photo.digest, lens: edits.lens, revision: revision)
        let source: CIImage
        // Keep one decoded Develop frame for slider changes. Grid thumbnails never evict it.
        if proxyEdge == 2048, let activePreview, activePreview.file == file {
            source = CIImage(cgImage: activePreview.frame)
        } else if let existing = CGImageSourceCreateWithURL(file as CFURL, nil),
           let frame = Self.thumbnail(existing, edge: proxyEdge) {
            if edge == 2048 { activePreview = (file, frame) }
            source = CIImage(cgImage: frame)
        } else {
            // A corrupt proxy is a cache miss too. Only use older or equivalent
            // proxies while disconnected, and never keep them after reconnect.
            guard let stamp = try? FileStamp(photo.url), !stamp.placeholder else {
                var previous: [URL] = []
                if revision == "zr-2" {
                    previous.append(cache(photo.digest, lens: true, revision: "optics"))
                }
                if revision != nil { previous.append(cache(photo.digest, lens: edits.lens)) }
                if photo.canBorrowImportProxy(lens: edits.lens) {
                    if let key = photo.proxyRevision(lens: true) {
                        previous.append(cache(photo.digest, lens: true, revision: key))
                    }
                    previous.append(cache(photo.digest, lens: true))
                }
                for url in previous {
                    if let old = CGImageSourceCreateWithURL(url as CFURL, nil),
                       let proxy = Self.thumbnail(old, edge: proxyEdge) {
                        cacheable = false
                        return try render(CIImage(cgImage: proxy), edits: edits, edge: edge,
                                          geometryOnly: geometryOnly, nativeEdge: nativeEdge)
                    }
                }
                throw Failure("Original and preview are unavailable.")
            }
            // A reinserted card can reuse the path. Never cache its frame under another original's digest.
            guard try Self.digest(photo.url) == photo.digest else {
                throw Failure("Original changed since import. Preview skipped.")
            }
            let decoded = try decode(photo.url, edge: 2048, lens: edits.lens)
            try Task.checkCancellation()
            let frame = try render(decoded, edits: Edits(), edge: 2048)
            try Task.checkCancellation()
            // Apply edits to the same thumbnail on the first request and after a cache hit.
            if let data = try? jpeg(frame, quality: 0.94),
               let proxy = CGImageSourceCreateWithData(data as CFData, nil),
               let thumbnail = Self.thumbnail(proxy, edge: proxyEdge) {
                try? data.write(to: file, options: .atomic)
                source = CIImage(cgImage: thumbnail)
            } else {
                source = CIImage(cgImage: frame)
            }
        }
        try Task.checkCancellation()
        return try render(source, edits: edits, edge: edge, geometryOnly: geometryOnly, nativeEdge: nativeEdge)
    }

    private func exportFrame(_ photo: Photo, edge: Int, format: CIFormat,
                             decoderExposure: Bool, outputSpace: CGColorSpace = Imaging.rgb) throws -> CGImage {
        try Task.checkCancellation()
        guard try Self.digest(photo.url) == photo.digest else {
            throw Failure("Original changed since import. Export skipped.")
        }
        var edits = photo.edits
        let delta = decoderExposure ? edits.exposure : 0
        if decoderExposure {
            guard photo.isRaw else { throw Failure("Expected RAW.") }
            edits.exposure = 0
        }
        let full = try decode(photo.url, edge: 0, lens: edits.lens, exposure: delta,
                              detail: RawDetail(edits.finishing))
        return try render(full, edits: edits, edge: edge, format: format, outputSpace: outputSpace)
    }

    // Use the reference only for its embedded output profile. Keep the original
    // filter graph until the final RGB16 conversion, including out-of-sRGB colours.
    private static func referenceSpace(_ url: URL) throws -> CGColorSpace {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == UTType.tiff.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyProfileName] != nil,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              let space = image.colorSpace, space.model == .rgb, space.supportsOutput else {
            throw Failure("Expected a TIFF with an embedded RGB profile.")
        }
        return space
    }

    package func writeComparisonTIFF(_ photo: Photo, to destination: URL, decoderExposure: Bool,
                                     proPhotoReference: URL? = nil) throws {
        try autoreleasepool {
            let space = try proPhotoReference.map(Self.referenceSpace) ?? Self.rgb
            let result = try exportFrame(photo, edge: 0, format: .RGBA16, decoderExposure: decoderExposure,
                                         outputSpace: space)
            try writeRenderedTIFF(result, to: destination)
        }
    }

    // Returns whether the JPEG matches Lightroom.
    func writeJPEG(_ photo: Photo, to destination: URL, options: ExportOptions) throws -> Bool {
        try autoreleasepool {
            let matched = try options.lightroom.flatMap { try matchedFrame(photo, edge: options.longEdge, resources: $0) }
            let result = try matched ??
                exportFrame(photo, edge: options.longEdge, format: .RGBA8, decoderExposure: photo.isRaw)
            try writeRenderedJPEG(result, to: destination, options: options)
            return matched != nil
        }
    }

    package func writeRenderedTIFF(_ image: CGImage, to destination: URL) throws {
        try Self.publish(to: destination) { temporary in
            guard let writer = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
                throw Failure("Cannot create image destination.")
            }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { throw Failure("Cannot encode image.") }
        }
    }

    package func writeRenderedJPEG(_ image: CGImage, to destination: URL, options: ExportOptions) throws {
        try Task.checkCancellation()
        let data = try exportJPEG(image, options: options)
        try Self.publish(to: destination) { try data.write(to: $0, options: .withoutOverwriting) }
    }
}
