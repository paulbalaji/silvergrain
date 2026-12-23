import SwiftUI
import Grain

enum Scope: Hashable {
    case all, picks, rejects, duplicates, album(String)

    var title: String {
        switch self {
        case .all: "All photos"
        case .picks: "Picks"
        case .rejects: "Rejected"
        case .duplicates: "Duplicates"
        case .album(let name): name
        }
    }
}

enum Ordering: String, CaseIterable {
    case added = "Import order", time = "Capture time", focus = "Sharpest first", rating = "Highest rated"
}

enum Sheet: String, Identifiable {
    case ingest, export, album, credit, time, rename
    var id: String { rawValue }
}

@MainActor @Observable
final class Library {
    let catalogue: Catalogue
    let viewer: Imaging
    let worker: Imaging
    private(set) var photos: [Photo]
    private(set) var visible = [Photo]()
    var selected = Set<String>()
    var current: String?
    var develop = false
    var loupe = false
    var cropTool = false
    var sampling = false
    var clipping = false
    var autoSync = false
    var copied: Edits?
    var compare = false
    var history = [String: [Edits]]()
    var before = false
    var draft: Photo?

    func previewPhoto(_ item: Photo) -> Photo {
        if let draft, draft.id == item.id { return draft }
        return item
    }
    var sheet: Sheet?
    var offeredCard: URL?
    var importCards = Set<URL>()
    var lastCardDestination: URL?
    var status = "Ready"
    var error: String?
    var job: Task<Void, Never>?
    var scope = Scope.all { didSet { refresh() } }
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
        photos = try catalogue.load()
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

    func index() {
        var seen = Set<String>()
        duplicates = []
        for photo in photos where !seen.insert(photo.digest).inserted { duplicates.insert(photo.digest) }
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

    private func inScope(_ item: Photo) -> Bool {
        switch scope {
        case .all: return true
        case .picks: return item.flag == .pick
        case .rejects: return item.flag == .reject
        case .duplicates: return duplicates.contains(item.digest)
        case .album(let title): return item.albums.contains(title)
        }
    }

    func counts(for field: MetadataField) -> [MetadataValue: Int] {
        metadata.counts(for: field, in: photos.filter { inScope($0) && filter.matchesAttributes($0) })
    }

    func refresh() {
        visible = photos.filter { inScope($0) && filter.matches($0) }
        switch ordering {
        case .added: break
        case .focus: visible.sort { $0.focus > $1.focus }
        case .rating: visible.sort { $0.rating > $1.rating }
        case .time: visible.sort { $0.displayCapture < $1.displayCapture }
        }
        selected.formIntersection(visible.map(\.id))
        if current == nil || !selected.contains(current ?? "") {
            current = visible.first(where: { selected.contains($0.id) })?.id ?? visible.first?.id
            if let current { selected.insert(current) }
        }
        if visible.isEmpty { develop = false; loupe = false }
    }

    func select(_ photo: Photo, modifiers: NSEvent.ModifierFlags = []) {
        if modifiers.contains(.shift), let start = visible.firstIndex(where: { $0.id == current }),
           let end = visible.firstIndex(where: { $0.id == photo.id }) {
            selected = Set(visible[min(start,end)...max(start,end)].map(\.id))
        } else if modifiers.contains(.command) {
            if selected.contains(photo.id), selected.count > 1 {
                selected.remove(photo.id)
                current = selected.first
                return
            }
            selected.insert(photo.id)
        } else { selected = [photo.id] }
        current = photo.id
        before = false
    }

    func commit(_ photo: Photo, _ edits: Edits, reset: Bool = false) {
        draft = nil
        before = false
        let sync = autoSync && selected.contains(photo.id)
        change(sync ? selected : [photo.id]) { item in
            if item.id == photo.id || reset { item.edits = edits }
            else { item.edits.sync(from: photo.edits, to: edits) }
        }
    }

    func monochrome() {
        guard let active else { return }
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
        sampling = false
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
        change(develop || loupe ? [current] : selected, update)
    }

    func paste() {
        guard let copied, let active else { return }
        if develop || loupe { commit(active, copied, reset: true) }
        else { change { $0.edits = copied }; before = false }
    }

    func step(_ amount: Int) {
        guard let i = visible.firstIndex(where: { $0.id == current }), visible.indices.contains(i + amount) else { return }
        select(visible[i + amount])
    }

    func change(_ targets: Set<String>? = nil, _ update: (inout Photo) -> Void) {
        let ids = targets ?? selected
        let indices = photos.indices.filter { ids.contains(photos[$0].id) }
        let changed = indices.map { i in var p = photos[i]; update(&p); return p }
        do {
            let prior = Dictionary(uniqueKeysWithValues: indices.map { (photos[$0].id, photos[$0]) })
            try catalogue.save(changed)
            undo?.registerUndo(withTarget: self) { library in
                MainActor.assumeIsolated {
                    library.change(Set(prior.keys)) { item in
                        if let old = prior[item.id] { item = old }
                    }
                }
            }
            for (i, p) in zip(indices, changed) {
                if photos[i].edits != p.edits, p.id == current {
                    history[p.id] = Array(([photos[i].edits] + (history[p.id] ?? [])).prefix(20))
                }
                photos[i] = p
            }
            if case .album(let title) = scope, !photos.contains(where: { $0.albums.contains(title) }) { scope = .all }
            index()
        } catch { self.error = error.localizedDescription }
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

    func ingest(_ urls: [URL], destination: URL?, photographer: String) {
        run { [self] in
            status = "Reading folders…"
            let files = try await worker.files(in: urls)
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
                }
            }
            for (i, file) in files.enumerated() {
                try Task.checkCancellation()
                status = "Importing \(i+1) of \(files.count)  ·  \(file.lastPathComponent)"
                do {
                    guard let photo = try await batch.add(file) else { skipped += 1; continue }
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

    func export(to folder: URL, options: ExportOptions) {
        let items = selection
        run { [self] in
            let plans = try options.plan(items)
            var written = 0, skipped = [String](), failures = [String]()
            for (i, plan) in plans.enumerated() {
                try Task.checkCancellation()
                status = "Exporting \(i+1) of \(plans.count)"
                let report = try await worker.deliver(plan, folder: folder, options: options)
                written += report.written.count
                skipped += report.skipped
                failures += report.failed
            }
            status = "\(written) exported  ·  \(skipped.count) skipped  ·  \(failures.count) failed"
            if !failures.isEmpty || !skipped.isEmpty { error = (failures + skipped).prefix(8).joined(separator: "\n") }
        }
    }

    func addToCollection(_ name: String, dropped: [URL]) -> Bool {
        let known = Set(photos.map(\.id))
        let paths = Set(dropped.map(\.path)).intersection(known)
        guard !paths.isEmpty else { return false }
        let ids = paths.isSubset(of: selected) ? selected : paths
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
