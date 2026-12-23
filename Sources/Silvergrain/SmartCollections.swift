import SwiftUI
import Grain

struct SmartCollections: View {
    let lib: Library
    @ViewState private var saving = false
    @ViewState private var name = ""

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
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Save smart collection").font(.headline)
                            Text("Applies the current search and filters to all photos in this project.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                            if duplicate { Text("This name is already in use.").foregroundStyle(Color.amber) }
                            HStack {
                                Spacer()
                                Button("Cancel") { saving = false }.keyboardShortcut(.cancelAction)
                                Button("Save") {
                                    lib.saveFilter(named: title)
                                    saving = false
                                }.keyboardShortcut(.defaultAction).disabled(title.isEmpty || duplicate)
                            }.buttonStyle(.bordered)
                        }.padding(14).frame(width: 295)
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
                    Menu {
                        Button("Apply filters") { lib.recall(saved) }
                        Button("Delete smart collection", role: .destructive) { lib.deleteFilter(saved) }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .padding(.horizontal, 6).frame(height: 23)
                .foregroundStyle(lib.scope == .all && saved == lib.filter ? Color.amber : .primary)
            }
        }.buttonStyle(.plain).font(.system(size: 12))
    }
}
