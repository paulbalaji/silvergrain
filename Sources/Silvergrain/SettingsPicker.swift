import Grain
import SwiftUI

struct SettingsPicker: View {
    let lib: Library
    let syncing: Bool
    @ViewState var groups: Set<EditGroup>

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let source = lib.active {
                    FrameView(engine: lib.viewer, photo: source, edge: 640)
                        .frame(width: 72, height: 48).background(Color.stage).border(.black)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(syncing ? "Synchronize Settings" : "Copy Settings")
                            .font(.system(size: 16, weight: .medium))
                        Text(source.name).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if syncing {
                    let count = lib.selected.count - 1
                    Text(count == 1 ? "To 1 other photo" : "To \(count) other photos")
                        .fixedSize().foregroundStyle(Color.selectionInk)
                }
            }
            .lineLimit(1).padding(.horizontal, 14).padding(.vertical, 9)
            PanelRule()
            HStack(alignment: .top, spacing: 0) {
                column {
                    field(.profile)
                    section("Basic", [.whiteBalance, .exposure, .contrast, .highlights, .shadows,
                                      .whites, .blacks, .texture, .clarity, .dehaze, .vibrance, .saturation])
                }
                Divider()
                column {
                    section("Curve", [.parametricCurve, .pointCurve])
                    field(.mixer)
                    field(.grading)
                    field(.calibration)
                    section("Detail", [.sharpening, .luminanceNoise, .colorNoise])
                }
                Divider()
                column {
                    section("Lens Corrections", [.lensProfile, .distortion, .lensVignette])
                    field(.transform)
                    section("Effects", [.vignette, .grain])
                    field(.crop)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 14).background(Color(white: 0.215))
            PanelRule()
            HStack(spacing: 6) {
                Button("Check All") { groups = Set(EditGroup.allCases) }
                Button("Check None") { groups.removeAll() }
                Button("Modified") { groups = lib.active?.edits.modifiedGroups ?? [] }
                    .help("Select only settings that differ from the original defaults")
                Button("Default") { groups = EditGroup.standard }
                    .help("Exclude lens corrections, transform, crop and rotation")
                Spacer(minLength: 8)
                Button("Cancel") { lib.cancelPresentation() }.keyboardShortcut(.cancelAction)
                Button(syncing ? "Synchronize" : "Copy") { lib.confirmSettings(groups) }
                    .buttonStyle(StudioButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
                    .disabled(groups.isEmpty)
            }.padding(14)
        }
        .font(.system(size: 12)).buttonStyle(StudioButtonStyle())
        .toggleStyle(StudioToggleStyle()).frame(width: 676)
        .background(Color.panel).border(.black).contentShape(Rectangle())
    }

    private func column<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
    }

    private func section(_ title: String, _ fields: [EditGroup]) -> some View {
        let all = groups.isSuperset(of: fields)
        return VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: Binding(get: { all }, set: { on in
                if on { groups.formUnion(fields) } else { groups.subtract(fields) }
            })) {
                Text(title).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            }
            .toggleStyle(StudioToggleStyle(mixed: !all && !groups.isDisjoint(with: fields)))
            ForEach(fields, id: \.self) { group in
                field(group).padding(.leading, 20)
            }
        }
    }

    private func field(_ group: EditGroup) -> some View {
        Toggle(isOn: Binding(get: { groups.contains(group) }, set: { on in
            if on { groups.insert(group) } else { groups.remove(group) }
        })) {
            Text(group.rawValue).lineLimit(1).minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        }
    }
}
