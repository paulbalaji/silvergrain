import AppKit

package enum WorkspaceShortcut: Equatable {
    case grid, loupe, develop, gridStyle, info, full, lights(Int), clipping, crop, balance, mono, compare, zoom, before
    case navigate(Int, extend: Bool), space, panels(all: Bool), escape, header, strip, sidebar, inspector, toolbar
    case rate(Int, advance: Bool), flag(Flag, advance: Bool), star(Int), rotate(Int)
    case selectAll, copy, paste, reset, ingest, export, auto(whiteBalance: Bool), reveal
    case resize(Int), magnify(Int), adjust(Int, coarse: Bool, fine: Bool)

    // AppKit remaps arrows and function keys to control characters when stripping
    // modifiers. Keep their original identities, but recover the base key for Shift+1.
    @MainActor package static func input(_ event: NSEvent) -> String? {
        guard event.type == .keyDown else { return nil }
        if event.specialKey != nil || event.modifierFlags.contains(.function) {
            return event.charactersIgnoringModifiers
        }
        return event.characters(byApplyingModifiers: [])
    }

    package static func resolve(_ input: String, modifiers: NSEvent.ModifierFlags = [],
                                develop: Bool = false, single: Bool = false, cropping: Bool = false,
                                typing: Bool = false) -> Self? {
        guard !typing, !modifiers.contains(.control) else { return nil }
        let key = input.lowercased()
        let shift = modifiers.contains(.shift)
        let option = modifiers.contains(.option)
        let direction = ["+", "="].contains(key) ? 1 : ["-", "−", "_"].contains(key) ? -1 : 0
        if modifiers.contains(.command) {
            if option {
                guard !shift else { return nil }
                switch key {
                case "1": return .loupe
                case "2": return .develop
                default: return nil
                }
            }
            if direction != 0, single { return .magnify(direction) }
            if shift {
                switch key {
                case "i": return .ingest
                case "e": return .export
                case "c": return .copy
                case "v": return .paste
                case "r": return .reset
                case "u": return .auto(whiteBalance: true)
                default: return nil
                }
            }
            switch key {
            case "a": return .selectAll
            case "u": return .auto(whiteBalance: false)
            case "r": return .reveal
            case "[": return .rotate(-1)
            case "]": return .rotate(1)
            default: return nil
            }
        }
        if direction != 0 {
            if develop { return .adjust(direction, coarse: shift, fine: option) }
            if !single && !option { return .resize(direction) }
            return nil
        }
        guard !option else { return nil }
        if let value = Int(key), (0...5).contains(value) { return .rate(value, advance: shift) }
        switch key {
        case "p": return .flag(.pick, advance: shift)
        case "x" where !cropping: return .flag(.reject, advance: shift)
        case "u": return .flag(.none, advance: shift)
        case "l": return .lights(shift ? -1 : 1)
        case "\t", "\u{19}": return .panels(all: shift)
        case "\u{f702}": return .navigate(-1, extend: shift)
        case "\u{f703}": return .navigate(1, extend: shift)
        default: break
        }
        guard !shift else { return nil }
        switch key {
        case "\u{1b}": return .escape
        case "\u{f708}": return .header
        case "\u{f709}": return .strip
        case "\u{f70a}": return .sidebar
        case "\u{f70b}": return .inspector
        case " ": return .space
        case "t": return .toolbar
        case "[": return .star(-1)
        case "]": return .star(1)
        case "g": return .grid
        case "e": return .loupe
        case "d": return .develop
        case "f": return .full
        case "j" where develop: return .clipping
        case "j" where !single: return .gridStyle
        case "i" where single: return .info
        case "r": return .crop
        case "w": return .balance
        case "v": return .mono
        case "y": return .compare
        case "z": return .zoom
        case "\\" where develop: return .before
        default: return nil
        }
    }

    package var allowsRepeat: Bool {
        switch self {
        case .adjust, .navigate, .star, .resize: true
        default: false
        }
    }
}
