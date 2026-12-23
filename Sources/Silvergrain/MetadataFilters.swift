import SwiftUI
import Grain

struct MetadataFilters: View {
    let lib: Library

    var body: some View {
        VStack(spacing: 0) {
            ForEach(MetadataField.allCases, id: \.self) { field in
                MetadataRow(lib: lib, field: field)
            }
        }.font(.system(size: 11)).buttonStyle(.plain)
    }
}

private struct MetadataRow: View {
    let lib: Library
    let field: MetadataField
    @ViewState private var showing = false

    private var summary: String {
        guard let range = lib.metadata.ranges[field] else { return "Any" }
        let first = field.label(range.lowerBound)
        if range.lowerBound == range.upperBound { return first }
        return first + " to " + field.label(range.upperBound)
    }

    var body: some View {
        HStack(spacing: 5) {
            Button { showing.toggle() } label: {
                HStack(spacing: 4) {
                    Text(field.rawValue).fixedSize()
                    Spacer(minLength: 1)
                    Text(summary).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(lib.metadata.ranges[field] == nil ? Color.secondary : .amber)
                }.contentShape(Rectangle())
            }
            .help(field.rawValue + " · " + summary)
            .popover(isPresented: $showing, arrowEdge: .trailing) {
                MetadataChoices(lib: lib, field: field)
            }
            if lib.metadata.ranges[field] != nil {
                Button { lib.metadata.ranges[field] = nil } label: { Image(systemName: "xmark") }
                    .help("Clear " + field.rawValue.lowercased())
            } else {
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).allowsHitTesting(false)
            }
        }.padding(.horizontal, 4).frame(height: 22)
    }
}

private struct MetadataChoices: View {
    let lib: Library
    let field: MetadataField
    @ViewState private var query = ""
    @ViewState private var anchor: MetadataValue?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let counts = lib.counts(for: field)
        let choices = counts.keys.filter { query.isEmpty || field.label($0).localizedCaseInsensitiveContains(query) }.sorted()
        let range = lib.metadata.ranges[field]
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(field.rawValue).font(.headline)
                Spacer()
                Button("Clear") {
                    lib.metadata.ranges[field] = nil
                    anchor = nil
                }.disabled(range == nil)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if field.supportsRange {
                Text("Click a value, then Shift-click another for a range.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Find a value", text: $query).textFieldStyle(.roundedBorder)
            if choices.isEmpty {
                Text("No matching values").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(choices, id: \.self) { choice in
                        let selected = range?.contains(choice) == true
                        Button {
                            let end = NSEvent.modifierFlags.contains(.shift) ? anchor ?? range?.lowerBound : nil
                            lib.metadata.select(field, value: choice, through: end)
                            if end == nil { anchor = choice }
                            if !field.supportsRange || choice == .missing { dismiss() }
                        } label: {
                            HStack {
                                Image(systemName: "checkmark").opacity(selected ? 1 : 0)
                                Text(field.label(choice)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("\(counts[choice, default: 0])").foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.horizontal, 6).frame(height: 24)
                            .background(selected ? Color.white.opacity(0.12) : .clear)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(field.label(choice))
                    }
                }
            }.frame(height: CGFloat(min(10, choices.count) * 24))
        }.padding(12).frame(width: 310).font(.system(size: 12))
    }
}
