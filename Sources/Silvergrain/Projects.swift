import Grain
import SwiftUI
import UniformTypeIdentifiers

private extension UTType {
    static let silvergrain = UTType(exportedAs: "com.paulbalaji.silvergrain.project", conformingTo: .data)
}

@MainActor @Observable
final class Projects {
    private let root = ProcessInfo.processInfo.environment["SILVERGRAIN_HOME"].map { URL(fileURLWithPath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "Silvergrain")
    private(set) var library: Library?
    private(set) var startupError: String?
    private var restoring = false
    var busy: Bool { restoring || library?.job != nil || library?.presenting == true || library?.draft != nil }
    var current: URL? { library?.catalogue.projectURL }
    var title: String { current?.deletingPathExtension().lastPathComponent ?? "Default catalogue" }
    var recent: [URL] {
        NSDocumentController.shared.recentDocumentURLs.filter {
            $0.pathExtension.lowercased() == "silvergrain" && $0 != current
        }
    }

    init(library: Library? = nil) {
        if let library { self.library = library }
        else { open(nil) }
    }

    func open(_ url: URL?, create: Bool = false) {
        guard !busy else {
            library?.error = "Finish the current operation before switching projects."
            return
        }
        let file = create ? url : url?.standardizedFileURL.resolvingSymlinksInPath()
        do {
            let db: Catalogue
            if let file { db = try Catalogue.project(file, cache: root, create: create) }
            else { db = try Catalogue(at: root) }
            let next = try Library(catalogue: db)
            if let library { library.undo?.removeAllActions(withTarget: library) }
            library?.stopMonitoring()
            library = next
            if let file { NSDocumentController.shared.noteNewRecentDocumentURL(file) }
        } catch {
            if let library { library.error = error.localizedDescription }
            else { startupError = error.localizedDescription }
        }
    }

    func choose(create: Bool) {
        let panel: NSSavePanel = create ? NSSavePanel() : NSOpenPanel()
        panel.title = create ? "New Project" : "Open Project"
        panel.allowedContentTypes = [.silvergrain]
        if create {
            panel.nameFieldStringValue = "Untitled.silvergrain"
            panel.message = "Choose a new file. Edits and collections are saved automatically. Originals stay in place."
        }
        if panel.runModal() == .OK, let file = panel.url { open(file, create: create) }
    }

    func backup() {
        guard let library, !busy else { return }
        let panel = NSSavePanel()
        panel.title = "Back Up Catalogue"
        panel.allowedContentTypes = [.silvergrain]
        panel.nameFieldStringValue = title + " Backup.silvergrain"
        panel.message = "Save a private copy of the catalogue, including edits and file paths. Back up originals separately. Choose a new name."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        library.run {
            library.status = "Backing up catalogue…"
            try await library.catalogue.backup(to: destination)
            library.status = "Verified backup · \(destination.lastPathComponent)"
        }
    }

    func restore() {
        guard !busy else { return }
        let source = NSOpenPanel()
        source.title = "Restore Catalogue"
        source.allowedContentTypes = [.silvergrain]
        source.message = "Choose a backup. Silvergrain will restore it as a separate project."
        guard source.runModal() == .OK, let backup = source.url else { return }
        let output = NSSavePanel()
        output.title = "Save Restored Project"
        output.nameFieldStringValue = backup.deletingPathExtension().lastPathComponent + " Restored.silvergrain"
        output.allowedContentTypes = [.silvergrain]
        output.message = "Choose a new name. The backup and existing projects stay in place."
        guard output.runModal() == .OK, let file = output.url else { return }

        // Recovery is available even when the default catalogue failed to open.
        restoring = true
        library?.status = "Restoring catalogue…"
        let task = Task {
            do {
                defer { restoring = false; library?.job = nil }
                try await Catalogue.restore(from: backup, to: file)
                library?.status = "Restored \(file.lastPathComponent)"
            } catch is CancellationError {
                library?.status = "Cancelled"
                return
            } catch {
                if let library { library.error = error.localizedDescription; library.status = "Stopped" }
                else { startupError = error.localizedDescription }
                return
            }
            if !busy { open(file) }
        }
        library?.job = task
    }

    func exportMetadata() {
        guard let library, !busy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = title + ".silvergrain.json"
        panel.title = "Export Catalogue Metadata"
        panel.message = "Includes all photos, file paths, EXIF details, tags and edits. Keep this file private. Choose a new filename."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let records = library.photos
        let filters = library.savedFilters
        library.run {
            library.status = "Exporting catalogue…"
            let writer = Task.detached(priority: .utility) {
                try Catalogue.exportMetadata(records, filters: filters, to: url)
            }
            try await withTaskCancellationHandler { try await writer.value } onCancel: { writer.cancel() }
            library.status = "Exported metadata for \(photoCountLabel(records.count))"
        }
    }
}

struct ProjectActions: View {
    let projects: Projects
    var body: some View {
        Button("New Project…") { projects.choose(create: true) }.keyboardShortcut("n")
        Button("Open Project…") { projects.choose(create: false) }.keyboardShortcut("o")
        Menu("Open Recent") {
            ForEach(projects.recent, id: \.self) { file in
                Button(file.deletingPathExtension().lastPathComponent + "  ·  " + file.deletingLastPathComponent().lastPathComponent) {
                    projects.open(file)
                }.help(file.path)
            }
        }.disabled(projects.recent.isEmpty)
        Button("Return to Default Catalogue") { projects.open(nil) }.disabled(projects.current == nil)
        Divider()
        Button("Back Up Catalogue…") { projects.backup() }.disabled(projects.library == nil)
        Button("Restore Catalogue…") { projects.restore() }
        Divider()
        if let library = projects.library {
            Button("Track Folder…") { library.chooseTrackedFolder() }
            Button(library.checkingOriginals ? "Stop Checking Originals" : "Check Originals") {
                if library.checkingOriginals { library.monitor?.cancel() }
                else { library.monitor?.request(verifyAll: true) }
            }.disabled(library.photos.isEmpty)
        }
        Button("Locate Original…") {
            if let library = projects.library, let photo = library.active { library.locateOriginal(photo) }
        }.disabled(projects.library?.current == nil)
        Button("Find Originals…") { projects.library?.sheet = .findOriginals }
            .disabled(projects.library?.selected.isEmpty != false)
        Button("Export Catalogue Metadata…") { projects.exportMetadata() }
            .disabled(projects.library?.photos.isEmpty != false)
    }
}
