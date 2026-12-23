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
                Button { choose() } label: { Image(systemName: "plus") }.help("Add XMP files or folders")
            }.buttonStyle(.plain).disabled(lib.scanning)
            if !lib.presets.isEmpty {
                Picker("Preset", selection: $chosen) {
                    Text("Choose preset…").tag(URL?.none)
                    ForEach(lib.presets) { preset in
                        Text(preset.name).tag(Optional(preset.id))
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
                Text(lib.scanning ? "Reading presets…" : "No XMP presets found").foregroundStyle(.secondary)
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
        if let xmp = UTType(filenameExtension: "xmp") { panel.allowedContentTypes = [xmp] }
        if panel.runModal() == .OK { lib.loadPresets(adding: panel.urls) }
    }
}
