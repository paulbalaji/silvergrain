import SwiftUI
import Grain
import GrainZig
import UniformTypeIdentifiers

// A URL alone would drop a virtual copy into a collection as its master.
// Keep the catalogue identity local and retain file URL support for Finder.
struct CollectionItem: Codable, Transferable {
    let id: String
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(for: Self.self, contentType: UTType(exportedAs: "com.paulbalaji.silvergrain.item", conformingTo: .data))
            .visibility(.ownProcess)
        ProxyRepresentation(exporting: { (item: Self) in item.url }, importing: { (url: URL) in Self(id: url.path, url: url) })
    }
}

enum Scope: Hashable {
    case all, picks, rejects, duplicates, unavailable, folder(String), album(String)

    var title: String {
        switch self {
        case .all: "All photos"
        case .picks: "Picks"
        case .rejects: "Rejected"
        case .duplicates: "Duplicates"
        case .unavailable: "Unavailable"
        case .folder(let path): FolderRow.label(path)
        case .album(let name): name
        }
    }
}

enum Ordering: String, CaseIterable {
    case added = "Import order", time = "Capture time", focus = "Sharpest first", rating = "Highest rated"
}

enum Sheet: String, Identifiable {
    case ingest, export, album, credit, time, rename, statistics, findOriginals
    case copySettings, syncSettings
    var id: String { rawValue }
}

@MainActor @Observable
final class Library {
    let catalogue: Catalogue
    let viewer: Imaging
    let worker: Imaging
    // Undo keys are import slots within this Library. Append or replace in place.
    // Only the visible projection may be sorted or filtered.
    private(set) var photos: [Photo]
    private(set) var visible = [Photo]()
    var selected = Set<String>()
    var current: String? {
        didSet {
            if oldValue != current { pendingCrop = nil }
            if develop { recordDevelopPhoto() }
        }
    }
    private var lastDevelopID: String?
    private var previousDevelopID: String?
    var previousPhoto: Photo? {
        guard let previousDevelopID else { return nil }
        return photos.first { $0.id == previousDevelopID }
    }

    private func recordDevelopPhoto() {
        guard let current, current != lastDevelopID else { return }
        previousDevelopID = lastDevelopID
        lastDevelopID = current
    }

    private(set) var workspace = sg_workspace_init()
    var develop: Bool { workspace.develop }
    var loupe: Bool { workspace.loupe }
    var cropTool: Bool { workspace.crop }
    var sampling: Bool { workspace.sampling }
    var clipping: Bool { workspace.clipping }
    var compare: Bool { workspace.compare }
    var autoSync: Bool {
        get { workspace.auto_sync }
        set { workspace.auto_sync = newValue }
    }
    var before: Bool {
        get { workspace.before }
        set { workspace.before = newValue }
    }
    var thumbnail: Double {
        get { workspace.thumbnail }
        set { workspace.thumbnail = newValue }
    }

    @discardableResult
    func send(_ action: WorkspaceShortcut) -> Bool {
        if cropTool {
            switch action {
            case .escape: cancelCrop(); return true
            case .crop, .acceptCrop: acceptCrop(); return true
            case .swapCropAspect: swapCropAspect(); return true
            case .rotate(let turns):
                cropEdits.turns = Int(sg_rotate(Int32(clamping: cropEdits.turns), Int32(turns)))
                return true
            default: break
            }
        }
        var next = workspace
        guard sg_workspace_send(&next, action.command) else { return false }
        if !next.crop { pendingCrop = nil }
        if next.develop && !develop { recordDevelopPhoto() }
        workspace = next
        return true
    }

    func endTools() {
        pendingCrop = nil
        sg_end_tools(&workspace)
    }

    // A tonal slider can be dragged while Crop is open. Keep its transient
    // preview separate and merge just the framing into the latest edits.
    private var pendingCrop: Edits?
    var cropEdits: Edits {
        get { pendingCrop ?? active?.edits ?? Edits() }
        set {
            guard cropTool, current != nil else { return }
            pendingCrop = newValue
            before = false
        }
    }

    var canSwapCropAspect: Bool {
        cropTool && cropEdits.framing == nil && cropEdits.crop.swapped != cropEdits.crop
    }

    func swapCropAspect() {
        if canSwapCropAspect { cropEdits.crop = cropEdits.crop.swapped }
    }

    func cancelCrop() {
        if cropTool { endTools() }
    }

    func acceptCrop() {
        guard cropTool, !presenting, WorkspaceKeys.finishEntry(), draft == nil else { return }
        if let pendingCrop, let photo = active {
            var updated = photo.edits
            updated.apply(pendingCrop, groups: [.crop])
            if updated != photo.edits { commit(photo, updated) }
            if error != nil { return }
        }
        endTools()
    }

    func cropPreview(_ photo: Photo, showFullFrame: Bool = false) -> Photo {
        var item = previewPhoto(photo)
        guard cropTool, photo.id == current else { return item }
        if let pendingCrop { item.edits.apply(pendingCrop, groups: [.crop]) }
        if showFullFrame, item.edits.framing == nil {
            item.edits.crop = .original
            item.edits.centerX = 0.5
            item.edits.centerY = 0.5
        }
        return item
    }

    var subsetAction: SettingsSubsets.Action?
    private(set) var copyGroups = EditGroup.standard
    private(set) var copied: (edits: Edits, groups: Set<EditGroup>)?
    private var pendingSettings: (source: String, edits: Edits, selection: Set<String>)?
    var history = [String: [Edits]]()
    var draft: Photo?

    func previewPhoto(_ item: Photo) -> Photo {
        if let draft, draft.id == item.id { return draft }
        return item
    }
    var presenting: Bool { sheet != nil || error != nil }

    func cancelPresentation() {
        if error != nil { error = nil }
        else if subsetAction != nil { subsetAction = nil }
        else { sheet = nil }
    }

    var sheet: Sheet? {
        didSet {
            subsetAction = nil
            if sheet != .copySettings && sheet != .syncSettings { pendingSettings = nil }
            if sheet != .ingest { reviewAdditions = [] }
            if sheet != .findOriginals { reviewingMoves = false; locatingFolder = nil }
        }
    }
    var trackedFolders: [URL]
    var offlineFolders = [URL]()
    var scanningFolders = false
    var newPhotos = [URL]()
    var possibleMoves = [Photo]()
    var reviewAdditions = [URL]()
    var locatingFolder: URL?
    var reviewingMoves = false
    var offeredCard: URL?
    var importCards = Set<URL>()
    var lastCardDestination: URL?
    var status = "Ready"
    var error: String?
    @ObservationIgnored var monitor: OriginalMonitor?
    private(set) var originalIssues = [URL: OriginalIssue]()
    private(set) var unavailableCount = 0
    var checkingOriginals = false
    private(set) var originalRevision = 0

    // Retry a preview when its original comes back, not on every check while
    // it is still unavailable.
    func revision(for photo: Photo) -> Int { issue(for: photo) == nil ? originalRevision : 0 }

    func issue(for photo: Photo) -> OriginalIssue? { originalIssues[photo.url] }

    func showOriginalIssues(_ issues: [URL: OriginalIssue]) {
        // A drive can go offline and return during one edit, while the
        // monitor is paused. Retry provisional RAW frames even then.
        originalRevision &+= 1
        guard issues != originalIssues else { return }
        originalIssues = issues
        unavailableCount = photos.lazy.filter { issues[$0.url] != nil }.count
        if scope == .unavailable { refresh() }
    }

    var job: Task<Void, Never>?
    @ObservationIgnored private var folders = FolderIndex()
    private(set) var folderRows = [FolderRow]()
    var includeSubfolders = true {
        didSet {
            folderRows = folders.rows(recursive: includeSubfolders)
            if case .folder = scope { refresh() }
        }
    }
    var scope = Scope.all {
        didSet {
            if case .folder(let path) = scope {
                folders.reveal(path)
                folderRows = folders.rows(recursive: includeSubfolders)
            }
            refresh()
        }
    }

    var selectedFolder: String? {
        if case .folder(let path) = scope { return path }
        return nil
    }

    var hasNestedPhotos: Bool {
        guard let path = selectedFolder else { return false }
        return folders.range(path, recursive: true).count > 1
    }

    func toggleFolder(_ path: String) {
        folders.toggle(path)
        folderRows = folders.rows(recursive: includeSubfolders)
    }

    private(set) var savedFilters: [SavedFilter]
    var filter = SavedFilter(name: "") { didSet { refresh() } }
    var metadata: MetadataFilter {
        get { filter.metadata }
        set { filter.metadata = newValue }
    }
    var presets = [Preset]()
    var presetFailures = [String]()
    var scanning = false
    weak var undo: UndoManager?
    var ordering = Ordering.added { didSet { refresh() } }
    var duplicates = Set<String>()
    var albums = [String]()
    var credits = [String]()
    var active: Photo? { visible.first { $0.id == current } }
    var selection: [Photo] { visible.filter { selected.contains($0.id) } }

    init(catalogue: Catalogue) throws {
        self.catalogue = catalogue
        viewer = Imaging(previews: catalogue.previews)
        worker = Imaging(previews: catalogue.previews)
        photos = try catalogue.loadUpdated()
        trackedFolders = try catalogue.trackedFolders()
        savedFilters = try catalogue.savedFilters()
        index()
    }

    func loadPresets(adding urls: [URL] = []) {
        guard !scanning else { return }
        scanning = true
        let key = "presetLocations"
        let saved = UserDefaults.standard.stringArray(forKey: key) ?? []
        let locations = Set(saved + urls.map(\.path)).sorted()
        if !urls.isEmpty { UserDefaults.standard.set(locations, forKey: key) }
        let roots = Preset.defaultLocations + locations.map { URL(fileURLWithPath: $0) }
        Task {
            let scan = await Task.detached(priority: .utility) { Preset.discover(in: roots) }.value
            presets = scan.presets
            presetFailures = scan.failures
            scanning = false
        }
    }

    func index(moved: Bool = false) {
        if moved || folders.indexedCount != photos.count {
            folders.update(photos, moved: moved)
            if let path = selectedFolder { folders.reveal(path) }
            folderRows = folders.rows(recursive: includeSubfolders)
            if moved, let path = selectedFolder {
                let range = folders.range(path, recursive: includeSubfolders)
                if let slot = photos.firstIndex(where: { $0.id == current }),
                   !folders.contains(slot: slot, in: range) {
                    scope = .folder((photos[slot].url.path as NSString).deletingLastPathComponent)
                } else if range.isEmpty {
                    scope = .all
                }
            }
        }
        var seen = Set<String>()
        duplicates = []
        for photo in photos where photo.virtualCopy == nil && !seen.insert(photo.digest).inserted {
            duplicates.insert(photo.digest)
        }
        albums = Set(photos.flatMap(\.albums)).sorted()
        credits = Set(photos.map(\.photographer)).subtracting([""]).sorted()
        refresh()
    }

    func clearFilters() {
        filter = SavedFilter(name: "")
    }

    func recall(_ saved: SavedFilter) {
        if scope != .all { scope = .all }
        filter = saved
    }

    func saveFilter(named name: String) {
        let saved = SavedFilter(name: name, search: filter.search, credit: filter.credit,
                                stars: filter.stars, exact: filter.exact, metadata: filter.metadata)
        persist((savedFilters + [saved]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    func deleteFilter(_ saved: SavedFilter) {
        persist(savedFilters.filter { $0.name != saved.name })
    }

    private func persist(_ updated: [SavedFilter]) {
        do {
            try catalogue.saveFilters(updated)
            savedFilters = updated
        } catch { self.error = error.localizedDescription }
    }

    func isDuplicate(_ item: Photo) -> Bool {
        item.virtualCopy == nil && duplicates.contains(item.digest)
    }

    private func scopedPhotos(matching matches: (Photo) -> Bool) -> [Photo] {
        let items = photos
        switch scope {
        case .all: return items.filter(matches)
        case .picks: return items.filter { $0.flag == .pick && matches($0) }
        case .rejects: return items.filter { $0.flag == .reject && matches($0) }
        case .duplicates: return items.filter { isDuplicate($0) && matches($0) }
        case .unavailable: return items.filter { issue(for: $0) != nil && matches($0) }
        case .album(let title): return items.filter { $0.albums.contains(title) && matches($0) }
        case .folder(let path):
            let range = folders.range(path, recursive: includeSubfolders)
            return items.indices.compactMap { i in
                folders.contains(slot: i, in: range) && matches(items[i]) ? items[i] : nil
            }
        }
    }

    func counts(for field: MetadataField) -> [MetadataValue: Int] {
        metadata.counts(for: field, in: scopedPhotos(matching: filter.matchesAttributes))
    }

    func refresh() {
        visible = scopedPhotos(matching: filter.matches)
        switch ordering {
        case .added: break
        case .focus: visible.sort { $0.focus > $1.focus }
        case .rating: visible.sort { $0.rating > $1.rating }
        case .time: visible.sort { $0.displayCapture < $1.displayCapture }
        }
        selected.formIntersection(visible.lazy.map(\.id))
        reconcileAnchor()
    }

    private func reconcileAnchor() {
        let activeSelected = current.map { selected.contains($0) } ?? false
        switch sg_selection_anchor(visible.count, selected.count, activeSelected) {
        case SG_ANCHOR_KEEP: return
        case SG_ANCHOR_FIRST_SELECTED:
            current = visible.first { selected.contains($0.id) }?.id
        case SG_ANCHOR_FIRST_VISIBLE:
            current = visible.first?.id
            if let current { selected.insert(current) }
        case SG_ANCHOR_NONE:
            current = nil
            send(.grid)
        default: preconditionFailure("Unknown selection anchor")
        }
    }

    func select(_ photo: Photo, modifiers: NSEvent.ModifierFlags = [], extending: Bool = false) {
        let id = photo.id
        let shift = modifiers.contains(.shift)
        // Resolve positions only for Shift-click. Ordinary clicks and keyboard
        // extension can update the ID set directly.
        let input = sg_selection_input(
            visible_count: visible.count, selected_count: selected.count,
            anchor: shift ? visible.firstIndex { $0.id == current } ?? -1 : -1,
            target: shift ? visible.firstIndex { $0.id == id } ?? -1 : -1,
            shift: shift, command: modifiers.contains(.command), extend: extending, selected: selected.contains(id)
        )
        let plan = sg_select(input)
        switch plan.action {
        case SG_SELECT_IGNORE: return
        case SG_SELECT_ONLY: selected = [id]
        case SG_SELECT_RANGE: selected = Set(visible[plan.lower..<plan.upper].lazy.map(\.id))
        case SG_SELECT_ADD: selected.insert(id)
        case SG_SELECT_REMOVE:
            selected.remove(id)
            reconcileAnchor()
            return
        default: preconditionFailure("Unknown selection action")
        }
        current = id
        before = false
    }

    func commit(_ photo: Photo, _ edits: Edits, reset: Bool = false) {
        draft = nil
        before = false
        let sync = sg_sync_selection(workspace, selected.contains(photo.id))
        change(sync ? selected : [photo.id]) { item in
            if item.id == photo.id || reset { item.edits = edits }
            else { item.edits.sync(from: photo.edits, to: edits) }
        }
    }

    func resetBasic(_ group: BasicGroup) {
        guard develop, draft == nil, let photo = active else { return }
        let sync = sg_sync_selection(workspace, selected.contains(photo.id))
        // A control can be neutral on the active photo and adjusted on a sibling.
        // Reset the group independently instead of copying the active photo's changes.
        updateEdits(sync ? selected : [photo.id]) { $0.edits.reset(group) }
    }

    // Returns how many photos were skipped.
    @discardableResult
    private func updateEdits(_ targets: Set<String>, _ update: (inout Photo) -> Void) -> Int {
        var indices = [Int](), changed = [Photo]()
        for i in photos.indices where targets.contains(photos[i].id) {
            var item = photos[i]
            update(&item)
            guard item.edits != photos[i].edits else { continue }
            indices.append(i)
            changed.append(item)
        }
        guard !indices.isEmpty else { return 0 }
        before = false
        return saveChanges(at: indices, changed)
    }

    func monochrome() {
        // Switching treatment would remove the active mixer during a drag or preview.
        guard draft == nil, let active else { return }
        var edits = active.edits
        var basic = edits.basic ?? BasicEdits()
        basic.profile = basic.profile == .mono ? .standard : .mono
        edits.basic = basic == BasicEdits() ? nil : basic
        commit(active, edits)
    }

    func setBalance(_ photo: Photo, warmth: Double, tint: Double) {
        var edits = photo.edits
        edits.warmth = warmth
        edits.tint = tint == 0 ? nil : tint
        commit(photo, edits)
    }

    func autoAdjust(_ photo: Photo, whiteBalance: Bool, point: CGPoint? = nil) {
        endTools()
        run { [self] in
            let reading = try await viewer.meter(photo, point: point)
            try Task.checkCancellation()
            guard let active, photo.id == active.id, active.edits == photo.edits else { return }
            if whiteBalance { setBalance(photo, warmth: reading.warmth, tint: reading.tint) }
            else {
                var edits = active.edits
                edits.exposure = (reading.exposure * 100).rounded() / 100
                commit(photo, edits)
            }
        }
    }

    func mark(_ update: (inout Photo) -> Void) {
        guard let current else { return }
        change(sg_mark_selection(workspace) ? selected : [current], update)
    }

    var hasRecipients: Bool { selected.count > 1 && current.map(selected.contains) == true }
    var canSync: Bool { develop && hasRecipients }

    func matchTotalExposures() {
        guard hasRecipients, !presenting, job == nil, draft == nil else { return }
        // AppKit also tries a menu key equivalent after a text view declines
        // the chord. A deliberate menu click may finish a numeric entry.
        if NSApp?.keyWindow?.firstResponder is NSTextView {
            guard let event = NSApp.currentEvent, event.type != .keyDown,
                  WorkspaceKeys.finishEntry() else { return }
        }
        guard let source = active else { return }
        switch source.matchedExposure(to: source) {
        case .missingMetadata:
            status = "Active photo needs aperture, shutter speed and ISO"
            return
        case .outOfRange:
            status = "Active exposure is outside ±5 EV"
            return
        case .matched: break
        }
        var changed = 0, missing = 0, outside = 0
        let skipped = updateEdits(selected.subtracting([source.id])) { photo in
            switch photo.matchedExposure(to: source) {
            case .matched(let exposure):
                if photo.edits.exposure != exposure {
                    photo.edits.exposure = exposure
                    changed += 1
                }
            case .missingMetadata: missing += 1
            case .outOfRange: outside += 1
            }
        }
        guard error == nil else { return }
        status = "Exposure · \(changed - skipped) changed"
        if missing > 0 { status += " · \(missing) missing EXIF" }
        if outside > 0 { status += " · \(outside) outside ±5 EV" }
        if skipped > 0 { status += " · \(skipped) skipped" }
    }

    func syncImmediately() {
        guard !presenting, canSync, WorkspaceKeys.finishEntry(), draft == nil, let active else { return }
        syncSettings(from: active, groups: copyGroups)
    }

    private func syncSettings(from source: Photo, groups: Set<EditGroup>) {
        updateEdits(selected.subtracting([source.id])) { $0.edits.apply(source.edits, groups: groups) }
    }

    func beginSettings(_ action: Sheet) {
        guard !presenting, WorkspaceKeys.finishEntry(), draft == nil, let active,
              action == .copySettings || (action == .syncSettings && canSync) else { return }
        pendingSettings = (active.id, active.edits, selected)
        sheet = action
    }

    func confirmSettings(_ groups: Set<EditGroup>) {
        guard let pendingSettings, !groups.isEmpty, error == nil else { return }
        guard draft == nil, let active, active.id == pendingSettings.source,
              active.edits == pendingSettings.edits, selected == pendingSettings.selection else {
            sheet = nil
            error = "The selection or source settings changed. Review the selection and try again."
            return
        }
        if sheet == .copySettings {
            copied = (active.edits, groups)
        } else {
            syncSettings(from: active, groups: groups)
            guard error == nil else { return }
        }
        copyGroups = groups
        sheet = nil
    }

    func paste() {
        guard !presenting, WorkspaceKeys.finishEntry(), draft == nil, let copied, let current else { return }
        let batch = sg_mark_selection(workspace) || sg_sync_selection(workspace, selected.contains(current))
        updateEdits(batch ? selected : [current]) { $0.edits.apply(copied.edits, groups: copied.groups) }
    }

    func applyPrevious() {
        guard develop, !presenting, WorkspaceKeys.finishEntry(), draft == nil, let current, selected == [current],
              let previousPhoto else { return }
        updateEdits([current]) { $0.edits = previousPhoto.edits }
    }

    func neighbor(_ amount: Int) -> Photo? {
        guard let index = visible.firstIndex(where: { $0.id == current }) else { return nil }
        let next = sg_neighbor(index, visible.count, amount)
        return next < 0 ? nil : visible[next]
    }

    func step(_ amount: Int, extend: Bool = false) {
        guard let next = neighbor(amount) else { return }
        select(next, extending: extend)
    }

    func change(_ targets: Set<String>? = nil, _ update: (inout Photo) -> Void) {
        let ids = targets ?? selected
        let indices = photos.indices.filter { ids.contains(photos[$0].id) }
        let changed = indices.map { i in var p = photos[i]; update(&p); return p }
        saveChanges(at: indices, changed)
    }

    // Every change of edits ends here, so this is where photos edited in a newer
    // Silvergrain are left out. Returns how many.
    @discardableResult
    private func saveChanges(at indices: [Int], _ changed: [Photo]) -> Int {
        let all = zip(indices, changed)
        let kept = all.filter { i, p in p.edits == photos[i].edits || photos[i].undrawable() == nil }
        let skipped = changed.count - kept.count
        if skipped > 0 {
            guard !kept.isEmpty else {
                error = skipped == 1 ? changed[0].undrawable()
                    : "These \(skipped) photos were edited in a newer Silvergrain. Update the app to edit them."
                return skipped
            }
            status = "Skipped \(skipped) edited in a newer Silvergrain"
        }
        let (indices, changed) = (kept.map(\.0), kept.map(\.1))
        guard !indices.isEmpty else { return 0 }
        do {
            let prior = indices.map { photos[$0] }
            try catalogue.save(changed)
            undo?.registerUndo(withTarget: self) { library in
                MainActor.assumeIsolated {
                    let restored = zip(indices, prior).map { i, old in
                        library.photos[i].restoringChanges(from: old)
                    }
                    library.saveChanges(at: indices, restored)
                }
            }
            for (i, p) in zip(indices, changed) {
                if photos[i].edits != p.edits, p.id == current {
                    // Undo, Reset or Paste may replace the underlying crop.
                    // Never reapply a stale guide over that change.
                    if pendingCrop != nil {
                        var priorCrop = p.edits
                        priorCrop.apply(photos[i].edits, groups: [.crop])
                        if priorCrop != p.edits { pendingCrop = nil }
                    }
                    history[p.id] = Array(([photos[i].edits] + (history[p.id] ?? [])).prefix(20))
                }
                photos[i] = p
            }
            if case .album(let title) = scope, !photos.contains(where: { $0.albums.contains(title) }) { scope = .all }
            index()
        } catch { self.error = error.localizedDescription }
        return skipped
    }

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        job = Task {
            defer { job = nil }
            do { try await operation() }
            catch is CancellationError { status = "Cancelled" }
            catch { self.error = error.localizedDescription; status = "Stopped" }
        }
    }

    func locateOriginal(_ photo: Photo) {
        guard job == nil, !presenting, draft == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Locate Original"
        panel.prompt = "Reconnect"
        panel.message = "Choose the original file for “\(photo.name)”. Reconnecting verifies the file and updates all virtual copies."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let type = UTType(filenameExtension: photo.url.pathExtension) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        run { [self] in
            status = "Verifying \(file.lastPathComponent)…"
            let family = try await catalogue.relinkInWorkspace(photo, to: file)
            applyRelinks([photo.url: family])
            status = "Reconnected \(file.lastPathComponent)"
        }
    }

    func reconnect(_ matches: [FolderMatch]) {
        guard !matches.isEmpty else { return }
        run { [self] in
            status = "Verifying originals…"
            let families = try await catalogue.relinkInWorkspace(matches)
            applyRelinks(families)
            status = families.count == 1 ? "Reconnected 1 original" : "Reconnected \(families.count) originals"
        }
    }

    // A verified destination is always vacant, so the new identities cannot
    // shadow other selections or history entries during this pass.
    func applyRelinks(_ families: [URL: [Photo]]) {
        let replacements = families.mapValues { family in
            Dictionary(uniqueKeysWithValues: family.map { ($0.virtualCopy, $0) })
        }
        for i in photos.indices {
            let old = photos[i]
            guard let updated = replacements[old.url]?[old.virtualCopy] else { continue }
            if selected.remove(old.id) != nil { selected.insert(updated.id) }
            if lastDevelopID == old.id { lastDevelopID = updated.id }
            if previousDevelopID == old.id { previousDevelopID = updated.id }
            if current == old.id { current = updated.id }
            if draft?.id == old.id { draft = nil }
            history[updated.id] = history.removeValue(forKey: old.id)
            photos[i] = updated
        }
        let remaining = originalIssues.filter { families[$0.key] == nil }
        if remaining.isEmpty && scope == .unavailable { scope = .all }
        showOriginalIssues(remaining)
        index(moved: true)
        if monitor != nil { startMonitoring() }
    }

    func ingest(_ files: [URL], destination: URL?, photographer: String, reviewing: Bool = false) {
        let discovery = reviewing ? monitor?.discovery : nil
        guard !reviewing || discovery != nil else { error = "Rescan tracked folders before importing."; return }
        run { [self] in
            status = "Preparing import…"
            guard !files.isEmpty else { throw Failure("No supported photographs found.") }
            let batch = try await ImportBatch(engine: worker, destination: destination, photographer: photographer, library: photos)
            var added = 0, skipped = 0
            var failures = [String]()
            var first: Photo?
            defer {
                index()
                if let first {
                    clearFilters()
                    scope = .all
                    select(first)
                    startMonitoring()
                }
            }
            for (i, file) in files.enumerated() {
                try Task.checkCancellation()
                status = "Importing \(i+1) of \(files.count)  ·  \(file.lastPathComponent)"
                do {
                    try await discovery?.validateAddition(file)
                    guard let photo = try await batch.add(file) else { skipped += 1; continue }
                    try await discovery?.validateAddition(file)
                    try Task.checkCancellation()
                    try catalogue.save([photo])
                    photos.append(photo)
                    if first == nil { first = photo }
                    added += 1
                    if added == 1 || added % 25 == 0 { index() }
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append("\(file.lastPathComponent) · \(error.localizedDescription)") }
            }
            status = "\(added) imported  ·  \(skipped) skipped  ·  \(failures.count) failed"
            if !failures.isEmpty { error = failures.prefix(6).joined(separator: "\n") }
        }
    }

    private var selectedOriginal: Photo? {
        guard selected.count == 1, let photo = active, selected.contains(photo.id) else { return nil }
        return photo
    }

    var proRAWSelection: Photo? { selectedOriginal.flatMap { $0.proRAWCandidate ? $0 : nil } }
    var profileSelection: Photo? { selectedOriginal.flatMap { $0.profileCamera == nil ? nil : $0 } }

    static var lightroomResources: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.adobe.LightroomClassicCC7")
            .flatMap { Bundle(url: $0)?.resourceURL }
    }

    func exportProfileTIFF(_ profile: ExportProfile) {
        guard job == nil, !presenting, draft == nil, let photo = profileSelection,
              photo.exportProfiles.contains(profile) else { return }
        guard let resources = Self.lightroomResources else {
            error = "This export needs Lightroom Classic installed on this Mac."
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export Unedited TIFF"
        let detail = switch (profile, photo.profileCamera) {
        case (.importColor, .a7iv): "Applies lens corrections and approximates Lightroom Classic’s default sharpening and colour noise reduction. "
        case (.importColor, _): "Approximates Lightroom Classic’s default sharpening and colour noise reduction. "
        case (.monochrome, .gr3): "Approximates the profile’s +8 Clarity at ISO 320–500 and omits it otherwise. "
        case (.monochrome, _): "Approximates the profile’s +8 Clarity. "
        case (.color, _): ""
        }
        panel.message = "Uses the \(profile.lookName) profile from Lightroom Classic with As Shot white balance and no exposure change. " +
            "Saves a full-size 16-bit ProPhoto RGB TIFF without your edits or crop. " + detail + "Choose a new filename."
        panel.allowedContentTypes = [.tiff]
        panel.nameFieldStringValue = photo.url.deletingPathExtension().lastPathComponent + " \(profile.fileSuffix).tif"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { [self] in
            status = "Exporting \(profile.lookName) TIFF…"
            try await worker.exportProfileTIFF(photo, profile: profile, resources: resources, to: url)
            status = "Exported " + url.lastPathComponent
        }
    }

    func exportUneditedProRAW() {
        guard job == nil, !presenting, draft == nil, let photo = proRAWSelection else { return }
        let panel = NSSavePanel()
        panel.title = "Export Unedited ProRAW TIFF"
        panel.message = "Saves the original iPhone 18 Pro DNG as a 16-bit ProPhoto RGB TIFF " +
            "without your edits or crop. Choose a new filename."
        panel.allowedContentTypes = [.tiff]
        panel.nameFieldStringValue = photo.url.deletingPathExtension().lastPathComponent + "-ProRAW.tif"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { [self] in
            status = "Exporting ProRAW TIFF…"
            try await worker.exportUneditedProRAW(photo, to: url)
            status = "Exported " + url.lastPathComponent
        }
    }

    func export(to folder: URL, options: ExportOptions, openInJPEGmini: Bool = false) {
        let items = selection
        run { [self] in
            let plans = try options.plan(items)
            var written = 0, unmatched = 0, skipped = [String](), failures = [String]()
            var rendered = [RenderedJPEG]()
            for (i, plan) in plans.enumerated() {
                try Task.checkCancellation()
                status = "Exporting \(i+1) of \(plans.count)"
                let report = try await worker.deliver(plan, folder: folder, options: options)
                if openInJPEGmini, let jpeg = report.renderedJPEG { rendered.append(jpeg) }
                written += report.written.count
                unmatched += report.unmatched
                skipped += report.skipped
                failures += report.failed
            }
            status = "\(written) exported  ·  \(skipped.count) skipped  ·  \(failures.count) failed"
            if unmatched > 0 { status += "  ·  \(unmatched) \(unmatched == 1 ? "JPEG" : "JPEGs") not matched to Lightroom" }
            if !rendered.isEmpty {
                try Task.checkCancellation()
                do {
                    try await JPEGmini.open(rendered)
                    status += "  ·  Sent \(rendered.count) to JPEGmini"
                } catch is CancellationError { throw CancellationError() }
                catch { failures.insert("JPEGmini handoff failed. \(error.localizedDescription)", at: 0) }
            }
            if !failures.isEmpty || !skipped.isEmpty { error = (failures + skipped).prefix(8).joined(separator: "\n") }
        }
    }

    func addToCollection(_ name: String, dropped: [CollectionItem]) -> Bool {
        let known = Set(photos.map(\.id))
        let items = Set(dropped.map(\.id)).intersection(known)
        guard !items.isEmpty else { return false }
        let ids = items.isSubset(of: selected) ? selected : items
        change(ids) { $0.albums.insert(name) }
        guard error == nil else { return false }
        status = "Added \(ids.count) to \(name)"
        return true
    }

    func replaceCollection(_ title: String, with newTitle: String?) {
        let ids = Set(photos.filter { $0.albums.contains(title) }.map(\.id))
        change(ids) { photo in
            photo.albums.remove(title)
            if let newTitle { photo.albums.insert(newTitle) }
        }
        if let newTitle, albums.contains(newTitle) { scope = .album(newTitle) }
    }
}
