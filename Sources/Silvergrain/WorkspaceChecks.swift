import Foundation
import CryptoKit
import Grain
import GrainZig
import SwiftUI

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
        try checkOriginalTIFFSelection(root)
        print("PASS single-photo ProRAW, GR III, Leica Q3, Nikon ZR, 5D Mark IV and Sony α7 IV TIFF selection")
        try checkDetailReset(root)
        print("PASS explicit RAW detail resets, Auto Sync, Undo and Redo")
        try checkMixers(root)
        print("PASS Colour Mixer and B&W Mix targets, profile changes and resets")
        try checkSettings(root)
        print("PASS named subsets, selective Copy, Paste, Sync and Previous across cameras, Undo and Redo")
        try checkCrop(root)
        print("PASS staged Crop, aspect swap, Cancel, Enter, selection, Auto Sync and Undo")
        try checkExposureMatch(root)
        print("PASS Match Total Exposures in Library and Develop, mixed cameras, skips and one-step Undo")
        try checkRelink(library.catalogue, root: root)
        print("PASS tracked folder review, cancellation and selection")
        print("PASS Locate Original preserves undo and redo across moves, reused paths and virtual copies")
        try checkFolders(root: root)
        print("PASS folder tree, scope filters, selection, verified moves and project isolation")
        print(try checkPointer() ? "PASS drag pointers across sliders, release, sheets, focus loss and removal" : "SKIP drag pointers · no macOS GUI session")
        print(try checkSliderMetal() ? "PASS Metal slider pixel readback" : "SKIP no Metal device")
        return 0
    } catch {
        print("FAIL \(error.localizedDescription)")
        return 1
    }
}

private final class PointerWindow: NSWindow {
    var key = true
    var mouse = CGPoint(x: -10, y: -10)
    override var isKeyWindow: Bool { key }
    override var mouseLocationOutsideOfEventStream: NSPoint { mouse }
}

// The window is never shown. It only says where the mouse is and whether it is active.
@MainActor private func checkPointer() throws -> Bool {
    guard CGSessionCopyCurrentDictionary() != nil else { return false }
    _ = NSApplication.shared
    let window = PointerWindow(contentRect: CGRect(x: 0, y: 0, width: 80, height: 40), styleMask: .borderless,
                               backing: .buffered, defer: false)
    func add(_ y: CGFloat) -> PointerView {
        let view = PointerView()
        view.frame = CGRect(x: 0, y: y, width: 80, height: 20)
        window.contentView?.addSubview(view)
        return view
    }
    func expect(_ cursor: NSCursor, _ step: String) throws {
        guard NSCursor.current === cursor else { throw Failure("Pointer after \(step)") }
    }
    let first = add(0), second = add(20), away = window.mouse, event = NSEvent()
    NSCursor.arrow.set()
    first.show(.resizeLeftRight, held: false)
    second.show(.resizeLeftRight, held: false)
    try expect(.arrow, "a view appeared away from the mouse")

    window.mouse = CGPoint(x: 40, y: 10)
    first.mouseEntered(with: event)
    try expect(.resizeLeftRight, "entering a slider")
    window.mouse = CGPoint(x: 40, y: 30)
    second.mouseEntered(with: event)
    first.mouseExited(with: event)
    try expect(.resizeLeftRight, "a late exit from the slider before")
    window.mouse = away
    second.mouseExited(with: event)
    try expect(.arrow, "leaving a slider")

    first.show(.closedHand, held: true)
    first.mouseExited(with: event)
    try expect(.closedHand, "dragging outside")
    window.mouse = CGPoint(x: 40, y: 30)
    second.mouseEntered(with: event)
    try expect(.closedHand, "dragging over another slider")
    window.mouse = away
    first.show(.openHand, held: false)
    try expect(.arrow, "release")

    first.show(.closedHand, held: true)
    first.show(nil, held: false)
    try expect(.arrow, "a sheet disabled the drag")

    first.show(.closedHand, held: true)
    window.key = false
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    try expect(.arrow, "the window lost focus in a drag")
    first.mouseMoved(with: event)
    try expect(.arrow, "a move in an inactive window")
    window.key = true
    first.mouseMoved(with: event)
    try expect(.closedHand, "the drag resumed")
    first.removeFromSuperview()
    try expect(.arrow, "the view went away in a drag")
    return true
}

func workspacePhoto(_ url: URL, bytes: Data, camera: String = "", width: Int = 1, height: Int = 1) throws -> Photo {
    let record: [String: Any] = [
        "url": url.absoluteString, "digest": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
        "width": width, "height": height, "camera": camera, "lens": "", "capture": "2026:04:20 05:12:09", "settings": "",
        "tags": [], "focus": 0, "correctable": false, "flag": "none", "rating": 0, "photographer": "",
        "albums": ["Set"], "edits": try JSONSerialization.jsonObject(with: JSONEncoder().encode(Edits()))
    ]
    return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: record))
}

@MainActor private func checkCrop(_ root: URL) throws {
    let catalogue = try Catalogue(at: root.appending(path: "Crop"))
    var first = try workspacePhoto(root.appending(path: "crop-a.jpg"), bytes: Data([1]))
    first.edits.crop = .classic
    var second = try workspacePhoto(root.appending(path: "crop-b.jpg"), bytes: Data([2]))
    second.edits.crop = .portrait
    second.edits.centerY = 0.3
    second.edits.turns = 2
    second.edits.exposure = -1
    var imported = try workspacePhoto(root.appending(path: "crop-c.jpg"), bytes: Data([3]))
    imported.edits.framing = CropFraming(rect: [0.1, 0.1, 0.9, 0.9], angle: 5)
    let original = [first, second, imported].map(\.edits)
    try catalogue.save([first, second, imported])
    let lib = try Library(catalogue: catalogue)
    let undo = UndoManager()
    lib.undo = undo
    lib.select(first)
    lib.send(.develop)
    func key(_ input: String) throws {
        guard let action = WorkspaceShortcut.resolve(input, develop: lib.develop, single: true, cropping: lib.cropTool),
              lib.send(action) else { throw Failure("Unhandled crop key \(input)") }
    }

    try key("r")
    try key("x")
    guard lib.cropTool, lib.cropPreview(first).edits.crop == .classicPortrait, lib.active?.flag == Flag.none,
          lib.photos.map(\.edits) == original else { throw Failure("Crop swap escaped staging") }
    try key("\u{1b}")
    guard !lib.cropTool, lib.cropEdits == first.edits, !undo.canUndo else { throw Failure("Cancel changed crop") }

    try key("r")
    try key("x")
    lib.select(second)
    try key("\r")
    guard !lib.cropTool, lib.photos.map(\.edits) == original, !undo.canUndo else { throw Failure("Redirected pending crop") }
    lib.select(imported)
    try key("r")
    try key("x")
    guard !lib.canSwapCropAspect, lib.cropEdits == imported.edits, lib.cropEdits.framing != nil else {
        throw Failure("Swap replaced imported framing")
    }
    try key("\r")
    guard !undo.canUndo, try catalogue.load().map(\.edits) == original else { throw Failure("Unchanged crop committed") }

    lib.select(first)
    undo.groupsByEvent = false
    for accept in [false, true] {
        try key("r")
        try key("x")
        let active = lib.photos[0]
        var tone = active.edits
        tone.exposure = accept ? 1 : 0.5
        undo.beginUndoGrouping()
        lib.commit(active, tone)
        undo.endUndoGrouping()
        guard lib.cropPreview(lib.photos[0]).edits.exposure == tone.exposure else { throw Failure("Stale crop preview") }
        if accept {
            undo.beginUndoGrouping()
            try key("\r")
            undo.endUndoGrouping()
            tone.crop = .classicPortrait
        } else {
            try key("\u{1b}")
        }
        guard !lib.cropTool, lib.active?.edits == tone else { throw Failure("Crop overwrote a tone edit") }
    }
    undo.undo()
    guard lib.active?.edits.exposure == 1, lib.active?.edits.crop == .classic else { throw Failure("Enter crop Undo") }
    undo.removeAllActions()
    lib.selected = [first.id, second.id]
    lib.autoSync = true
    let prior = lib.photos.map(\.edits)
    try key("r")
    try key("x")
    lib.cropEdits.centerX = 0.8
    undo.beginUndoGrouping()
    try key("r")
    undo.endUndoGrouping()
    var expected = prior
    for i in 0...1 {
        expected[i].crop = .classicPortrait
        expected[i].centerX = 0.8
    }
    guard !lib.cropTool, lib.photos.map(\.edits) == expected, try catalogue.load().map(\.edits) == expected else {
        throw Failure("Crop Auto Sync changed unrelated fields")
    }
    undo.undo()
    guard !undo.canUndo, try catalogue.load().map(\.edits) == prior else { throw Failure("Crop Auto Sync Undo") }
}

@MainActor private func checkExposureMatch(_ root: URL) throws {
    let catalogue = try Catalogue(at: root.appending(path: "Exposure"))
    var items = try (0..<6).map { i in
        var p = try workspacePhoto(root.appending(path: "shot-\(i).jpg"), bytes: Data([UInt8(i)]),
                                   camera: i < 2 ? "A" : "B")
        var metadata = p.cameraSettings
        metadata.aperture = 4
        metadata.shutter = 1.0 / 100
        metadata.iso = 100
        p.exif = metadata
        p.edits.exposure = -0.5
        return p
    }
    items[0].exif?.shutter = 1.0 / 200
    items[0].edits.crop = .portrait
    items[1].edits.exposure = 0.35 // Active photo is not first in import order.
    items[2].exif?.iso = 400
    items[2].edits.tint = 17
    items[2].rating = 4
    items[3].exif?.aperture = nil
    items[4].exif?.shutter = 1.0 / 6400
    try catalogue.save(items)
    let lib = try Library(catalogue: catalogue)
    let undo = UndoManager()
    lib.undo = undo
    lib.select(items[1])
    lib.matchTotalExposures()
    guard !undo.canUndo, !lib.hasRecipients else { throw Failure("Matched a single photo") }
    let selection = Set(items.dropLast().map(\.id))
    lib.selected = selection
    lib.current = items[3].id
    lib.matchTotalExposures()
    guard !undo.canUndo, lib.status.contains("Active photo") else { throw Failure("Matched without reference EXIF") }
    lib.current = items[1].id
    var expected = items.map(\.edits)
    expected[0].exposure = 1.35
    expected[2].exposure = -1.65
    for view in [WorkspaceShortcut.grid, .loupe, .develop] {
        lib.send(view)
        lib.autoSync = lib.develop
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        lib.matchTotalExposures()
        undo.endUndoGrouping()
        guard lib.photos.map(\.edits) == expected, try catalogue.load().map(\.edits) == expected,
              lib.status == "Exposure · 2 changed · 1 missing EXIF · 1 outside ±5 EV",
              lib.photos[2].rating == 4, lib.selected == selection, lib.current == items[1].id else {
            throw Failure("Exposure match changed unrelated settings or missed a recipient")
        }
        undo.groupsByEvent = true
        lib.matchTotalExposures()
        guard undo.groupingLevel == 0 else { throw Failure("Repeated exposure match added an undo step") }
        undo.undo()
        guard try catalogue.load().map(\.edits) == items.map(\.edits), !undo.canUndo else {
            throw Failure("Exposure match Undo")
        }
        undo.redo()
        guard try catalogue.load().map(\.edits) == expected else { throw Failure("Exposure match Redo") }
        undo.undo()
    }
}

@MainActor private func checkOriginalTIFFSelection(_ root: URL) throws {
    let camera = "iPhone 18 Pro"
    let dng = try workspacePhoto(root.appending(path: "phone.DNG"), bytes: Data([4]), camera: camera)
    var first = try workspacePhoto(dng.url, bytes: Data([4]), camera: camera, width: 8064, height: 6048)
    first.edits.exposure = 1
    let jpeg = try workspacePhoto(root.appending(path: "phone.jpg"), bytes: Data([5]), camera: camera, width: 6048, height: 8064)
    guard first.proRAWCandidate, !dng.proRAWCandidate, dng.profileCamera == nil,
          !jpeg.proRAWCandidate else {
        throw Failure("ProRAW camera, dimensions or extension")
    }
    let catalogue = try Catalogue(at: root.appending(path: "ProRAW"))
    let ricoh = try workspacePhoto(root.appending(path: "ricoh.DNG"), bytes: Data([6]), camera: "RICOH GR III       ")
    let other = try workspacePhoto(root.appending(path: "other.DNG"), bytes: Data([7]), camera: "RICOH GR IIIx")
    var nikon = try workspacePhoto(root.appending(path: "nikon.NEF"), bytes: Data([8]), camera: "NIKON ZR")
    guard nikon.profileCamera == nil else { throw Failure("Missing ZR ISO") }
    var exif = nikon.cameraSettings
    exif.iso = 200
    nikon.exif = exif
    guard nikon.profileCamera == nil else { throw Failure("Unsupported ZR ISO") }
    nikon.exif?.iso = 100
    var leica = try workspacePhoto(root.appending(path: "leica.DNG"), bytes: Data([9]), camera: "LEICA Q3",
                                   width: 9520, height: 6336)
    guard leica.profileCamera == nil else { throw Failure("Missing Q3 ISO") }
    leica.exif = leica.cameraSettings
    for iso in [99.0, 501, 3200] {
        leica.exif?.iso = iso
        guard leica.profileCamera == nil else { throw Failure("Unsupported Q3 ISO") }
    }
    leica.exif?.iso = 500
    var alternate = try workspacePhoto(root.appending(path: "alternate.DNG"), bytes: Data([10]), camera: "LEICA Q3 43",
                                       width: 9520, height: 6336)
    alternate.exif = leica.exif
    guard alternate.profileCamera == nil else { throw Failure("Q3 43 selected for Q3 export") }
    let model = "Canon EOS 5D Mark IV"
    var canon = try workspacePhoto(root.appending(path: "canon.CR2"), bytes: Data([11]), camera: model)
    guard canon.profileCamera == nil else { throw Failure("Missing 5D Mark IV ISO") }
    canon.exif = canon.cameraSettings
    for iso in [50.0, 200, 3200] {
        canon.exif?.iso = iso
        guard canon.profileCamera == nil else { throw Failure("Unsupported 5D Mark IV ISO") }
    }
    canon.exif?.iso = 100
    var previous = try workspacePhoto(root.appending(path: "previous.CR2"), bytes: Data([12]), camera: "Canon EOS 5D Mark III")
    previous.exif = canon.exif
    guard previous.profileCamera == nil else { throw Failure("5D Mark III selected for 5D Mark IV export") }
    var converted = try workspacePhoto(root.appending(path: "converted.DNG"), bytes: Data([13]), camera: model)
    converted.exif = canon.exif
    guard converted.profileCamera == nil else { throw Failure("Converted DNG selected for 5D Mark IV export") }
    var sony = try workspacePhoto(root.appending(path: "sony.ARW"), bytes: Data([14]), camera: "ILCE-7M4",
                                  width: 7008, height: 4672)
    guard sony.profileCamera == nil else { throw Failure("Missing Sony α7 IV ISO") }
    sony.exif = sony.cameraSettings
    for iso in [50.0, 200, 320, 12800] {
        sony.exif?.iso = iso
        guard sony.profileCamera == nil else { throw Failure("Unsupported Sony α7 IV ISO \(iso)") }
    }
    sony.exif?.iso = 100
    guard sony.profileCamera == .a7iv else { throw Failure("Sony α7 IV selection at ISO 100") }
    sony.exif?.iso = 250
    var otherSony = try workspacePhoto(root.appending(path: "other.ARW"), bytes: Data([15]), camera: "ILCE-7RM4",
                                       width: 7008, height: 4672)
    otherSony.exif = sony.exif
    guard otherSony.profileCamera == nil else { throw Failure("α7R IV selected for α7 IV export") }
    var sonyDNG = try workspacePhoto(root.appending(path: "sony.DNG"), bytes: Data([16]), camera: "ILCE-7M4",
                                       width: 7008, height: 4672)
    sonyDNG.exif = sony.exif
    guard sonyDNG.profileCamera == nil else { throw Failure("DNG selected for Sony ARW export") }
    let r6Model = "Canon EOS R6 Mark III"
    var r6 = try workspacePhoto(root.appending(path: "r6.DNG"), bytes: Data([17]), camera: r6Model,
                                width: 6960, height: 4640)
    guard r6.profileCamera == nil else { throw Failure("Missing R6 Mark III ISO") }
    r6.exif = r6.cameraSettings
    r6.exif?.iso = 200
    guard r6.profileCamera == nil else { throw Failure("Unsupported R6 Mark III ISO") }
    r6.exif?.iso = 100
    var cr3 = try workspacePhoto(root.appending(path: "r6.CR3"), bytes: Data([18]), camera: r6Model,
                                 width: 6960, height: 4640)
    cr3.exif = r6.exif
    cr3.exif?.iso = 200
    guard cr3.profileCamera == nil else { throw Failure("Unsupported R6 Mark III CR3 ISO") }
    cr3.exif?.iso = 100
    try catalogue.save([first, jpeg, ricoh, other, nikon, leica, canon, sony, r6, cr3])
    let lib = try Library(catalogue: catalogue)
    for photo in [cr3, r6] {
        lib.select(photo)
        guard lib.profileSelection?.id == photo.id, lib.profileSelection?.profileCamera == .r6,
              lib.proRAWSelection == nil else { throw Failure("R6 Mark III \(photo.format) selection") }
    }
    lib.select(sony)
    guard lib.profileSelection?.id == sony.id, lib.profileSelection?.profileCamera == .a7iv,
          lib.proRAWSelection == nil else { throw Failure("Sony α7 IV selection at ISO 250") }
    lib.select(canon)
    guard lib.profileSelection?.id == canon.id, lib.profileSelection?.profileCamera == .canon5d4,
          lib.proRAWSelection == nil else { throw Failure("5D Mark IV selection") }
    lib.select(leica)
    guard lib.profileSelection?.id == leica.id, lib.profileSelection?.profileCamera == .q3,
          lib.proRAWSelection == nil else { throw Failure("Leica Q3 selection") }
    lib.select(nikon)
    guard lib.profileSelection?.id == nikon.id, lib.profileSelection?.profileCamera == .zr,
          lib.proRAWSelection == nil else { throw Failure("Nikon ZR selection") }
    lib.selected.insert(ricoh.id)
    guard lib.profileSelection == nil else { throw Failure("Mixed camera selection") }
    lib.select(ricoh)
    guard lib.profileSelection?.profileCamera == .gr3 else { throw Failure("Ricoh export command") }
    guard lib.profileSelection?.id == ricoh.id, lib.proRAWSelection == nil else { throw Failure("GR III selection") }
    lib.selected.insert(other.id)
    guard lib.profileSelection == nil else { throw Failure("Multiple GR III selection") }
    lib.select(other)
    guard lib.profileSelection == nil else { throw Failure("GR IIIx selected for GR III export") }
    lib.select(first)
    guard lib.profileSelection?.id == first.id, lib.profileSelection?.profileCamera == .iphone,
          lib.proRAWSelection?.id == first.id else { throw Failure("iPhone TIFF selection") }
    lib.selected.insert(jpeg.id)
    guard lib.profileSelection == nil, lib.proRAWSelection == nil else { throw Failure("Multiple iPhone selection") }
    lib.select(jpeg)
    guard lib.profileSelection == nil, lib.proRAWSelection == nil else { throw Failure("JPEG selected for iPhone export") }
}

@MainActor private func checkDetailReset(_ root: URL) throws {
    let file = root.appending(path: "DisableDetail.xmp")
    let xml = """
    <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"
        c:Sharpness="0" c:LuminanceSmoothing="0" c:ColorNoiseReduction="0"/>
    </r:RDF>
    """
    try Data(xml.utf8).write(to: file)
    guard let preset = Preset.discover(in: [file]).presets.first else { throw Failure("Detail preset") }
    var first = try workspacePhoto(root.appending(path: "detail-a.dng"), bytes: Data([1]))
    var second = try workspacePhoto(root.appending(path: "detail-b.nef"), bytes: Data([2]))
    let jpeg = try workspacePhoto(root.appending(path: "detail-c.jpg"), bytes: Data([3]))
    preset.apply(to: &first)
    preset.apply(to: &second)
    second.edits.exposure = 1
    let catalogue = try Catalogue(at: root.appending(path: "Detail"))
    try catalogue.save([first, second, jpeg])
    let lib = try Library(catalogue: catalogue)
    let undo = UndoManager()
    lib.undo = undo
    lib.select(first)
    lib.selected = [first.id, second.id, jpeg.id]
    lib.send(.develop)
    lib.autoSync = true
    let binding = Binding<FinishingEdits>(get: { lib.active?.edits.finishing ?? FinishingEdits() }, set: { value in
        guard let photo = lib.active else { return }
        var edits = photo.edits
        edits.finishing = value == FinishingEdits() ? nil : value
        lib.commit(photo, edits)
    })
    let controls: [(WritableKeyPath<FinishingEdits, Double>, EditGroup)] = [
        (\.sharpen, .sharpening), (\.luminance, .luminanceNoise), (\.chroma, .colorNoise)
    ]
    var remaining = Set(controls.map { $0.1 })
    guard first.edits.modifiedGroups == remaining else { throw Failure("Missing explicit RAW overrides") }
    for (key, group) in controls {
        func slider() -> DevelopSlider {
            DetailPanel(value: binding, lib: lib, photo: first).amount(group.title, key)
        }
        let before = lib.photos.map(\.edits)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        let changed = slider().resetValue()
        undo.endUndoGrouping()
        remaining.remove(group)
        let after = lib.photos.map(\.edits)
        guard changed, lib.active?.edits.modifiedGroups == remaining,
              lib.photos.first(where: { $0.id == second.id })?.edits.modifiedGroups == remaining.union([.exposure]),
              lib.photos.first(where: { $0.id == jpeg.id })?.edits == jpeg.edits else {
            throw Failure("Auto Sync reset of \(group.title)")
        }
        undo.groupsByEvent = true
        guard !slider().resetValue(), undo.groupingLevel == 0 else { throw Failure("Repeated detail reset") }
        undo.undo()
        guard lib.photos.map(\.edits) == before else { throw Failure("Undo detail reset") }
        undo.redo()
        guard lib.photos.map(\.edits) == after else { throw Failure("Redo detail reset") }
    }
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
    second.edits.basic?.profile = .mono
    second.edits.vibrance = 0.25
    second.edits.saturation = 0.8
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
    expected.basic?.clarity = 0
    guard lib.active?.edits.vibrance == nil, lib.active?.edits.basic == nil, lib.active?.edits.tint == 20,
          lib.photos.first(where: { $0.id == second.id })?.edits == expected else {
        throw Failure("Presence reset must preserve hidden Monochrome controls on each recipient")
    }
    undo.undo()
    guard lib.photos.map(\.edits) == after else { throw Failure("One undo must restore both photos") }
}

@MainActor private func checkMixers(_ root: URL) throws {
    let catalogue = try Catalogue(at: root.appending(path: "Mixers"))
    let first = try workspacePhoto(root.appending(path: "colour.jpg"), bytes: Data([1]))
    var second = try workspacePhoto(root.appending(path: "mono.jpg"), bytes: Data([2]))
    second.edits.basic = BasicEdits()
    second.edits.basic?.profile = .mono
    try catalogue.save([first, second])
    let lib = try Library(catalogue: catalogue)
    lib.select(first)
    lib.send(.develop)
    let colour = Inspector(lib: lib, photo: first).colourEdits
    let scale = SliderScale(-100...100, digits: 0)
    let hsl = AdjustmentTarget(name: "Colour Mixer/Colour Mixer Luminance/Blue",
                               value: colour.mixer.channel("Blue").luminance, scale: scale)
    let gray = AdjustmentTarget(name: "B&W Mix/Blue", value: colour.grayBand("Blue"), scale: scale)
    func step(_ target: AdjustmentTarget, _ direction: Int) {
        target.available(in: lib)?.step(direction, coarse: false, fine: false, in: lib)
    }
    step(hsl, 1)
    lib.monochrome()
    guard hsl.available(in: lib) == nil else { throw Failure("Hidden HSL target in Monochrome") }
    gray.value.wrappedValue = 12
    lib.monochrome()
    guard lib.active?.edits.basic?.profile == .mono, lib.draft?.edits.colour?.grayMixer == ["Blue": 12] else {
        throw Failure("Switching profiles interrupted a B&W Mix drag")
    }
    lib.draft = nil
    step(gray, -1)
    lib.monochrome()
    guard gray.available(in: lib) == nil, hsl.available(in: lib) != nil,
          lib.active?.edits.colour?.mixer["Blue"]?.luminance == 5,
          lib.active?.edits.colour?.grayMixer == ["Blue": -5] else {
        throw Failure("Switching profiles lost a mixer or enabled a hidden target")
    }
    let saved = lib.photos[0].edits
    lib.select(second)
    step(gray, 1)
    guard lib.active?.edits.colour?.grayMixer == ["Blue": 5] else { throw Failure("Stale B&W Mix binding") }
    step(gray, -1)
    guard try catalogue.load().map(\.edits) == [saved, second.edits] else {
        throw Failure("B&W Mix reset left a neutral record or changed another photo")
    }
}

@MainActor private func checkSettings(_ root: URL) throws {
    let project = root.appending(path: "Settings.silvergrain")
    let suite = UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("Temporary subset preferences") }
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["Legacy": ["whiteBalance", "unknownField"], "Malformed": 42], forKey: SettingsSubsets.key)
    var other = SettingsSubsets(defaults: defaults)
    var subsets = SettingsSubsets(defaults: defaults)
    subsets.save([.exposure], as: "  Light ")
    subsets.save([.crop], as: "LIGHT")
    subsets.save([.grain], as: "  ")
    subsets.save([], as: "Empty")
    subsets.rename("Legacy", to: "Light")
    subsets.rename("Absent", to: "Missing")
    guard subsets.names == ["Legacy", "Light"], subsets.groups(named: "Light") == [.exposure],
          subsets.groups(named: "Absent").isEmpty else { throw Failure("Invalid subset name or overwrite") }
    other.save([.grain], as: "Texture")
    subsets.rename("Legacy", to: "Colour")
    guard subsets.groups(named: "Texture") == [.grain] else { throw Failure("Rename lost a concurrent save") }
    other.delete("Texture")
    let stored = defaults.dictionary(forKey: SettingsSubsets.key)
    guard stored?["Light"] as? [String] == ["exposure"],
          stored?["Colour"] as? [String] == ["whiteBalance", "unknownField"],
          stored?["Malformed"] as? Int == 42, stored?.count == 3 else {
        throw Failure("Subset changes lost fields or overwrote another picker")
    }
    var source = try workspacePhoto(root.appending(path: "a.jpg"), bytes: Data([1]), camera: "A")
    source.edits.exposure = 1
    source.edits.tint = 12
    source.edits.crop = .square
    var target = try workspacePhoto(root.appending(path: "b.jpg"), bytes: Data([2]), camera: "B")
    target.edits.crop = .portrait
    target.rating = 3
    var sibling = try workspacePhoto(root.appending(path: "c.jpg"), bytes: Data([3]), camera: "A")
    sibling.edits.warmth = 250
    try Catalogue.project(project, cache: root, create: true).save([source, target, sibling])
    let catalogue = try Catalogue.project(project, cache: root)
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
    subsets = SettingsSubsets(defaults: defaults)
    lib.confirmSettings(subsets.groups(named: "Light"))
    subsets.delete("Light")
    let reopened = SettingsSubsets(defaults: defaults)
    guard reopened.names == ["Colour"], reopened.groups(named: "Colour") == [.whiteBalance] else {
        throw Failure("Subset recall or deletion")
    }
    lib.selected = [target.id, sibling.id]
    lib.beginSettings(.syncSettings)
    guard lib.sheet == nil else { throw Failure("Unselected source offered for Sync") }
    lib.selected = [source.id, target.id, sibling.id]
    lib.beginSettings(.syncSettings)
    lib.subsetAction = .name(original: "Colour")
    lib.cancelPresentation()
    guard lib.sheet == .syncSettings, lib.subsetAction == nil else { throw Failure("Cancel subset rename") }
    lib.cancelPresentation()
    lib.confirmSettings(reopened.groups(named: "Colour"))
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
        lib.confirmSettings(reopened.groups(named: "Colour"))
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
    let before = [copy, other].map(library.revision)
    library.showOriginalIssues([missing: .offline])
    guard library.revision(for: copy) == before[0], library.revision(for: other) != before[1] else {
        throw Failure("Only a returning original should redraw its previews")
    }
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
