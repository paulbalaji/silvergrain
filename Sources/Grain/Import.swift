import CoreImage
import CryptoKit
import GrainZig
import ImageIO
import Vision

extension Photo {
    // Older imports recorded false for every NEF without inspecting its metadata.
    // An offline ZR with that placeholder must retain its existing lens setting.
    var unresolvedWarp: Bool {
        if format == "DNG" { return requiresLensWarp == nil }
        guard format == "NEF", requiresLensWarp != true, nefWarpChecked != true else { return false }
        let model = camera.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return model.isEmpty || model == "NIKON ZR"
    }

    package mutating func resolveLensWarp() {
        guard requiresLensWarp == nil || unresolvedWarp else { return }
        requiresLensWarp = Imaging.requiredLensWarp(url, expected: digest)
        if format == "NEF", requiresLensWarp != nil { nefWarpChecked = true }
    }
}

extension Imaging {
    package static let extensions = raw + ["jpg", "jpeg", "heic", "png", "tif", "tiff"]

    package static func supportsLensCorrection(_ url: URL) -> Bool {
        raw.contains(url.pathExtension.lowercased()) && CIRAWFilter(imageURL: url)?.isLensCorrectionSupported == true
    }

    // Inspect only the required metadata in the mapped source. An unavailable
    // source leaves the result unknown.
    fileprivate static func requiredLensWarp(_ url: URL, expected: String?) -> Bool? {
        let format = url.pathExtension.lowercased()
        guard format == "dng" || format == "nef" else { return false }
        guard let stamp = try? FileStamp(url), !stamp.placeholder,
              let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        // Only cache metadata for a legacy record if these are still its original bytes.
        if let expected {
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else { return nil }
        }
        return data.withUnsafeBytes { bytes in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
            return format == "nef" ? sg_nef_requires_warp(base, bytes.count) : sg_dng_requires_warp(base, bytes.count)
        }
    }

    package func files(in roots: [URL]) throws -> [URL] {
        var paths = Set<URL>()
        let manager = FileManager.default
        func insert(_ url: URL) {
            if Self.extensions.contains(url.pathExtension.lowercased()) {
                paths.insert(url.standardizedFileURL.resolvingSymlinksInPath())
            }
        }
        for root in roots {
            if try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                var failed: Error?
                guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                       errorHandler: { _, error in failed = error; return false }) else {
                    throw Failure("Could not read \(root.lastPathComponent).")
                }
                for case let file as URL in entries {
                    try Task.checkCancellation()
                    if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { insert(file) }
                }
                if let failed { throw failed }
            } else { insert(root) }
        }
        return paths.sorted { $0.path < $1.path }
    }

    static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try digest(handle)
    }

    static func digest(_ handle: FileHandle) throws -> String {
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // Copy beside the final path so the verified file can be renamed on the same volume.
    package static func copyVerified(_ source: URL, to destination: URL, expected: String,
                                     copy: (URL, URL) throws -> Void = FileManager.default.copyItem(at:to:)) throws {
        try Task.checkCancellation()
        let manager = FileManager.default
        let temporary = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure("Expected a regular file.")
        }
        // A failed copy (full disk or ejected card) can leave a partial file behind.
        defer { try? manager.removeItem(at: temporary) }
        try copy(source, temporary)
        guard try digest(temporary) == expected else { throw Failure("Source changed. Copy discarded.") }
        try Task.checkCancellation()
        try manager.moveItem(at: temporary, to: destination)
    }

    package func ingest(_ input: URL, copyTo folder: URL? = nil, photographer: String = "") throws -> Photo {
        let hash = try Self.digest(input)
        return try read(input, digest: hash, copyTo: folder, photographer: photographer)
    }

    func read(_ input: URL, digest: String, copyTo folder: URL?, photographer: String) throws -> Photo {
        // A batch may reuse the same executor thread for many files. Drain ImageIO
        // and Vision's temporary objects before starting the next original.
        try autoreleasepool {
            try readSource(input, digest: digest, copyTo: folder, photographer: photographer)
        }
    }

    private func readSource(_ input: URL, digest: String, copyTo folder: URL?, photographer: String) throws -> Photo {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw Failure("Invalid or unsupported image.")
        }
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let aux = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        let serialFields = [
            (kCGImagePropertyExifDictionary, kCGImagePropertyExifBodySerialNumber),
            (kCGImagePropertyExifAuxDictionary, kCGImagePropertyExifAuxSerialNumber),
            (kCGImagePropertyDNGDictionary, kCGImagePropertyDNGCameraSerialNumber),
            (kCGImagePropertyMakerCanonDictionary, kCGImagePropertyMakerCanonCameraSerialNumber),
            (kCGImagePropertyMakerNikonDictionary, kCGImagePropertyMakerNikonCameraSerialNumber)
        ]
        var serial: String?
        for (group, field) in serialFields {
            let raw = (properties[group] as? [CFString: Any])?[field]
            if let text = raw as? String ?? (raw as? NSNumber)?.stringValue {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { serial = trimmed; break }
            }
        }
        func positive(_ raw: Any?) -> Double? {
            guard let number = raw as? Double, number.isFinite, number > 0 else { return nil }
            return number
        }
        // EXIF caps PhotographicSensitivity at 65535. The wider tags can retain the actual value.
        func sensitivity(_ raw: Any?) -> Double? {
            guard let value = positive(raw), value != 65_535 else { return nil }
            return value
        }
        let metadata = CameraSettings(
            serial: serial, focalLength: positive(exif[kCGImagePropertyExifFocalLength]),
            aperture: positive(exif[kCGImagePropertyExifFNumber]),
            iso: sensitivity((exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first)
                ?? sensitivity(exif[kCGImagePropertyExifISOSpeed])
                ?? sensitivity(exif[kCGImagePropertyExifRecommendedExposureIndex]),
            shutter: positive(exif[kCGImagePropertyExifExposureTime]))
        var settings = [String]()
        if let mm = metadata.focalLength { settings.append(MetadataField.focalLength.label(.number(mm))) }
        if let f = metadata.aperture { settings.append(MetadataField.aperture.label(.number(f))) }
        if let s = metadata.shutter { settings.append(MetadataField.shutter.label(.number(s))) }
        if let iso = metadata.iso { settings.append("ISO " + MetadataField.iso.label(.number(iso))) }

        let image = try render(decode(input, edge: 2048, lens: true), edits: Edits(), edge: 2048)
        let sample = try render(CIImage(cgImage: image), edits: Edits(), edge: 512)
        let tags = Self.classify(sample)
        let sharpness = try Self.focus(sample)
        let file = cache(digest, lens: true)
        try jpeg(image, quality: 0.94).write(to: file, options: .atomic)

        let url: URL
        if let folder {
            url = folder.appending(path: input.lastPathComponent)
            try Self.copyVerified(input, to: url, expected: digest)
        } else { url = input }
        var photo = Photo(url: url, digest: digest,
                     width: properties[kCGImagePropertyPixelWidth] as? Int ?? image.width,
                     height: properties[kCGImagePropertyPixelHeight] as? Int ?? image.height,
                     camera: tiff[kCGImagePropertyTIFFModel] as? String ?? "",
                     lens: exif[kCGImagePropertyExifLensModel] as? String ?? aux[kCGImagePropertyExifAuxLensModel] as? String ?? "",
                     capture: exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? "",
                     settings: settings.joined(separator: "  ·  "), tags: tags, focus: sharpness,
                     correctable: Self.supportsLensCorrection(input))
        photo.exif = metadata
        // Ingest has already verified the original and any destination copy.
        photo.requiresLensWarp = Self.requiredLensWarp(url, expected: nil)
        if photo.format == "NEF", photo.requiresLensWarp != nil { photo.nefWarpChecked = true }
        let credit = photographer.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (tiff[kCGImagePropertyTIFFArtist] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        photo.photographer = credit.isEmpty ? artist ?? "" : credit
        return photo
    }

    static func classify(_ image: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            // A missing Vision model must not block import.
            return []
        }
        return (request.results ?? []).filter { $0.confidence >= 0.35 }.prefix(6)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    // Variance of the discrete Laplacian on a common preview size. Compare similar compositions.
    private static func focus(_ image: CGImage) throws -> Double {
        let w = image.width, h = image.height
        guard w > 2, h > 2 else { return 0 }
        var pixels = [UInt8](repeating: 0, count: w * h)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else {
                throw Failure("Cannot allocate a focus preview.")
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return try zigFocus(pixels, width: w, height: h, stride: w)
    }
}

// Rebuild the destination index for each import so external changes are visible.
// Size is only a hint. Matching timestamps or camera counters cannot prove identity.
package actor ImportBatch {
    let engine: Imaging
    let destination: URL?
    let photographer: String
    var known = [String: String]()
    var byDigest = [String: [URL]]()
    var candidates = [Int: [URL]]()
    var verified = Set<String>()

    package init(engine: Imaging, destination: URL?, photographer: String, library: [Photo]) async throws {
        self.engine = engine
        self.destination = destination
        self.photographer = photographer
        for photo in library {
            known[photo.id] = photo.digest
            if destination != nil { byDigest[photo.digest, default: []].append(photo.url) }
        }
        if let destination {
            for url in try await engine.files(in: [destination]) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                candidates[size, default: []].append(url)
            }
        }
    }

    package func add(_ url: URL) async throws -> Photo? {
        let digest = try Imaging.digest(url)
        if let expected = known[url.path] {
            guard digest == expected else {
                throw Failure("The original at this path has changed. Existing edits were preserved.")
            }
            if destination == nil { return nil }
        }
        if let destination {
            // A catalogue match may refer to an offline file, replaced bytes, or this
            // very card. Only another readable copy is grounds to skip a transfer.
            for match in byDigest[digest] ?? [] where match.path != url.path {
                do {
                    if try Imaging.digest(match) == digest { return nil }
                } catch is CancellationError { throw CancellationError() }
                catch { continue }
            }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            if let files = candidates[size] {
                for file in files { verified.insert(try Imaging.digest(file)) }
                candidates[size] = nil
            }
            if verified.contains(digest) { return nil }
            if known[destination.appending(path: url.lastPathComponent).path] != nil {
                throw Failure("Another catalogue entry already uses this destination.")
            }
        }
        let photo = try await engine.read(url, digest: digest, copyTo: destination, photographer: photographer)
        known[photo.id] = photo.digest
        verified.insert(digest)
        return photo
    }
}
