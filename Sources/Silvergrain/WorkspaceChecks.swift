import Foundation
import CryptoKit
import Grain
import GrainZig

// Exercise the packaged executable and its native bridges without opening
// the user's projects, restoring windows or starting the import observers.
@_cdecl("sg_macos_check")
@MainActor public func checkMacHost() -> Int32 {
    do {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try Library(catalogue: Catalogue(at: root))
        func key(_ input: String) throws {
            guard let action = WorkspaceShortcut.resolve(input, develop: library.develop,
                single: library.develop || library.loupe, cropping: library.cropTool),
                library.send(action) else { throw Failure("Unhandled key \(input)") }
        }
        try key("d")
        guard library.develop, !sg_mark_selection(library.workspace) else { throw Failure("Develop") }
        try key("r")
        guard library.cropTool, library.workspace.inspector else { throw Failure("Crop") }
        try key("w")
        guard library.sampling, !library.cropTool else { throw Failure("White balance") }
        try key("y")
        guard library.compare, library.send(.panels(all: true)),
              !library.workspace.strip, !library.workspace.sidebar else { throw Failure("Compare and panels") }
        try key("g")
        guard !library.develop, !library.sampling, !library.compare,
              sg_mark_selection(library.workspace), !library.send(.copy) else { throw Failure("Grid") }
        print("PASS packaged Zig workspace, macOS shortcuts and temporary SQLite catalogue")
        try checkRelink(library.catalogue, root: root)
        print("PASS Locate Original updates selection, virtual copies, history and undo")
        print(try checkSliderMetal() ? "PASS Metal slider pixel readback" : "SKIP no Metal device")
        return 0
    } catch {
        print("FAIL \(error.localizedDescription)")
        return 1
    }
}

@MainActor private func checkRelink(_ catalogue: Catalogue, root: URL) throws {
    let missing = root.appending(path: "missing.dng")
    let moved = root.appending(path: "renamed.dng").resolvingSymlinksInPath()
    let data = Data("synthetic original".utf8)
    try data.write(to: moved)
    let record: [String: Any] = [
        "url": missing.absoluteString, "digest": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
        "width": 1, "height": 1, "camera": "", "lens": "", "capture": "", "settings": "",
        "tags": [], "focus": 0, "correctable": false, "flag": "none", "rating": 0, "photographer": "",
        "albums": ["Set"], "edits": try JSONSerialization.jsonObject(with: JSONEncoder().encode(Edits()))
    ]
    let master = try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
    var copy = master
    copy.virtualCopy = "proof"
    try catalogue.save([master, copy])
    let library = try Library(catalogue: catalogue)
    let undo = UndoManager()
    library.undo = undo
    library.scope = .album("Set")
    library.select(copy, modifiers: .command)
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    library.change([copy.id]) { $0.edits.exposure = 1 }
    undo.endUndoGrouping()
    guard undo.canUndo else { throw Failure("No undo before relink") }
    let family = try catalogue.relink(copy, to: moved)
    library.applyRelink(from: missing, family: family)
    guard !undo.canUndo, library.selected == Set(family.map(\.id)),
          library.selection.count == 2, library.selection.allSatisfy({ $0.url == moved }),
          let active = library.active, active.virtualCopy == "proof", active.edits.exposure == 1,
          library.history[active.id] == [Edits()], library.history[copy.id] == nil else {
        throw Failure("Stale workspace after relink")
    }
}
