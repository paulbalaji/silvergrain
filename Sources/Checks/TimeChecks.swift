import Foundation
import Grain

extension Checks {
    static func timeChecks(_ sample: Photo) throws {
        // Recreate records written before capture time corrections existed.
        let record = try JSONEncoder().encode(sample)
        func frame(_ time: String, camera: String = "A") throws -> Photo {
            guard var fields = try JSONSerialization.jsonObject(with: record) as? [String: Any] else {
                throw Failure("Expected a photo record")
            }
            fields["correctedCapture"] = nil
            fields["capture"] = time
            fields["camera"] = camera
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: fields))
        }

        let bytes = try Data(contentsOf: sample.url)
        let original = "2025:12:31 23:45:12"
        var photos = try [frame(original), frame("2025:12:31 23:46:18"), frame(original, camera: "B"), frame("")]
        let shift = TimeCorrection.shift(seconds: 1800)
        let targets = photos.indices.filter { photos[$0].camera == "A" }
        let preview = targets.compactMap { shift.preview(photos[$0]) }
        try expect(preview == ["2026:01:01 00:15:12", "2026:01:01 00:16:18"] && photos[0].displayCapture == original,
                   "half-hour preview crosses year boundary and skips missing timestamps")
        for i in targets { shift.apply(to: &photos[i]) }
        try expect(photos.map(\.displayCapture) == preview + [original, ""] && photos[0].capture == original,
                   "camera-specific correction preserves original EXIF and intervals")
        try expect(photos[0].matches("2026:01:01") && !photos[0].matches("2025:12:31"), "search uses corrected capture time")

        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try Catalogue(at: root).save([photos[0]])
        let reopened = try Catalogue(at: root).load()
        try expect(reopened.first?.displayCapture == preview[0] && reopened.first?.capture == original,
                   "catalogue preserves both capture times")

        guard let align = TimeCorrection.align(from: photos[0].displayCapture, to: "2025:12:31 23:59:57") else {
            throw Failure("Could not align reference frame")
        }
        for i in targets { align.apply(to: &photos[i]) }
        try expect(photos[0].displayCapture == "2025:12:31 23:59:57" && photos[1].displayCapture == "2026:01:01 00:01:03",
                   "negative reference shift uses current time and preserves spacing")
        TimeCorrection.reset.apply(to: &photos[0])
        try expect(photos[0].displayCapture == original && TimeCorrection.reset.preview(photos[0]) == nil,
                   "reset restores original time")
        let leap = try frame("2024:03:01 00:10:00")
        try expect(TimeCorrection.shift(seconds: -1800).preview(leap) == "2024:02:29 23:40:00",
                   "negative half-hour crosses leap day")
        let invalid = try frame("2025:02:29 05:30:00")
        try expect(shift.preview(invalid) == nil && TimeCorrection.align(from: original, to: "12:00") == nil,
                   "malformed timestamps are excluded")
        try expect(try Data(contentsOf: sample.url) == bytes, "capture correction preserves source bytes")
    }
}
