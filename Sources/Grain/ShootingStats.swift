import Foundation

package struct ShootingStats: Sendable {
    package struct Count: Sendable {
        package private(set) var total = 0
        package private(set) var picks = 0
        package var keeperRate: Double? { total > 0 ? Double(picks) / Double(total) : nil }

        mutating func add(_ photo: Photo) {
            total += 1
            if photo.flag == .pick { picks += 1 }
        }
    }

    package let field: MetadataField
    package private(set) var overall = Count()
    package private(set) var rejected = 0
    package var unflagged: Int { overall.total - overall.picks - rejected }
    package private(set) var counts = [MetadataValue: Count]()

    package init(_ photos: [Photo], by field: MetadataField) {
        self.field = field
        for photo in photos {
            overall.add(photo)
            if photo.flag == .reject { rejected += 1 }
            counts[field.value(of: photo), default: Count()].add(photo)
        }
    }
}
