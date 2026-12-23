import SwiftUI
import Grain

struct CardMonitor: ViewModifier {
    let lib: Library
    @ViewState private var offers = [URL]()
    private let notifications = NSWorkspace.shared.notificationCenter

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if let card = offers.first, !lib.presenting {
                    HStack(spacing: 12) {
                        Label("Camera card connected", systemImage: "sdcard")
                        Text(card.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Dismiss") { offers.removeAll { $0 == card } }
                        Button("Import photos…") {
                            offers.removeAll { $0 == card }
                            lib.offeredCard = card
                            lib.sheet = .ingest
                        }.disabled(lib.job != nil).buttonStyle(StudioButtonStyle(primary: true))
                    }.buttonStyle(StudioButtonStyle()).font(.system(size: 12)).padding(.horizontal, 16).frame(height: 36).background(Color.panel)
                }
            }
            .onAppear { lib.startMonitoring() }
            .onDisappear { lib.stopMonitoring() }
            .onChange(of: lib.canUpdateOriginals) { lib.monitor?.resume() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                lib.monitor?.request()
            }
            .onReceive(notifications.publisher(for: NSWorkspace.didMountNotification)) { event in
                lib.monitor?.watchFolders()
                lib.monitor?.request()
                guard let volume = event.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
                      let card = CardImport.volume(containing: volume), !offers.contains(card),
                      !lib.importCards.contains(card) else { return }
                offers.append(card)
            }
            .onReceive(notifications.publisher(for: NSWorkspace.didUnmountNotification)) { event in
                lib.monitor?.request()
                guard let volume = event.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                offers.removeAll { $0.path == volume.path }
                guard lib.importCards.contains(where: { $0.path == volume.path }) || lib.offeredCard?.path == volume.path else { return }
                lib.job?.cancel()
                if lib.sheet == .ingest { lib.sheet = nil }
                lib.offeredCard = nil
                lib.importCards.removeAll()
                lib.error = "Card disconnected. Completed imports were kept. Reconnect the card to retry."
            }
            .onChange(of: lib.sheet) {
                if lib.sheet != .ingest {
                    lib.offeredCard = nil
                    if lib.job == nil { lib.importCards.removeAll() }
                }
            }
            .onChange(of: lib.job == nil) {
                if lib.job == nil { lib.importCards.removeAll() }
            }
    }
}
