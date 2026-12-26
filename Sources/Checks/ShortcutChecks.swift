import AppKit
import Grain

extension Checks {
    @MainActor static func shortcutChecks() throws {
        // Zig tests the key map. This covers what the Swift side adds to it.
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let keys = (1...126).map { String(UnicodeScalar(UInt8($0))) } +
            [left, right] + (NSF5FunctionKey...NSF8FunctionKey).map { String(UnicodeScalar($0)!) }
        var resolved = 0
        for key in keys {
            for bits in 0..<64 {
                var flags: NSEvent.ModifierFlags = []
                if bits & 1 != 0 { flags.insert(.command) }
                if bits & 2 != 0 { flags.insert(.shift) }
                if bits & 4 != 0 { flags.insert(.option) }
                func resolve(_ flags: NSEvent.ModifierFlags, typing: Bool = false) -> WorkspaceShortcut? {
                    WorkspaceShortcut.resolve(key, modifiers: flags, develop: bits & 8 != 0, single: bits & 16 != 0,
                                              cropping: bits & 32 != 0, typing: typing)
                }
                guard resolve(flags, typing: true) == nil, resolve(flags.union(.control)) == nil else {
                    throw Failure("\(key.debugDescription) intercepted text input or Control")
                }
                guard let action = resolve(flags) else { continue }
                guard WorkspaceShortcut(action.command) == action else {
                    throw Failure("\(action) lost data between Swift and Zig")
                }
                resolved += 1
            }
        }
        try expect(resolved > 0, "shortcuts survive the Zig bridge and never intercept typing or Control")
        for (key, flags, action) in [
            ("x", [], .flag(.reject, advance: false)), ("P", .capsLock, .flag(.pick, advance: false)),
            ("5", .shift, .rate(5, advance: true)), ("x", .command, nil), ("R", [.command, .shift], .reset),
            ("+1", [], nil), ("d\u{301}", [], nil)
        ] as [(String, NSEvent.ModifierFlags, WorkspaceShortcut?)] {
            try expect(WorkspaceShortcut.resolve(key, modifiers: flags) == action, "shortcut \(key.debugDescription)")
        }
        try expect(WorkspaceShortcut.resolve("x", develop: true, single: true, cropping: true) == .swapCropAspect,
                   "X swaps the crop aspect instead of rejecting the photo")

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
                       "AppKit normalises Shift+1 before rating and advancing")
        } else {
            print("SKIP synthetic Shift+1 · current layout has no 1 at key code 18")
        }
    }
}
