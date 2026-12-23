import Foundation
import GrainZig

package struct MoveChoices: Sendable {
    // nil means no successful scan yet. An empty review still counts.
    private var previous: [URL: (digest: String, destination: URL)]?

    package init() {}

    package mutating func update(_ matches: [FolderMatch], checked: Set<URL>) -> Set<URL> {
        var proposals = [URL: (digest: String, destination: URL)]()
        var selected = Set<URL>()
        for match in matches {
            guard let destination = match.candidates.first else { continue }
            let source = match.photo.url
            let prior = previous?[source]
            if sg_recovery_checked(previous == nil, match.canReconnect, checked.contains(source),
                                   prior?.digest == match.photo.digest, prior?.destination == destination) {
                selected.insert(source)
            }
            if match.canReconnect {
                proposals[source] = (match.photo.digest, destination)
            }
        }
        previous = proposals
        return selected
    }
}
