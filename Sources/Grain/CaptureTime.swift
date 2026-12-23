import Foundation

package enum TimeCorrection: Sendable {
    case shift(seconds: Int)
    case reset

    // EXIF DateTimeOriginal is a camera wall clock. A fixed zone keeps offsets independent
    // of the Mac's location and daylight saving transitions.
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    private static func parse(_ text: String) -> Date? {
        guard text.utf8.count == 19, let date = formatter.date(from: text),
              formatter.string(from: date) == text else { return nil }
        return date
    }

    package static func align(from reference: String, to target: String) -> Self? {
        guard let start = parse(reference), let end = parse(target) else { return nil }
        return .shift(seconds: Int(end.timeIntervalSince(start)))
    }

    // Only include frames whose displayed time would change in the preview count.
    package func preview(_ photo: Photo) -> String? {
        switch self {
        case .reset:
            return photo.capture == photo.displayCapture ? nil : photo.capture
        case .shift(let seconds):
            guard seconds != 0, let start = Self.parse(photo.displayCapture) else { return nil }
            let end = start.addingTimeInterval(Double(seconds))
            let text = Self.formatter.string(from: end)
            guard Self.parse(text) == end else { return nil }
            return text
        }
    }

    package func apply(to photo: inout Photo) {
        guard let value = preview(photo) else { return }
        photo.correctedCapture = value == photo.capture ? nil : value
    }
}
