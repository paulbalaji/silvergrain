import AppKit
import GrainZig

package enum WorkspaceShortcut: Equatable {
    case grid, loupe, develop, gridStyle, info, full, lights(Int), clipping, crop, balance, mono, compare, zoom, before
    case swapCropAspect, acceptCrop
    case navigate(Int, extend: Bool), space, panels(all: Bool), escape, header, strip, sidebar, inspector, toolbar
    case rate(Int, advance: Bool), flag(Flag, advance: Bool), star(Int), rotate(Int)
    case selectAll, copy, paste, reset, ingest, export, auto(whiteBalance: Bool), reveal
    case syncSettings, syncImmediate, pastePrevious, autoSync, matchTotalExposures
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
        guard let key = input.unicodeScalars.first, input.unicodeScalars.count == 1 else { return nil }
        let context = sg_shortcut_input(command: modifiers.contains(.command), shift: modifiers.contains(.shift),
                                        option: modifiers.contains(.option), control: modifiers.contains(.control),
                                        develop: develop, single: single, cropping: cropping, typing: typing)
        return Self(sg_shortcut(key.value, context))
    }

    package var allowsRepeat: Bool { sg_shortcut_repeats(command.action) }

    package init?(_ command: sg_command) {
        let value = Int(command.value)
        switch command.action {
        case SG_ACTION_GRID: self = .grid
        case SG_ACTION_LOUPE: self = .loupe
        case SG_ACTION_DEVELOP: self = .develop
        case SG_ACTION_GRID_STYLE: self = .gridStyle
        case SG_ACTION_INFO: self = .info
        case SG_ACTION_FULL: self = .full
        case SG_ACTION_LIGHTS: self = .lights(value)
        case SG_ACTION_CLIPPING: self = .clipping
        case SG_ACTION_CROP: self = .crop
        case SG_ACTION_SWAP_CROP_ASPECT: self = .swapCropAspect
        case SG_ACTION_ACCEPT_CROP: self = .acceptCrop
        case SG_ACTION_BALANCE: self = .balance
        case SG_ACTION_MONO: self = .mono
        case SG_ACTION_COMPARE: self = .compare
        case SG_ACTION_ZOOM: self = .zoom
        case SG_ACTION_BEFORE: self = .before
        case SG_ACTION_NAVIGATE: self = .navigate(value, extend: command.shift)
        case SG_ACTION_SPACE: self = .space
        case SG_ACTION_PANELS: self = .panels(all: command.shift)
        case SG_ACTION_ESCAPE: self = .escape
        case SG_ACTION_HEADER: self = .header
        case SG_ACTION_STRIP: self = .strip
        case SG_ACTION_SIDEBAR: self = .sidebar
        case SG_ACTION_INSPECTOR: self = .inspector
        case SG_ACTION_TOOLBAR: self = .toolbar
        case SG_ACTION_RATE: self = .rate(value, advance: command.shift)
        case SG_ACTION_FLAG:
            let flag: Flag
            switch value {
            case -1: flag = .reject
            case 0: flag = .none
            case 1: flag = .pick
            default: return nil
            }
            self = .flag(flag, advance: command.shift)
        case SG_ACTION_STAR: self = .star(value)
        case SG_ACTION_ROTATE: self = .rotate(value)
        case SG_ACTION_SELECT_ALL: self = .selectAll
        case SG_ACTION_COPY: self = .copy
        case SG_ACTION_PASTE: self = .paste
        case SG_ACTION_SYNC_SETTINGS: self = .syncSettings
        case SG_ACTION_SYNC_IMMEDIATE: self = .syncImmediate
        case SG_ACTION_PASTE_PREVIOUS: self = .pastePrevious
        case SG_ACTION_AUTO_SYNC: self = .autoSync
        case SG_ACTION_MATCH_TOTAL_EXPOSURES: self = .matchTotalExposures
        case SG_ACTION_RESET: self = .reset
        case SG_ACTION_INGEST: self = .ingest
        case SG_ACTION_EXPORT_FILE: self = .export
        case SG_ACTION_AUTO: self = .auto(whiteBalance: command.shift)
        case SG_ACTION_REVEAL: self = .reveal
        case SG_ACTION_RESIZE: self = .resize(value)
        case SG_ACTION_MAGNIFY: self = .magnify(value)
        case SG_ACTION_ADJUST: self = .adjust(value, coarse: command.shift, fine: command.option)
        default: return nil
        }
    }

    package var command: sg_command {
        func make(_ action: sg_action, _ value: Int = 0, shift: Bool = false, option: Bool = false) -> sg_command {
            sg_command(action: action, value: Int8(clamping: value), shift: shift, option: option)
        }
        switch self {
        case .grid: return make(SG_ACTION_GRID)
        case .loupe: return make(SG_ACTION_LOUPE)
        case .develop: return make(SG_ACTION_DEVELOP)
        case .gridStyle: return make(SG_ACTION_GRID_STYLE)
        case .info: return make(SG_ACTION_INFO)
        case .full: return make(SG_ACTION_FULL)
        case let .lights(value): return make(SG_ACTION_LIGHTS, value)
        case .clipping: return make(SG_ACTION_CLIPPING)
        case .crop: return make(SG_ACTION_CROP)
        case .swapCropAspect: return make(SG_ACTION_SWAP_CROP_ASPECT)
        case .acceptCrop: return make(SG_ACTION_ACCEPT_CROP)
        case .balance: return make(SG_ACTION_BALANCE)
        case .mono: return make(SG_ACTION_MONO)
        case .compare: return make(SG_ACTION_COMPARE)
        case .zoom: return make(SG_ACTION_ZOOM)
        case .before: return make(SG_ACTION_BEFORE)
        case let .navigate(value, extend): return make(SG_ACTION_NAVIGATE, value, shift: extend)
        case .space: return make(SG_ACTION_SPACE)
        case let .panels(all): return make(SG_ACTION_PANELS, shift: all)
        case .escape: return make(SG_ACTION_ESCAPE)
        case .header: return make(SG_ACTION_HEADER)
        case .strip: return make(SG_ACTION_STRIP)
        case .sidebar: return make(SG_ACTION_SIDEBAR)
        case .inspector: return make(SG_ACTION_INSPECTOR)
        case .toolbar: return make(SG_ACTION_TOOLBAR)
        case let .rate(value, advance): return make(SG_ACTION_RATE, value, shift: advance)
        case let .flag(flag, advance):
            return make(SG_ACTION_FLAG, flag == .pick ? 1 : flag == .reject ? -1 : 0, shift: advance)
        case let .star(value): return make(SG_ACTION_STAR, value)
        case let .rotate(value): return make(SG_ACTION_ROTATE, value)
        case .selectAll: return make(SG_ACTION_SELECT_ALL)
        case .copy: return make(SG_ACTION_COPY)
        case .paste: return make(SG_ACTION_PASTE)
        case .syncSettings: return make(SG_ACTION_SYNC_SETTINGS)
        case .syncImmediate: return make(SG_ACTION_SYNC_IMMEDIATE)
        case .pastePrevious: return make(SG_ACTION_PASTE_PREVIOUS)
        case .autoSync: return make(SG_ACTION_AUTO_SYNC)
        case .matchTotalExposures: return make(SG_ACTION_MATCH_TOTAL_EXPOSURES)
        case .reset: return make(SG_ACTION_RESET)
        case .ingest: return make(SG_ACTION_INGEST)
        case .export: return make(SG_ACTION_EXPORT_FILE)
        case let .auto(whiteBalance): return make(SG_ACTION_AUTO, shift: whiteBalance)
        case .reveal: return make(SG_ACTION_REVEAL)
        case let .resize(value): return make(SG_ACTION_RESIZE, value)
        case let .magnify(value): return make(SG_ACTION_MAGNIFY, value)
        case let .adjust(value, coarse, fine): return make(SG_ACTION_ADJUST, value, shift: coarse, option: fine)
        }
    }
}
