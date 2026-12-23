import Foundation
import Grain

struct SettingsSubsets {
    enum Action {
        case name(original: String?)
        case delete(String)
    }

    static let key = "DevelopSettingsSubsets"
    private let defaults: UserDefaults
    private var fields: [String: Any] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    // Another picker may have saved changes since this menu opened.
    private mutating func reload() {
        fields = defaults.dictionary(forKey: Self.key) ?? [:]
    }

    var names: [String] {
        fields.compactMap { name, value in value is [String] ? name : nil }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func groups(named name: String) -> Set<EditGroup> {
        Set((fields[name] as? [String] ?? []).compactMap(EditGroup.init(rawValue:)))
    }

    func duplicate(_ name: String, excluding original: String?) -> Bool {
        fields.keys.contains { $0 != original && $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    mutating func save(_ groups: Set<EditGroup>, as name: String) {
        reload()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !groups.isEmpty, !name.isEmpty, !duplicate(name, excluding: nil) else { return }
        fields[name] = groups.map(\.rawValue).sorted()
        defaults.set(fields, forKey: Self.key)
    }

    mutating func rename(_ original: String, to name: String) {
        reload()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Preserve identifiers from newer versions, even if we cannot display them.
        guard !name.isEmpty, !duplicate(name, excluding: original),
              let saved = fields[original] as? [String] else { return }
        fields.removeValue(forKey: original)
        fields[name] = saved
        defaults.set(fields, forKey: Self.key)
    }

    mutating func delete(_ name: String) {
        reload()
        guard fields[name] is [String] else { return }
        fields.removeValue(forKey: name)
        defaults.set(fields, forKey: Self.key)
    }
}
