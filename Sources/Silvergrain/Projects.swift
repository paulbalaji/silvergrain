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
    var busy: Bool { library?.job != nil || library?.presenting == true || library?.draft != nil }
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
            library.status = "Exported metadata for \(records.count) photos"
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
        Button("Locate Original…") {
            if let library = projects.library, let photo = library.active { library.locateOriginal(photo) }
        }.disabled(projects.library?.current == nil)
        Button("Export Catalogue Metadata…") { projects.exportMetadata() }
            .disabled(projects.library?.photos.isEmpty != false)
    }
}
