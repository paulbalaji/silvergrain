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
        try checkBasicReset(root)
        print("PASS Basic group resets, Auto Sync, Undo and Redo")
        try checkSettings(root)
        print("PASS selective Copy, Paste, Sync and Previous across cameras, Undo and Redo")
        try checkRelink(library.catalogue, root: root)
        print("PASS tracked folder review, cancellation and selection")
        print("PASS Locate Original preserves undo and redo across moves, reused paths and virtual copies")
        try checkFolders(root: root)
        print("PASS folder tree, scope filters, selection, verified moves and project isolation")
        print(try checkSliderMetal() ? "PASS Metal slider pixel readback" : "SKIP no Metal device")
        return 0
    } catch {
        print("FAIL \(error.localizedDescription)")
        return 1
    }
}

func workspacePhoto(_ url: URL, bytes: Data, camera: String = "") throws -> Photo {
    let record: [String: Any] = [
        "url": url.absoluteString, "digest": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
        "width": 1, "height": 1, "camera": camera, "lens": "", "capture": "2026:04:20 05:12:09", "settings": "",
        "tags": [], "focus": 0, "correctable": false, "flag": "none", "rating": 0, "photographer": "",
        "albums": ["Set"], "edits": try JSONSerialization.jsonObject(with: JSONEncoder().encode(Edits()))
    ]
    return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
}

@MainActor private func checkBasicReset(_ root: URL) throws {
    let catalogue = try Catalogue(at: root.appending(path: "Basic"))
    var first = try workspacePhoto(root.appending(path: "first.jpg"), bytes: Data([1]))
    first.edits.exposure = 1
    first.edits.tint = 20
    first.edits.vibrance = 0.15
    var second = try workspacePhoto(root.appending(path: "second.jpg"), bytes: Data([2]))
    second.edits.basic = BasicEdits()
    second.edits.basic?.shadows = 40
    second.edits.basic?.clarity = 12
    second.edits.warmth = 500
    try catalogue.save([first, second])
    let lib = try Library(catalogue: catalogue)
    let undo = UndoManager()
    undo.groupsByEvent = false
    lib.undo = undo
    lib.select(first)
    lib.selected = [first.id, second.id]
    lib.send(.develop)
    func reset(_ group: BasicGroup) {
        undo.beginUndoGrouping()
        lib.resetBasic(group)
        undo.endUndoGrouping()
    }
    reset(.tone)
    guard lib.active?.edits.exposure == 0, lib.active?.edits.tint == 20,
          lib.photos.first(where: { $0.id == second.id })?.edits == second.edits else {
        throw Failure("Tone reset affected the wrong controls or recipients")
    }
    // The active photo is neutral now. Only the second photo should change.
    lib.autoSync = true
    let prior = lib.photos.map(\.edits)
    reset(.tone)
    var expected = second.edits
    expected.basic?.shadows = 0
    let after = lib.photos.map(\.edits)
    guard lib.photos.first(where: { $0.id == second.id })?.edits == expected,
          lib.history[first.id]?.count == 1, try catalogue.load().map(\.edits) == after else {
        throw Failure("Auto Sync missed a secondary-only Tone adjustment")
    }
    // An explicit empty group would itself add an undo step.
    undo.groupsByEvent = true
    lib.resetBasic(.tone)
    guard undo.groupingLevel == 0 else { throw Failure("Neutral reset registered a change") }
    undo.undo()
    guard lib.photos.map(\.edits) == prior else { throw Failure("No-op reset added an undo step") }
    undo.redo()
    guard lib.photos.map(\.edits) == after else { throw Failure("Group reset redo") }
    // Both photos now have different Presence adjustments.
    undo.groupsByEvent = false
    reset(.presence)
    guard lib.photos.allSatisfy({ $0.edits.vibrance == nil && $0.edits.basic == nil }),
          lib.active?.edits.tint == 20 else { throw Failure("Presence reset across selection") }
    undo.undo()
    guard lib.photos.map(\.edits) == after else { throw Failure("One undo must restore both photos") }
}

@MainActor private func checkSettings(_ root: URL) throws {
    let catalogue = try Catalogue(at: root.appending(path: "Settings"))
    var source = try workspacePhoto(root.appending(path: "a.jpg"), bytes: Data([1]), camera: "A")
    source.edits.exposure = 1
    source.edits.tint = 12
    source.edits.crop = .square
    var target = try workspacePhoto(root.appending(path: "b.jpg"), bytes: Data([2]), camera: "B")
    target.edits.crop = .portrait
    target.rating = 3
    var sibling = try workspacePhoto(root.appending(path: "c.jpg"), bytes: Data([3]), camera: "A")
    sibling.edits.warmth = 250
    try catalogue.save([source, target, sibling])
    let lib = try Library(catalogue: catalogue)
    let undo = UndoManager()
    lib.undo = undo
    func checkBatch(_ action: () -> Void, expected: [Edits]) throws {
        let prior = lib.photos.map(\.edits), selection = lib.selected, current = lib.current
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
        undo.groupsByEvent = true
        action()
        guard undo.groupingLevel == 0, lib.photos.map(\.edits) == expected,
              lib.selected == selection, lib.current == current else { throw Failure("Batch targeting or no-op") }
        undo.undo()
        guard lib.photos.map(\.edits) == prior, try catalogue.load().map(\.edits) == prior else {
            throw Failure("Batch Undo")
        }
        undo.redo()
        guard lib.photos.map(\.edits) == expected, try catalogue.load().map(\.edits) == expected,
              lib.photos.map(\.rating) == [0, 3, 0] else { throw Failure("Batch Redo") }
    }

    lib.select(source)
    lib.send(.develop)
    lib.beginSettings(.copySettings)
    lib.confirmSettings([.exposure])
    lib.selected = [target.id, sibling.id]
    lib.beginSettings(.syncSettings)
    guard lib.sheet == nil else { throw Failure("Unselected source offered for Sync") }
    lib.selected = [source.id, target.id, sibling.id]
    lib.beginSettings(.syncSettings)
    lib.cancelPresentation()
    lib.confirmSettings([.crop])
    guard lib.previousPhoto == nil, lib.copyGroups == [.exposure], !undo.canUndo else { throw Failure("Cancel Sync") }
    lib.beginSettings(.syncSettings)
    lib.selected.remove(sibling.id)
    lib.confirmSettings([.crop])
    guard lib.error != nil, lib.sheet == nil, !undo.canUndo else { throw Failure("Sync redirected to new targets") }
    lib.cancelPresentation()
    lib.selected.insert(sibling.id)
    var b = target.edits, c = sibling.edits
    b.tint = 12
    c.tint = 12
    c.warmth = 0
    try checkBatch({
        lib.beginSettings(.syncSettings)
        lib.confirmSettings([.whiteBalance])
    }, expected: [source.edits, b, c])
    guard lib.copyGroups == [.whiteBalance], lib.sheet == nil else { throw Failure("Remember Sync choices") }
    undo.undo()
    // Immediate Sync reads the active photo and last confirmed selection of
    // fields, independent of both the clipboard and a cancelled picker.
    lib.current = sibling.id
    lib.beginSettings(.syncSettings)
    lib.cancelPresentation()
    var fromSibling = source.edits, second = target.edits
    fromSibling.warmth = 250
    fromSibling.tint = nil
    second.warmth = 250
    try checkBatch(lib.syncImmediately, expected: [fromSibling, second, sibling.edits])
    guard lib.sheet == nil, lib.copied?.groups == [.exposure] else { throw Failure("Immediate Sync clipboard") }
    undo.undo()
    lib.select(source)
    lib.selected = [source.id, target.id, sibling.id]
    try checkBatch(lib.syncImmediately, expected: [source.edits, b, c])
    lib.select(target)
    lib.selected.insert(sibling.id)
    b.exposure = 1
    try checkBatch(lib.paste, expected: [source.edits, b, c])
    undo.undo()
    lib.autoSync = true
    c.exposure = 1
    try checkBatch(lib.paste, expected: [source.edits, b, c])
    undo.undo()
    lib.autoSync = false
    lib.send(.grid)
    let gridEdits = lib.photos.map(\.edits)
    lib.syncImmediately()
    guard lib.photos.map(\.edits) == gridEdits else { throw Failure("Immediate Sync outside Develop") }
    try checkBatch(lib.paste, expected: [source.edits, b, c])
    lib.select(sibling)
    lib.select(source)
    lib.send(.develop)
    lib.select(source)
    guard lib.previousPhoto?.id == target.id else { throw Failure("Previous counted Grid or repeated views") }
    try checkBatch(lib.applyPrevious, expected: [b, b, c])
    lib.selected.insert(target.id)
    lib.beginSettings(.copySettings)
    lib.current = target.id
    lib.confirmSettings([.crop])
    guard lib.error != nil, lib.copied?.groups == [.exposure] else { throw Failure("Copy changed source") }
    lib.cancelPresentation()
    lib.select(source)
    lib.beginSettings(.copySettings)
    undo.undo()
    lib.confirmSettings([.crop])
    guard lib.error != nil, lib.copied?.groups == [.exposure] else { throw Failure("Copy accepted stale edits") }
}

@MainActor private func checkRelink(_ catalogue: Catalogue, root: URL) throws {
    let missing = root.appending(path: "missing.dng")
    let moved = root.appending(path: "renamed.dng").resolvingSymlinksInPath()
    let final = root.appending(path: "final.dng").resolvingSymlinksInPath()
    let data = Data("synthetic original".utf8)
    try data.write(to: moved)
    let master = try workspacePhoto(missing, bytes: data)
    let capture = master.capture
    var copy = master
    copy.virtualCopy = "proof"
    var duplicate = try workspacePhoto(root.appending(path: "second/missing.dng"), bytes: data)
    duplicate.rating = 2
    let other = try workspacePhoto(root.appending(path: "other.dng"), bytes: Data("other".utf8))
    try catalogue.save([master, copy, duplicate, other])
    let watched = duplicate.url.deletingLastPathComponent()
    try catalogue.saveTrackedFolders([watched])
    let library = try Library(catalogue: catalogue)
    let undo = UndoManager()
    library.undo = undo
    let initialSelection = library.selected
    library.newPhotos = [moved]
    library.reviewNewPhotos()
    let grid = ImportSelection()
    grid.review(library.reviewAdditions, folderCount: 1)
    guard library.sheet == .ingest, grid.selectedFiles == [moved] else { throw Failure("Review new photos") }
    library.cancelPresentation()
    library.locateFolder(watched)
    guard library.sheet == .findOriginals, library.locatingFolder == watched, !library.reviewingMoves else {
        throw Failure("Locate Folder opened the wrong review")
    }
    library.cancelPresentation()
    guard library.locatingFolder == nil, try catalogue.trackedFolders() == [watched] else {
        throw Failure("Cancelling Locate Folder changed the watch")
    }
    library.possibleMoves = [master]
    library.reviewMoves()
    guard library.sheet == .findOriginals, library.reviewingMoves, library.reviewAdditions.isEmpty else {
        throw Failure("Review possible moves")
    }
    library.cancelPresentation()
    guard !library.reviewingMoves, library.selected == initialSelection, !undo.canUndo else {
        throw Failure("Cancelled folder review changed the workspace")
    }
    library.showOriginalIssues([missing: .offline, other.url: .changed])
    library.scope = .unavailable
    guard library.unavailableCount == 3, library.visible.map(\.id) == [master.id, copy.id, other.id],
          library.issue(for: copy) == .offline, library.issue(for: duplicate) == nil, !undo.canUndo else {
        throw Failure("Unavailable filter lost family identity")
    }
    library.showOriginalIssues([missing: .offline])
    library.scope = .album("Set")
    library.select(copy, modifiers: .command)
    undo.groupsByEvent = false
    func edit(_ ids: Set<String>, _ action: (inout Photo) -> Void) {
        undo.beginUndoGrouping()
        library.change(ids, action)
        undo.endUndoGrouping()
    }
    edit([other.id]) { $0.rating = 5 }
    edit([master.id, copy.id, duplicate.id]) { $0.albums.insert("Batch") }
    edit([master.id]) { TimeCorrection.shift(seconds: 60).apply(to: &$0) }
    edit([copy.id]) { $0.edits.exposure = 1 }
    library.scope = .unavailable
    let family = try catalogue.relink(copy, to: moved)
    library.applyRelinks([missing: family])
    guard library.unavailableCount == 0, library.scope == .all, undo.canUndo, library.selected == Set(family.map(\.id)),
          library.selection.count == 2, library.selection.allSatisfy({ $0.url == moved }),
          let active = library.active, active.virtualCopy == "proof", active.edits.exposure == 1,
          library.history[active.id] == [Edits()], library.history[copy.id] == nil else {
        throw Failure("Stale workspace after relink")
    }

    // A different row with identical bytes now occupies the master's first path.
    try data.write(to: missing)
    library.applyRelinks([duplicate.url: try catalogue.relink(duplicate, to: missing)])
    library.ordering = .rating
    undo.undo()
    guard undo.canRedo, library.active?.edits.exposure == 0 else { throw Failure("Undo after first move") }
    try FileManager.default.moveItem(at: moved, to: final)
    let wrong = root.appending(path: "wrong.dng")
    try Data("mismatched bytes".utf8).write(to: wrong)
    guard (try? catalogue.relink(active, to: wrong)) == nil, undo.canUndo, undo.canRedo else {
        throw Failure("Failed move changed the catalogue or history")
    }
    library.applyRelinks([moved: try catalogue.relink(active, to: final)])

    // Check both memory and SQLite after each operation. A stale snapshot can
    // otherwise appear to work until the next launch or recreate a missing row.
    func check(_ step: Int) throws {
        let batch = step >= 2
        for rows in [library.photos, try catalogue.load()] {
            guard library.error == nil, rows.map(\.url) == [final, final, missing, other.url],
                  rows.map(\.virtualCopy) == [nil, "proof", nil, nil],
                  rows.map(\.rating) == [0, 0, 2, step >= 1 ? 5 : 0],
                  rows.map({ $0.albums.contains("Batch") }) == [batch, batch, batch, false],
                  rows.map(\.displayCapture) == [step >= 3 ? "2026:04:20 05:13:09" : capture, capture, capture, capture],
                  rows.map(\.edits.exposure) == [0, step >= 4 ? 1 : 0, 0, 0],
                  library.current == rows[1].id, library.selected == [rows[0].id, rows[1].id]
            else { throw Failure("Relinked undo state at step \(step)") }
        }
    }
    try check(3)
    guard undo.canRedo else { throw Failure("Second move discarded pending redo") }
    undo.redo()
    try check(4)
    for step in (0..<4).reversed() { undo.undo(); try check(step) }
    guard !undo.canUndo else { throw Failure("Relink registered a path undo") }
    for step in 1...4 { undo.redo(); try check(step) }
    undo.undo()
    guard undo.canUndo, undo.canRedo else { throw Failure("Expected both histories before project switch") }

    // The batch transaction is exercised in FolderRecoveryChecks. Apply two
    // committed families together here with a virtual copy active and Redo pending.
    library.select(other, modifiers: .command)
    guard let proof = library.photos.first(where: { $0.virtualCopy == "proof" }) else {
        throw Failure("Missing proof before batch update")
    }
    library.current = proof.id
    let archive = root.appending(path: "archive.dng").resolvingSymlinksInPath()
    let extra = root.appending(path: "extra.dng").resolvingSymlinksInPath()
    try FileManager.default.moveItem(at: final, to: archive)
    try Data("other".utf8).write(to: extra)
    let history = library.history[proof.id]
    library.applyRelinks([final: try catalogue.relink(proof, to: archive),
                          other.url: try catalogue.relink(other, to: extra)])
    guard let activeCopy = library.active, activeCopy.url == archive, activeCopy.virtualCopy == "proof",
          library.selected == [archive.path, activeCopy.id, extra.path],
          history != nil, library.history[activeCopy.id] == history, library.history[proof.id] == nil else {
        throw Failure("Batch recovery lost selection or Develop history")
    }
    undo.redo()
    guard library.active?.edits.exposure == 1,
          try catalogue.load().map(\.url) == [archive, archive, missing, extra] else {
        throw Failure("Batch Redo restored stale paths")
    }
    undo.undo()

    let home = root.appending(path: "isolated")
    let previous = ProcessInfo.processInfo.environment["SILVERGRAIN_HOME"]
    guard setenv("SILVERGRAIN_HOME", home.path, 1) == 0 else { throw Failure("Cannot isolate project") }
    defer {
        if let previous { setenv("SILVERGRAIN_HOME", previous, 1) }
        else { unsetenv("SILVERGRAIN_HOME") }
    }
    let projects = Projects(library: library)
    library.scope = .folder(archive.deletingLastPathComponent().path)
    library.includeSubfolders = false
    projects.open(nil)
    guard let next = projects.library, next.photos.isEmpty, !undo.canUndo, !undo.canRedo else {
        throw Failure("Relink history escaped the project")
    }
    guard next.scope == .all, next.includeSubfolders, next.folderRows.isEmpty, next.selected.isEmpty else {
        throw Failure("Folder browser state escaped the project")
    }
}
