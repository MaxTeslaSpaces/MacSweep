import SwiftUI
import MacSweepCore

@main
struct MacSweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("MacSweep") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 900, idealWidth: 1200, minHeight: 560, idealHeight: 800)
                .onAppear { state.checkForUpdates(userInitiated: false) }
        }
        .defaultSize(width: 1200, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { state.checkForUpdates(userInitiated: true) }
            }
            CommandGroup(replacing: .newItem) {
                Button("Scan Entire Mac") { state.startScan(.wholeMac) }.keyboardShortcut("r")
                Button("Scan Home Folder") { state.startScan(.home) }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandGroup(after: .help) {
                Button("Show Cleanup History") { NSWorkspace.shared.open(Log.url) }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
