import Foundation
import Grain
import GrainZig

struct FolderRow: Identifiable {
    let path: String
    let name: String
    let depth: Int
    let count: Int
    let expanded: Bool
    let hasChildren: Bool
    var id: String { path }

    static func label(_ path: String) -> String {
        path == "/" ? "/" : (path as NSString).lastPathComponent
    }
}

// Slots are the same stable catalogue positions used by undo. Intern parent
// paths once, so filtering tests two integers even for offline originals.
struct FolderIndex {
    private var slotGroups = [Int]()
    private var groups = [String: Int]()
    private var counts = [Int]()
    private var groupNodes = [Int]()
    private var nodes = [sg_folder_node]()
    private var paths = [String]()
    private var positions = [String: Int]()
    private var expanded = Set<String>()

    var indexedCount: Int { slotGroups.count }

    mutating func update(_ photos: [Photo], moved: Bool = false) {
        if moved {
            slotGroups.removeAll(keepingCapacity: true)
            groups.removeAll(keepingCapacity: true)
            counts.removeAll(keepingCapacity: true)
        }
        for photo in photos.dropFirst(indexedCount) {
            let path = (photo.url.path as NSString).deletingLastPathComponent
            let group = groups[path] ?? counts.count
            if group == counts.count {
                groups[path] = group
                counts.append(0)
            }
            slotGroups.append(group)
            counts[group] += 1
        }

        // Keep descendants adjacent even when another folder starts with the
        // same characters (e.g. Trip, Trip/Day 1, Trip-2). Normalise each unique
        // directory once so decomposed file names share their parent.
        let ordered = groups.map { path, group in
            let bytes = Array(path.precomposedStringWithCanonicalMapping.utf8)
            return (path: bytes, key: bytes.map { $0 == UInt8(ascii: "/") ? 0 : $0 }, group: group)
        }.sorted { $0.key.lexicographicallyPrecedes($1.key) }
        var bytes = [UInt8]()
        var inputs = [sg_folder_input]()
        for item in ordered {
            // An invalid path in an imported catalogue must not hide valid folders.
            let path = item.path
            guard path.first == UInt8(ascii: "/"), !path.contains(0) else { continue }
            if path.count > 1 && path.dropFirst().split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
                .contains(where: { $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) }) { continue }
            inputs.append(sg_folder_input(offset: bytes.count, length: item.path.count, direct: counts[item.group]))
            bytes.append(contentsOf: item.path)
        }
        let size = sg_folder_tree(bytes, bytes.count, inputs, inputs.count, nil, 0)
        nodes = Array(repeating: sg_folder_node(), count: max(0, size))
        if size > 0, sg_folder_tree(bytes, bytes.count, inputs, inputs.count, &nodes, size) != size {
            nodes.removeAll()
        }
        paths = nodes.map { String(decoding: bytes[$0.offset..<($0.offset + $0.length)], as: UTF8.self) }
        positions = Dictionary(uniqueKeysWithValues: paths.enumerated().map { ($1, $0) })
        groupNodes = Array(repeating: -1, count: groups.count)
        for (path, group) in groups { groupNodes[group] = positions[path] ?? -1 }
        expanded = expanded.filter { positions[$0] != nil }
    }

    func range(_ path: String, recursive: Bool) -> Range<Int> {
        guard let index = positions[path] else { return 0..<0 }
        return index..<(recursive ? nodes[index].end : index + 1)
    }

    func contains(slot: Int, in range: Range<Int>) -> Bool {
        slot < slotGroups.count && range.contains(groupNodes[slotGroups[slot]])
    }

    mutating func toggle(_ path: String) {
        if !expanded.insert(path).inserted { expanded.remove(path) }
    }

    mutating func reveal(_ path: String) {
        guard var index = positions[path] else { return }
        while nodes[index].parent >= 0 {
            index = nodes[index].parent
            expanded.insert(paths[index])
        }
    }

    func rows(recursive: Bool) -> [FolderRow] {
        var result = [FolderRow]()
        var index = 0
        while index < nodes.count {
            let node = nodes[index]
            let path = paths[index]
            let branch = node.end > index + 1
            let open = branch && expanded.contains(path)
            result.append(FolderRow(path: path, name: FolderRow.label(path), depth: node.depth,
                                    count: recursive ? node.total : node.direct, expanded: open, hasChildren: branch))
            index = open ? index + 1 : node.end
        }
        return result
    }
}
