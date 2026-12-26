import Grain
import SwiftUI
import UniformTypeIdentifiers

struct ImportWorkspace: View {
    let lib: Library
    @ViewState private var selection = ImportSelection()
    @ViewState private var source = URL.picturesDirectory
    @ViewState private var destination: URL?
    @ViewState private var copy = false
    @ViewState private var name = ""
    @ViewState private var byPhotographer = false
    @ViewState private var message: String?
    @ViewState private var dropping = false
    @ViewState private var reviewing = false

    private var target: URL? {
        guard copy, let destination else { return nil }
        return try? CardImport.destination(in: destination, photographer: byPhotographer ? name : nil)
    }

    private var summary: String {
        if let message { return message }
        if !copy { return "Add in place  ·  Originals stay in their current folders" }
        if let target { return "Copy to  " + target.path + "  ·  Skip identical files" }
        return destination == nil ? "Choose a destination on the right." : "Enter a valid photographer folder name."
    }

    var body: some View {
        GeometryReader { area in
            let layout = WorkspaceLayout(size: area.size, leftVisible: true, rightVisible: copy)
            VStack(spacing: 1) {
                HStack {
                    Image(systemName: "square.and.arrow.down")
                    Text(reviewing ? "Review new photos" : "Import photos").font(.system(size: 16, weight: .medium))
                    Spacer()
                    mode("Copy", enabled: true)
                    mode("Add", enabled: false)
                    Spacer()
                    Button("Choose files…", action: chooseFiles)
                        .help("Select individual files or multiple folders with macOS")
                }
                .padding(.horizontal, 14).frame(height: 46).background(Color(white: 0.10))
                HStack(spacing: 1) {
                    ImportBrowser(folder: Binding(get: { source }, set: { select([$0]) }), title: "Source")
                        .frame(width: max(210, layout.left))
                    ImportGrid(selection: selection)
                        .overlay {
                            if dropping { Rectangle().strokeBorder(Color.white, lineWidth: 2).allowsHitTesting(false) }
                        }
                        .dropDestination(for: URL.self) { urls, _ in
                            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                            select(urls)
                            return true
                        } isTargeted: { dropping = $0 }
                    if copy {
                        ImportBrowser(folder: Binding(get: { destination ?? .picturesDirectory },
                                                      set: { destination = $0 }), title: "Destination")
                            .frame(width: max(210, layout.right))
                    }
                }
                HStack(spacing: 10) {
                    Text("Photographer")
                    TextField("Use embedded artist", text: $name).frame(maxWidth: 195)
                    if !lib.credits.isEmpty {
                        let credit = Binding<String?>(get: { nil }, set: { if let value = $0 { name = value } })
                        StudioPicker("Existing photographer", selection: credit, options: lib.credits.map(Optional.some)) {
                            $0 ?? "Existing"
                        }.frame(width: 95)
                    }
                    if copy { Toggle("Create photographer subfolder", isOn: $byPhotographer) }
                    Spacer(minLength: 0)
                    Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
                    Button("Import \(selection.selectedCount)", action: submit)
                        .buttonStyle(StudioButtonStyle(primary: true))
                        .disabled(lib.job != nil || selection.scanning || selection.selectedCount == 0 || (copy && target == nil))
                }.padding(.horizontal, 12).frame(height: 44).background(Color.panel)
                Text(summary).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(message == nil ? Color.secondary : Color.orange)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 26).help(summary)
            }
        }
        .background(Color(white: 0.065)).border(.black)
        .buttonStyle(StudioButtonStyle()).textFieldStyle(StudioFieldStyle())
        .toggleStyle(StudioToggleStyle()).font(.system(size: 12))
        .onAppear {
            if !lib.reviewAdditions.isEmpty {
                select(lib.reviewAdditions, review: true)
                return
            }
            guard let card = lib.offeredCard else { return }
            guard let folder = CardImport.cameraFolder(on: card) else {
                message = "Card unavailable. Choose another source."
                return
            }
            select([folder])
        }
        .onDisappear { selection.cancel() }
        .onChange(of: name) { message = nil }
        .onChange(of: destination) { message = nil }
        .onChange(of: byPhotographer) { message = nil }
    }

    private func mode(_ title: String, enabled: Bool) -> some View {
        Button(title) { copy = enabled; message = nil }
            .buttonStyle(StudioButtonStyle(primary: copy == enabled))
            .accessibilityAddTraits(copy == enabled ? .isSelected : [])
            .help(enabled ? "Copy selected photos into a folder" : "Add photos without moving them")
    }

    private func select(_ roots: [URL], review: Bool = false) {
        guard let first = roots.first else { return }
        reviewing = review
        source = first.hasDirectoryPath ? first : first.deletingLastPathComponent()
        let folders = Set(roots.map { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() })
        let cards = Set(folders.compactMap { CardImport.volume(containing: $0) })
        if cards != lib.importCards { name = "" }
        lib.offeredCard = nil
        lib.importCards = cards
        message = nil
        if review {
            copy = false
            byPhotographer = false
            selection.review(roots, folderCount: folders.count)
            return
        }
        if !cards.isEmpty {
            copy = true
            byPhotographer = true
            if destination == nil { destination = lib.lastCardDestination }
        }
        if roots.count == 1, first.path == "/" || first.standardizedFileURL == URL.homeDirectory.standardizedFileURL {
            selection.scan([])
            message = "Choose a photo folder inside this location."
            return
        }
        selection.scan(roots)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.directoryURL = source
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Imaging.extensions.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { select(panel.urls) }
    }

    private func submit() {
        guard !selection.scanning, selection.selectedCount > 0, lib.job == nil else { return }
        var folder: URL?
        if copy {
            guard let destination else { return }
            do {
                folder = try CardImport.prepare(in: destination, photographer: byPhotographer ? name : nil,
                                                cards: lib.importCards)
                if !lib.importCards.isEmpty { lib.lastCardDestination = destination }
            } catch {
                message = error.localizedDescription
                return
            }
        }
        lib.ingest(selection.selectedFiles, destination: folder,
                   photographer: name.trimmingCharacters(in: .whitespacesAndNewlines), reviewing: reviewing)
        lib.sheet = nil
    }
}
