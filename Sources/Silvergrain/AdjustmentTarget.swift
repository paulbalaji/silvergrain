import Grain
import SwiftUI

typealias TargetAdjustment = @MainActor (String, Binding<Double>, ClosedRange<Double>, Int) -> Void

private struct TargetKey: EnvironmentKey {
    static let defaultValue: TargetAdjustment = { _, _, _, _ in }
}

private struct ActiveKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var targetAdjustment: TargetAdjustment {
        get { self[TargetKey.self] }
        set { self[TargetKey.self] = newValue }
    }

    var activeAdjustment: String? {
        get { self[ActiveKey.self] }
        set { self[ActiveKey.self] = newValue }
    }
}

// Rows such as “Amount” recur in several sections. Qualify each label on the
// way out and strip the matching prefix on the way back to the selected row.
private struct AdjustmentGroup: ViewModifier {
    let name: String
    @Environment(\.targetAdjustment) private var target
    @Environment(\.activeAdjustment) private var active

    func body(content: Content) -> some View {
        let prefix = name + "/"
        content
            .environment(\.targetAdjustment, { title, value, range, digits in
                target(prefix + title, value, range, digits)
            })
            .environment(\.activeAdjustment, active.flatMap {
                $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil
            })
    }
}

extension View {
    func adjustmentGroup(_ name: String) -> some View { modifier(AdjustmentGroup(name: name)) }
}

struct AdjustmentTarget {
    let name: String
    let value: Binding<Double>
    let scale: SliderScale

    @MainActor func step(_ direction: Int, coarse: Bool, fine: Bool, in lib: Library) {
        guard let photo = lib.active, lib.draft == nil else { return }
        // The target can outlive the crop panel or its selected aspect.
        let crop = name.hasPrefix("Crop/")
        if crop {
            guard lib.cropTool, lib.cropEdits.framing == nil, lib.cropEdits.crop != .original else { return }
        }
        let current = value.wrappedValue
        let next = scale.stepped(current, direction: direction, coarse: coarse, fine: fine)
        guard next != current else { return }
        value.wrappedValue = next
        if !crop, let draft = lib.draft, draft.id == photo.id {
            lib.commit(photo, draft.edits)
        }
    }
}
