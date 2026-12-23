import SwiftUI
import Grain
import UniformTypeIdentifiers

struct PresetPanel: View {
    let lib: Library
    @ViewState private var chosen: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                SectionTitle("Presets")
                Spacer()
                Button { lib.loadPresets() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan preset locations")
                Button { choose() } label: { Image(systemName: "plus") }.help("Add XMP or Lightroom template files, or a catalogue preset folder")
            }.buttonStyle(.plain).disabled(lib.scanning)
            if !lib.presets.isEmpty {
                let grouped = Dictionary(grouping: lib.presets, by: \.name)
                Picker("Preset", selection: $chosen) {
                    Text("Choose preset…").tag(URL?.none)
                    ForEach(lib.presets) { preset in
                        let duplicate = (grouped[preset.name]?.count ?? 0) > 1
                        let parent = preset.id.deletingLastPathComponent().lastPathComponent
                        let label = duplicate ? "\(preset.name) · \(parent)/\(preset.id.lastPathComponent)" : preset.name
                        Text(label).tag(Optional(preset.id)).help(preset.id.path)
                    }
                }.labelsHidden()
                if let preset = lib.presets.first(where: { $0.id == chosen }) {
                    let unavailable = preset.unsupported + (preset.supported.contains("LensProfileEnable") && lib.selection.contains { !$0.correctable } ? ["Lens profile on some frames"] : [])
                    if !unavailable.isEmpty {
                        Text("Unmapped · " + unavailable.joined(separator: ", "))
                            .foregroundStyle(Color.amber).textSelection(.enabled)
                    }
                    Button("Apply to selection (\(lib.selected.count))") {
                        lib.draft = nil
                        lib.before = false
                        lib.change { preset.apply(to: &$0.edits) }
                    }.disabled(preset.supported.isEmpty || lib.current == nil)
                    Text("Approximate · " + preset.supported.joined(separator: ", ")).foregroundStyle(.secondary)
                }
            } else {
                Text(lib.scanning ? "Reading presets…" : "No develop presets found").foregroundStyle(.secondary)
            }
            if !lib.presetFailures.isEmpty {
                Button("\(lib.presetFailures.count) failed to load") { lib.error = lib.presetFailures.prefix(8).joined(separator: "\n") }
            }
        }.font(.system(size: 11)).controlSize(.small)
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.title = "Choose develop presets or a catalogue preset folder"
        panel.canChooseFiles = true
        panel.allowedContentTypes = Preset.extensions.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { lib.loadPresets(adding: panel.urls) }
    }
}
