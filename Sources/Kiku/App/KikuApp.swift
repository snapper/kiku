import AppKit
import SwiftUI
import KikuCore

@main
struct KikuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: TranscriptStore
    @StateObject private var model: AppModel

    init() {
        AppLog.info("app", "kiku \(AppInfo.version) launched on \(ProcessInfo.processInfo.operatingSystemVersionString)")
        // Must run before anything reads settings or the library.
        AppMigration.runIfNeeded()
        let store = TranscriptStore()
        _store = StateObject(wrappedValue: store)
        _model = StateObject(wrappedValue: AppModel(store: store))
    }

    var body: some Scene {
        WindowGroup("kiku \(AppInfo.version)") {
            RootView()
                .environmentObject(store)
                .environmentObject(model)
                // Keep ≥ sidebar min (200) + widest detail minimum (340 + 280) + dividers, or the
                // split view squeezes into the sidebar.
                .frame(minWidth: 860, minHeight: 560)
                .onAppear {
                    appDelegate.model = model
                    WatchFolder.shared.start(model: model)
                    LiveActivityMonitor.shared.start()
                }
        }
        .commands {
            // Navigation that works even if the sidebar can't be used.
            CommandGroup(after: .help) {
                Button("Show kiku Log") { AppLog.revealInFinder() }
            }
            CommandGroup(after: .sidebar) {
                Button("Ask All Recordings") { model.selection = .library }
                    .keyboardShortcut("1")
                Button("People") { model.selection = .people }
                    .keyboardShortcut("2")
                Divider()
            }
            CommandGroup(after: .newItem) {
                Button("Add Audio Files…") { NotificationCenter.default.post(name: .openFiles, object: nil) }
                    .keyboardShortcut("o")
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable via `swift run` (no .app bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Files dropped on the Dock icon or opened with "Open With → kiku".
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in self.model?.enqueue(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

extension Notification.Name {
    static let openFiles = Notification.Name("kiku.openFiles")
}
