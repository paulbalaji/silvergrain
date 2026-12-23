import GrainZig

package struct ClockSuggestion: Equatable, Sendable {
    package let targetSerial: String
    package let seconds: Int
    package let support: Int
    package let residual: Int

    // Preview and explicit confirmation must use the same unchanged records.
    package func targets(in photos: [Photo]) -> [Photo] {
        let shift = TimeCorrection.shift(seconds: seconds)
        return photos.filter { $0.exif?.serial == targetSerial && shift.preview($0) != nil }
    }
}

package enum TimeCorrection: Sendable {
    case shift(seconds: Int)
    case reset

    package static func align(from reference: String, to target: String) -> Self? {
        var from = reference, to = target
        var seconds: Int64 = 0
        let aligned = from.withUTF8 { a in
            to.withUTF8 { b in
                sg_capture_align(a.baseAddress, a.count, b.baseAddress, b.count, &seconds)
            }
        }
        return aligned ? .shift(seconds: Int(seconds)) : nil
    }

    // Each pair marks one event on the clock being corrected and its reference.
    // Translate identifiers to exact, call-local integers for the Zig boundary.
    package static func suggest(_ pairs: [(Photo, Photo)]) -> ClockSuggestion? {
        var ids = [String: Int]()
        func id(_ value: String?) -> Int {
            guard let value, !value.isEmpty else { return 0 }
            if let known = ids[value] { return known }
            let next = ids.count + 1
            ids[value] = next
            return next
        }
        var events = [sg_clock_pair]()
        var targetSerial: String?
        for (target, reference) in pairs {
            guard case let .shift(seconds)? = align(from: target.displayCapture, to: reference.displayCapture) else { continue }
            targetSerial = target.exif?.serial
            events.append(sg_clock_pair(target: id(target.digest), reference: id(reference.digest),
                                        target_body: id(target.exif?.serial), reference_body: id(reference.exif?.serial),
                                        seconds: Int64(seconds)))
        }
        var result = sg_clock_suggestion()
        guard let targetSerial,
              events.withUnsafeMutableBufferPointer({ sg_capture_suggest($0.baseAddress, $0.count, &result) })
        else { return nil }
        return ClockSuggestion(targetSerial: targetSerial, seconds: Int(result.seconds),
                               support: result.support, residual: Int(result.residual))
    }

    // The preview and catalogue commit must skip exactly the same frames.
    package func preview(_ photo: Photo) -> String? {
        let (reset, seconds): (Bool, Int64) = switch self {
        case .shift(let offset): (false, Int64(offset))
        case .reset: (true, 0)
        }
        var original = photo.capture, displayed = photo.displayCapture
        var result = original.withUTF8 { a in
            displayed.withUTF8 { b in
                sg_capture_adjust(a.baseAddress, a.count, b.baseAddress, b.count, reset, seconds)
            }
        }
        switch result.action {
        case SG_CAPTURE_RESTORE: return original
        case SG_CAPTURE_SHIFT:
            return withUnsafeBytes(of: &result.timestamp) { String(decoding: $0, as: UTF8.self) }
        default: return nil
        }
    }

    package func apply(to photo: inout Photo) {
        guard let value = preview(photo) else { return }
        photo.correctedCapture = value == photo.capture ? nil : value
    }
}
