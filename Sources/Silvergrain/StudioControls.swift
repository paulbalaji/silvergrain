import SwiftUI

extension View {
    func studioOverlay<Panel: View>(presented: Bool, cancel: @escaping () -> Void,
                                    @ViewBuilder panel: () -> Panel) -> some View {
        disabled(presented)
            .allowsHitTesting(!presented)
            .accessibilityHidden(presented)
            .overlay {
                if presented {
                    ZStack {
                        Color.black.opacity(0.55)
                            .onTapGesture(perform: cancel)
                            .accessibilityHidden(true)
                        panel()
                            .accessibilityAddTraits(.isModal)
                            .shadow(color: .black.opacity(0.35), radius: 14, y: 5)
                    }
                }
            }
    }
}

@MainActor private func availableStudioSpace() -> CGSize {
    let window = NSApp.mainWindow?.sheetParent ?? NSApp.mainWindow
    let screen = (window?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
    let workspace = window?.contentLayoutRect.size ?? screen
    return CGSize(width: max(1, min(screen.width - 40, workspace.width - 24)),
                  height: max(1, min(screen.height - 80, workspace.height - 28)))
}

/// Use the workspace as the sizing reference. Measuring the sheet itself
/// would shrink it again every time the presentation resized.
struct StudioPresentation<Content: View>: View {
    @ViewBuilder let content: (CGSize) -> Content
    @ViewState private var space = availableStudioSpace()

    var body: some View {
        content(space)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { _ in
                space = availableStudioSpace()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { _ in
                space = availableStudioSpace()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                space = availableStudioSpace()
            }
    }
}

/// Keep a short form at its natural height. Only the fields scroll when the
/// available space shrinks, leaving header and action rows in place.
struct StudioForm<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewState private var height: CGFloat = 80

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealHeight: height, maxHeight: height)
    }
}

struct StudioButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: primary ? .semibold : .regular))
            .lineLimit(1).padding(.horizontal, 11).frame(height: 24)
            .foregroundStyle(primary ? Color.black : Color(white: 0.92))
            .background(primary ? Color(white: 0.8) : Color(white: 0.29))
            .brightness(configuration.isPressed ? -0.12 : 0)
            .border(.black.opacity(0.74), width: 0.75)
            .contentShape(Rectangle()).opacity(enabled ? 1 : 0.44)
    }
}

struct StudioFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain).font(.system(size: 12)).padding(.horizontal, 7)
            .frame(height: 24).background(Color(white: 0.105)).border(.black.opacity(0.74), width: 0.75)
    }
}

struct StudioToggleStyle: ToggleStyle {
    var mixed = false
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: mixed ? "minus" : "checkmark").font(.system(size: 9, weight: .bold))
                    .opacity(mixed || configuration.isOn ? 1 : 0)
                    .frame(width: 13, height: 13).background(Color(white: 0.105))
                    .border(.white.opacity(0.28), width: 0.75)
                configuration.label
            }.font(.system(size: 11)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            if mixed {
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.checkbox).accessibilityValue("Mixed")
            } else {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
            }
        }
    }
}

struct StudioPicker<T: Hashable>: View {
    let label: String
    @Binding var selection: T
    let options: [T]
    let inline: Alignment?
    let title: (T) -> String
    @ViewState private var showing = false
    @ViewState private var hovering = false
    @ViewState private var cursor = 0
    @ViewState private var controlWidth: CGFloat = 0
    @FocusState private var navigating: Bool

    init(_ label: String, selection: Binding<T>, options: [T], inline: Alignment? = nil, title: @escaping (T) -> String) {
        self.label = label
        _selection = selection
        self.options = options
        self.inline = inline
        self.title = title
    }

    var body: some View {
        Button { open() } label: {
            HStack(spacing: 5) {
                Text(title(selection)).lineLimit(1).truncationMode(.middle)
                if inline == nil { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.system(size: inline == nil ? 11 : 11.5))
            .padding(.horizontal, inline == nil ? 7 : 0)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: inline ?? .leading)
            .background(inline != nil ? Color.clear : Color(white: hovering || showing ? 0.27 : 0.21))
            .border(.black.opacity(inline == nil ? 0.7 : 0), width: 0.75)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(options.isEmpty)
        .onHover { hovering = $0 }
        .accessibilityLabel(label).accessibilityValue(title(selection))
        .accessibilityAdjustableAction { direction in
            guard !options.isEmpty else { return }
            let current = options.firstIndex(of: selection) ?? -1
            let next = direction == .increment ? current + 1 : current - 1
            choose(min(options.count - 1, max(0, next)))
        }
        .help(label + " · " + title(selection))
        .onKeyPress(keys: [.upArrow, .downArrow]) { _ in open(); return .handled }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { controlWidth = $0 }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            StudioPresentation { space in
                choices
                    .frame(width: min(space.width, min(340, max(210, controlWidth))),
                           height: min(space.height * 0.45, CGFloat(max(1, min(16, options.count))) * 23))
                    .padding(.vertical, 5).background(Color(white: 0.14)).preferredColorScheme(.dark)
            }
        }
    }

    private func open() {
        guard !options.isEmpty else { return }
        cursor = options.firstIndex(of: selection) ?? 0
        showing = true
    }

    private func choose(_ index: Int) {
        guard options.indices.contains(index) else { return }
        selection = options[index]
        showing = false
    }

    private var choices: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(options.indices, id: \.self) { i in
                        let item = options[i]
                        let selected = selection == item
                        Button { choose(i) } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                                    .opacity(selected ? 1 : 0).frame(width: 13)
                                Text(title(item)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 1)
                            }
                            .frame(height: 23).padding(.horizontal, 7)
                            .background(i == cursor ? Color(white: 0.32) : .clear)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).focusable(false).id(i)
                        .onHover { if $0 { cursor = i } }
                        .help(title(item)).accessibilityLabel(title(item))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .font(.system(size: 12))
            .focusable().focusEffectDisabled().focused($navigating)
            .onAppear {
                navigating = true
                proxy.scrollTo(cursor, anchor: .center)
            }
            .onKeyPress { key in
                switch key.key {
                case .upArrow: cursor = max(0, cursor - 1)
                case .downArrow: cursor = min(options.count - 1, cursor + 1)
                case .home: cursor = 0
                case .end: cursor = options.count - 1
                case .return, .space: choose(cursor); return .handled
                case .escape: showing = false; return .handled
                default: return .ignored
                }
                proxy.scrollTo(cursor)
                return .handled
            }
        }
    }
}

struct StudioMenuRowStyle: ButtonStyle {
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundStyle(configuration.role == .destructive ? Color.red : .primary)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
            .background(hovered || configuration.isPressed ? Color.white.opacity(0.12) : .clear)
            .onHover { hovered = $0 }
    }
}
