import Foundation

/// A query over the project's photos, independent of the active collection.
package struct SavedFilter: Codable, Sendable, Equatable {
    package let name: String
    package var search: String
    package var credit: String
    package var stars: Int
    package var exact: Bool
    package var metadata: MetadataFilter

    package init(name: String, search: String = "", credit: String = "", stars: Int = 0,
                 exact: Bool = false, metadata: MetadataFilter = MetadataFilter()) {
        self.name = name
        self.search = search
        self.credit = credit
        self.stars = stars
        self.exact = exact
        self.metadata = metadata
    }

    package func matches(_ photo: Photo) -> Bool {
        matchesAttributes(photo) && metadata.matches(photo)
    }

    package func matchesAttributes(_ photo: Photo) -> Bool {
        (exact ? photo.rating == stars : photo.rating >= stars)
            && (credit.isEmpty || photo.photographer == credit)
            && (search.isEmpty || photo.matches(search))
    }
}
