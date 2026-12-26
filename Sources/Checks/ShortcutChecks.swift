import AppKit
import Grain

extension Checks {
    @MainActor static func shortcutChecks() throws {
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let functions = (NSF5FunctionKey...NSF8FunctionKey).map { String(UnicodeScalar($0)!) }
        enum Place { case grid, loupe, develop, crop }
        func resolve(_ key: String, _ flags: NSEvent.ModifierFlags, _ place: Place, typing: Bool = false) -> WorkspaceShortcut? {
            WorkspaceShortcut.resolve(key, modifiers: flags, develop: place == .develop || place == .crop,
                                      single: place != .grid, cropping: place == .crop, typing: typing)
        }
        // Every command the app has, by the key a photographer presses.
        let table: [(String, NSEvent.ModifierFlags, Place, WorkspaceShortcut?)] = [
            ("g", [], .grid, .grid), ("e", [], .grid, .loupe), ("D", .capsLock, .grid, .develop), ("f", [], .grid, .full),
            ("1", [.command, .option], .develop, .loupe), ("2", [.command, .option], .loupe, .develop),
            ("l", [], .grid, .lights(1)), ("L", .shift, .grid, .lights(-1)), ("r", [], .grid, .crop),
            ("w", [], .grid, .balance), ("v", [], .grid, .mono), ("y", [], .grid, .compare), ("z", [], .grid, .zoom),
            (" ", [], .grid, .space), ("t", [], .grid, .toolbar), ("\u{1b}", [], .grid, .escape),
            ("\t", [], .grid, .panels(all: false)), ("\u{19}", .shift, .grid, .panels(all: true)),
            ("j", [], .grid, .gridStyle), ("j", [], .develop, .clipping), ("i", [], .loupe, .info), ("\\", [], .develop, .before),
            (functions[0], .function, .grid, .header), (functions[1], .function, .grid, .strip),
            (functions[2], .function, .grid, .sidebar), (functions[3], .function, .grid, .inspector),
            (left, [], .grid, .navigate(-1, extend: false)), (right, .shift, .grid, .navigate(1, extend: true)),
            ("0", [], .grid, .rate(0, advance: false)), ("5", .shift, .grid, .rate(5, advance: true)),
            ("p", [], .grid, .flag(.pick, advance: false)), ("X", .shift, .grid, .flag(.reject, advance: true)),
            ("u", [], .grid, .flag(.none, advance: false)), ("[", [], .grid, .star(-1)), ("]", [], .grid, .star(1)),
            ("x", [], .crop, .swapCropAspect), ("\r", [], .crop, .acceptCrop), ("\u{3}", .numericPad, .crop, .acceptCrop),
            ("[", .command, .grid, .rotate(-1)), ("]", .command, .grid, .rotate(1)), ("a", .command, .grid, .selectAll),
            ("r", .command, .grid, .reveal), ("u", .command, .grid, .auto(whiteBalance: false)),
            ("U", [.command, .shift], .grid, .auto(whiteBalance: true)), ("I", [.command, .shift], .grid, .ingest),
            ("E", [.command, .shift], .grid, .export), ("C", [.command, .shift], .grid, .copy),
            ("V", [.command, .shift], .grid, .paste), ("R", [.command, .shift], .grid, .reset),
            ("S", [.command, .shift], .develop, .syncSettings), ("s", [.command, .option], .develop, .syncImmediate),
            ("v", [.command, .option], .develop, .pastePrevious), ("A", [.command, .option, .shift], .develop, .autoSync),
            ("M", [.command, .option, .shift], .grid, .matchTotalExposures),
            ("+", [], .grid, .resize(1)), ("−", [], .grid, .resize(-1)),
            ("=", .command, .loupe, .magnify(1)), ("-", .command, .develop, .magnify(-1)),
            ("+", .shift, .develop, .adjust(1, coarse: true, fine: false)),
            ("-", .option, .develop, .adjust(-1, coarse: false, fine: true)),
            ("x", .command, .grid, nil), ("+1", [], .grid, nil), ("d\u{301}", [], .grid, nil)
        ]
        for (key, flags, place, expected) in table {
            let actual = resolve(key, flags, place)
            guard actual == expected else {
                throw Failure("\(key.debugDescription) in \(place) expected \(String(describing: expected)), got \(String(describing: actual))")
            }
        }

        var reachable = Set<UInt8>()
        for key in (1...126).map({ String(UnicodeScalar(UInt8($0))) }) + [left, right] + functions {
            for bits in 0..<8 {
                var flags: NSEvent.ModifierFlags = []
                if bits & 1 != 0 { flags.insert(.command) }
                if bits & 2 != 0 { flags.insert(.shift) }
                if bits & 4 != 0 { flags.insert(.option) }
                for place in [Place.grid, .loupe, .develop, .crop] {
                    guard resolve(key, flags, place, typing: true) == nil, resolve(key, flags.union(.control), place) == nil else {
                        throw Failure("\(key.debugDescription) intercepted text input or Control")
                    }
                    guard let shortcut = resolve(key, flags, place) else { continue }
                    guard WorkspaceShortcut(shortcut.command) == shortcut else {
                        throw Failure("\(shortcut) lost data between Swift and Zig")
                    }
                    reachable.insert(shortcut.command.action.rawValue)
                }
            }
        }
        try expect(reachable == Set(table.compactMap { $0.3.map { $0.command.action.rawValue } }),
                   "every shortcut runs its own command and never intercepts typing or Control")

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
