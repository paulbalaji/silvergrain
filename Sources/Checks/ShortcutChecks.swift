import AppKit
import Grain

extension Checks {
    @MainActor static func shortcutChecks() throws {
        typealias Key = (String, WorkspaceShortcut?)
        func routes(_ title: String, _ cases: [Key], _ modifiers: NSEvent.ModifierFlags = [],
                    develop: Bool = false, single: Bool = false, cropping: Bool = false,
                    repeats: Bool = false) throws {
            for (key, expected) in cases {
                func resolve(_ flags: NSEvent.ModifierFlags, typing: Bool = false) -> WorkspaceShortcut? {
                    WorkspaceShortcut.resolve(key, modifiers: flags, develop: develop, single: single,
                                              cropping: cropping, typing: typing)
                }
                let actual = resolve(modifiers)
                let context = "\(title) · \(key.debugDescription)"
                guard actual == expected else {
                    throw Failure("\(context) expected \(String(describing: expected)), got \(String(describing: actual))")
                }
                guard resolve(modifiers, typing: true) == nil else { throw Failure("\(context) intercepted text input") }
                guard resolve(modifiers.union(.control)) == nil else { throw Failure("\(context) intercepted Control") }
                if let actual {
                    guard WorkspaceShortcut(actual.command) == actual else {
                        throw Failure("\(context) lost command data in the Swift/Zig bridge")
                    }
                    if actual.allowsRepeat != repeats { throw Failure("\(context) incorrect key repeat policy") }
                }
            }
            print("PASS shortcuts · \(title)")
        }

        try routes("library and viewing modes", [
            ("g", .grid), ("e", .loupe), ("d", .develop), ("f", .full), ("l", .lights(1)),
            ("r", .crop), ("w", .balance), ("v", .mono), ("y", .compare), ("z", .zoom),
            (" ", .space), ("t", .toolbar), ("\t", .panels(all: false)), ("\u{1b}", .escape),
            ("j", .gridStyle), ("i", nil), ("\\", nil), ("", nil), ("?", nil),
            ("+1", nil), ("05", nil), ("d\u{301}", nil), ("📷", nil)
        ])
        try routes("Develop-only overlays", [("j", .clipping), ("i", .info), ("\\", .before)], develop: true, single: true)
        try routes("loupe ignores Develop overlays", [("j", nil), ("\\", nil)], single: true)
        try routes("Shift panels and reverse lights", [
            ("\t", .panels(all: true)), ("\u{19}", .panels(all: true)), ("L", .lights(-1)), ("D", nil), ("V", nil)
        ], .shift)
        try routes("Caps Lock keeps plain letter commands", [("D", .develop), ("P", .flag(.pick, advance: false))], .capsLock)
        try routes("F5 to F8 control workspace panels", [
            (String(UnicodeScalar(NSF5FunctionKey)!), .header), (String(UnicodeScalar(NSF6FunctionKey)!), .strip),
            (String(UnicodeScalar(NSF7FunctionKey)!), .sidebar), (String(UnicodeScalar(NSF8FunctionKey)!), .inspector)
        ], .function)

        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        for advance in [false, true] {
            let shift: NSEvent.ModifierFlags = advance ? .shift : []
            var culling: [Key] = (0...5).map { (String($0), .rate($0, advance: advance)) }
            culling += [("p", .flag(.pick, advance: advance)), ("x", .flag(.reject, advance: advance)),
                        ("u", .flag(.none, advance: advance)), ("6", nil), ("9", nil)]
            try routes(advance ? "cull and advance" : "cull in place", culling, shift)
            try routes(advance ? "extend selection" : "navigate", [
                (left, .navigate(-1, extend: advance)), (right, .navigate(1, extend: advance))
            ], shift.union([.numericPad, .function]), repeats: true)
        }

        try routes("swap crop aspect and accept crop", [("x", .swapCropAspect), ("\r", .acceptCrop)],
                   develop: true, single: true, cropping: true)
        try routes("keypad Enter accepts crop", [("\u{3}", .acceptCrop)], .numericPad,
                   develop: true, single: true, cropping: true)
        try routes("Shift protects crop shortcuts", [("X", nil), ("\r", nil), ("\u{3}", nil)], .shift,
                   develop: true, single: true, cropping: true)
        try routes("Return and Enter outside crop", [("\r", nil), ("\u{3}", nil)], develop: true, single: true)
        try routes("brackets step stars", [("[", .star(-1)), ("]", .star(1))], repeats: true)
        try routes("Command shortcuts never fall through to bare keys", [
            ("[", .rotate(-1)), ("]", .rotate(1)), ("a", .selectAll), ("u", .auto(whiteBalance: false)),
            ("r", .reveal), ("c", nil), ("v", nil), ("p", nil), ("x", nil), ("o", nil),
            ("n", nil), ("q", nil), ("z", nil), ("1", nil), (right, nil), ("+", nil)
        ], .command)
        try routes("Command-Shift edits and file actions", [
            ("I", .ingest), ("E", .export), ("C", .copy), ("V", .paste), ("R", .reset),
            ("U", .auto(whiteBalance: true)), ("P", nil), ("X", nil), ("1", nil)
        ], [.command, .shift])
        try routes("Command-Option module switching", [("1", .loupe), ("2", .develop), ("3", nil), ("+", nil)],
                   [.command, .option], develop: true, single: true)
        try routes("Sync Settings", [("S", .syncSettings)], [.command, .shift], develop: true, single: true)
        try routes("Immediate Sync", [("s", .syncImmediate)], [.command, .option], develop: true, single: true)
        try routes("Paste Settings from Previous", [("v", .pastePrevious)], [.command, .option], develop: true, single: true)
        try routes("Auto Sync", [("A", .autoSync)], [.command, .option, .shift], develop: true, single: true)
        try routes("Match Total Exposures in Develop", [("m", .matchTotalExposures)], [.command, .option, .shift],
                   develop: true, single: true)
        try routes("Match Total Exposures in Loupe", [("M", .matchTotalExposures)], [.command, .option, .shift],
                   single: true)
        try routes("Match Total Exposures in Grid", [("M", .matchTotalExposures)], [.command, .option, .shift])
        try routes("reserved modifier combinations", [("1", nil), ("2", nil), ("R", nil)], [.command, .option, .shift])
        try routes("Option protects other commands", [("x", nil), ("p", nil), ("1", nil), ("r", nil), ("+", nil)], .option)

        let signs = [("+", 1), ("=", 1), ("-", -1), ("−", -1), ("_", -1)]
        try routes("grid resizes thumbnails", signs.map { ($0.0, .resize($0.1)) }, repeats: true)
        try routes("loupe ignores bare size keys", signs.map { ($0.0, nil) }, single: true)
        try routes("Command magnifies instead of editing", signs.map { ($0.0, .magnify($0.1)) },
                   .command, develop: true, single: true)
        try routes("Develop adjusts selected slider", signs.map { ($0.0, .adjust($0.1, coarse: false, fine: false)) },
                   develop: true, single: true, repeats: true)
        try routes("Shift coarse adjustment", [("+", .adjust(1, coarse: true, fine: false)),
                                               ("_", .adjust(-1, coarse: true, fine: false))],
                   .shift, develop: true, single: true, repeats: true)
        try routes("Option fine adjustment", [("=", .adjust(1, coarse: false, fine: true)),
                                               ("-", .adjust(-1, coarse: false, fine: true))],
                   .option, develop: true, single: true, repeats: true)
        try routes("Option and Shift both reach the selected slider", [("+", .adjust(1, coarse: true, fine: true))],
                   [.option, .shift], develop: true, single: true, repeats: true)
        try routes("modified signs do not resize the grid", [("=", nil), ("-", nil)], [.command, .shift])
        try routes("Command plus on a shifted keyboard", [("+", .magnify(1)), ("=", .magnify(1))],
                   [.command, .shift], single: true)

        // AppKit needs a logged-in WindowServer session to resolve the active keyboard layout.
        guard CGSessionCopyCurrentDictionary() != nil else {
            print("SKIP synthetic events · no macOS GUI session")
            return
        }
        func event(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                            timestamp: 0, windowNumber: 0, context: nil,
                                            characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: false, keyCode: code) else {
                throw Failure("Could not create synthetic key event \(code)")
            }
            return key
        }
        let events: [(UInt16, String, NSEvent.ModifierFlags, WorkspaceShortcut)] = [
            (123, left, [.numericPad, .function], .navigate(-1, extend: false)),
            (124, right, [.numericPad, .function, .shift], .navigate(1, extend: true)),
            (96, String(UnicodeScalar(NSF5FunctionKey)!), .function, .header),
            (97, String(UnicodeScalar(NSF6FunctionKey)!), .function, .strip),
            (98, String(UnicodeScalar(NSF7FunctionKey)!), .function, .sidebar),
            (100, String(UnicodeScalar(NSF8FunctionKey)!), .function, .inspector)
        ]
        for (code, characters, flags, action) in events {
            let key = try event(code, characters, flags)
            let input = WorkspaceShortcut.input(key)
            try expect(input == characters && input.flatMap { WorkspaceShortcut.resolve($0, modifiers: flags) } == action,
                       "AppKit preserves \(action) on key code \(code)")
        }
        let shifted = try event(18, "!", .shift)
        if shifted.characters(byApplyingModifiers: []) == "1" {
            let input = WorkspaceShortcut.input(shifted)
            try expect(input == "1" && input.flatMap { WorkspaceShortcut.resolve($0, modifiers: .shift) } == .rate(1, advance: true),
                       "AppKit normalizes Shift+1 before rating and advancing")
        } else {
            print("SKIP synthetic Shift+1 · current layout has no 1 at key code 18")
        }
    }
}
