import Foundation
import GrainZig
import ImageIO

package enum ExportFormat: String, CaseIterable, Sendable {
    case jpeg = "JPEG", raw = "Original RAW", both = "JPEG + RAW"
}

package struct Delivery: Sendable {
    fileprivate struct Output: Sendable {
        let source: Photo
        let name: String
        let original: Bool
    }

    fileprivate var outputs = [Output]()
    fileprivate var pairedRaw: Photo?
    fileprivate var missingRaw: String?
    package var filenames: [String] { outputs.map(\.name) }
}

// Only the rendering branch can create a handoff. Recheck the output after
// the entire batch, since another app may replace an early file meanwhile.
package struct RenderedJPEG: Sendable {
    private let url: URL
    private let stamp: FileStamp?

    fileprivate init(_ output: URL) {
        url = output
        stamp = try? FileStamp(output)
    }

    package func verifiedURL() throws -> URL {
        guard let stamp, !stamp.placeholder, try FileStamp(url) == stamp,
              url.standardizedFileURL.resolvingSymlinksInPath() == url.standardizedFileURL else {
            throw Failure("The exported file \(url.lastPathComponent) changed. Post-processing stopped.")
        }
        return url
    }
}

package struct DeliveryReport: Sendable {
    package fileprivate(set) var renderedJPEG: RenderedJPEG?
    package fileprivate(set) var written = [URL]()
    package fileprivate(set) var skipped = [String]()
    package fileprivate(set) var failed = [String]()
    // JPEGs the Lightroom renderer does not cover yet. Failures are never counted here.
    package fileprivate(set) var unmatched = 0
}

extension Photo {
    package var isRaw: Bool { Imaging.raw.contains(url.pathExtension.lowercased()) }
    // Saved settings can be dormant on this photo. Only rendering changes affect pairing.
    fileprivate var hasDeliveryEdits: Bool { hasDeliveryEdits(except: []) }

    func hasDeliveryEdits(except ignored: Set<EditGroup>) -> Bool {
        let finish = edits.finishing ?? FinishingEdits()
        return edits.modifiedGroups.subtracting(ignored).contains { group in
            switch group {
            case .parametricCurve: edits.curves?.hasParametricAdjustments == true
            case .grading: edits.colour?.hasGrading == true
            case .sharpening: finish.sharpen > 0 || (isRaw && finish.disableRawSharpening == true)
            case .luminanceNoise: finish.luminance > 0 || (isRaw && finish.disableRawLuminanceNoiseReduction == true)
            case .colorNoise: finish.chroma > 0 || (isRaw && finish.disableRawColorNoiseReduction == true)
            case .lensVignette: finish.lensAmount != 0
            case .vignette: finish.amount != 0
            case .grain: finish.grain > 0
            case .crop: hasDeliveryCrop
            case .lensProfile: correctable
            case .grayMixer: edits.basic?.profile == .mono
            default: true
            }
        }
    }

    private var hasDeliveryCrop: Bool {
        if edits.turns % 4 != 0 { return true }
        if let framing = edits.framing {
            return framing.angle != 0 || framing.rect != [0, 0, 1, 1]
        }
        guard let ratio = edits.crop.ratio else { return false }
        // RAW decoder extents can differ from the catalogue's pixel dimensions.
        guard isJPEG else { return true }
        func trims(_ w: Int, _ h: Int) -> Bool {
            var extent = sg_render_rect(x: 0, y: 0, width: Double(w), height: Double(h))
            var crop = sg_render_rect()
            return sg_render_crop(&extent, ratio, edits.centerX, edits.centerY, &crop) != 0 ||
                crop.width != extent.width || crop.height != extent.height
        }
        // Ingest stores sensor dimensions. Only consult EXIF if orientation matters.
        let upright = trims(width, height), sideways = trims(height, width)
        guard upright != sideways else { return upright }
        guard let stamp = try? FileStamp(url), !stamp.placeholder,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return true }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? sideways : upright
    }

    fileprivate var isJPEG: Bool { ["JPG", "JPEG"].contains(format) }
}

extension ExportOptions {
    // Pair only selected siblings. Never pull an unselected file into a delivery.
    package func plan(_ selection: [Photo]) throws -> [Delivery] {
        let siblings = Dictionary(grouping: selection) { $0.url.deletingPathExtension() }
        var seen = Set<String>()
        var used = Set<String>()
        var deliveries = [Delivery]()
        var index = 0
        for photo in selection where seen.insert(photo.id).inserted {
            var raw: Photo? = photo.isRaw ? photo : nil
            var item = Delivery()
            var render = photo
            if let group = siblings[photo.url.deletingPathExtension()], group.count == 2,
               let negative = group.first(where: \.isRaw), let jpeg = group.first(where: \.isJPEG),
               negative.camera.isEmpty || jpeg.camera.isEmpty || negative.camera == jpeg.camera,
               negative.capture.isEmpty || jpeg.capture.isEmpty || negative.capture == jpeg.capture {
                raw = negative
                render = jpeg
                if format != .raw { item.pairedRaw = negative }
                seen.insert(negative.id)
                seen.insert(jpeg.id)
            }

            if format != .jpeg, raw == nil { item.missingRaw = photo.name }
            if format == .raw, raw == nil {
                deliveries.append(item)
                continue
            }
            let base = try stem(for: photo, index: index)
            index += 1
            var name = base
            var suffix = 2
            while !used.insert(name.lowercased()).inserted {
                name = "\(base)-\(suffix)"
                suffix += 1
            }
            if format != .raw {
                item.outputs.append(.init(source: render, name: name + ".jpg", original: false))
            }
            if format != .jpeg, let raw {
                item.outputs.append(.init(source: raw, name: name + "." + raw.url.pathExtension, original: true))
            }
            deliveries.append(item)
        }
        return deliveries
    }
}

extension Imaging {
    package func deliver(_ item: Delivery, folder: URL, options: ExportOptions) throws -> DeliveryReport {
        try Task.checkCancellation()
        var report = DeliveryReport()
        if let name = item.missingRaw { report.skipped.append("\(name) · No RAW selected.") }
        for output in item.outputs {
            try Task.checkCancellation()
            let destination = folder.appending(path: output.name)
            if FileManager.default.fileExists(atPath: destination.path) {
                report.skipped.append("\(output.name) · Already exists.")
                continue
            }
            do {
                if output.original {
                    try Self.copyVerified(output.source.url, to: destination, expected: output.source.digest)
                } else {
                    // Resolving an exact-fit crop may read EXIF. Keep it off the export panel.
                    var source = output.source
                    if let raw = item.pairedRaw, raw.hasDeliveryEdits, !source.hasDeliveryEdits {
                        source = raw
                    }
                    let matched = try writeJPEG(source, to: destination, options: options)
                    if options.lightroom != nil, !matched { report.unmatched += 1 }
                    report.renderedJPEG = RenderedJPEG(destination)
                }
                report.written.append(destination)
            } catch is CancellationError { throw CancellationError() }
            catch { report.failed.append("\(output.name) · \(error.localizedDescription)") }
        }
        return report
    }
}
