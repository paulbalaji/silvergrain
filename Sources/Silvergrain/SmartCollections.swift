import SwiftUI
import Grain

struct SmartCollections: View {
    let lib: Library
    @ViewState private var saving = false
    @ViewState private var name = ""
    @ViewState private var actions: String?

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        lib.savedFilters.contains { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                SectionTitle("Smart collections")
                Spacer()
                Button { name = ""; saving = true } label: { Image(systemName: "plus") }
                    .help("Save current filters as a smart collection")
                    .popover(isPresented: $saving) {
                        StudioPresentation { space in
                            saveForm
                                .padding(14)
                                .frame(width: min(space.width, min(360, max(280, space.width * 0.29))))
                                .frame(maxHeight: min(space.height, 250))
                                .background(Color.panel)
                        }
                    }
            }
            ForEach(lib.savedFilters, id: \.name) { saved in
                HStack(spacing: 4) {
                    Button { lib.recall(saved) } label: {
                        HStack {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                            Text(saved.name).lineLimit(1)
                            Spacer()
                        }.contentShape(Rectangle())
                    }.help("Apply \(saved.name) to all photos")
                    Button { actions = saved.name } label: {
                        Image(systemName: "ellipsis").frame(width: 18, height: 20).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Actions for " + saved.name)
                    .popover(isPresented: Binding(get: { actions == saved.name }, set: { if !$0 { actions = nil } })) {
                        StudioPresentation { space in
                            VStack(alignment: .leading, spacing: 0) {
                                Button("Apply filters") { actions = nil; lib.recall(saved) }
                                Button("Delete smart collection", role: .destructive) {
                                    actions = nil
                                    lib.deleteFilter(saved)
                                }
                            }.buttonStyle(StudioMenuRowStyle()).padding(.vertical, 4)
                                .frame(width: min(space.width, 190)).background(Color(white: 0.14))
                        }
                    }
                }
                .padding(.horizontal, 6).frame(height: 23)
                .foregroundStyle(lib.scope == .all && saved == lib.filter ? Color.selectionInk : .primary)
            }
        }.buttonStyle(.plain).font(.system(size: 12))
    }

    private var saveForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save smart collection").font(.headline)
            StudioForm {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Applies the current search and filters to all photos in this project.")
                        .foregroundStyle(.secondary)
                    TextField("Name", text: $name).textFieldStyle(StudioFieldStyle())
                    if duplicate { Text("This name is already in use.").foregroundStyle(Color.selectionInk) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { saving = false }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    lib.saveFilter(named: title)
                    saving = false
                }.buttonStyle(StudioButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction).disabled(title.isEmpty || duplicate)
            }.buttonStyle(StudioButtonStyle())
        }
    }
}
