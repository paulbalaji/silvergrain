import GrainZig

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
