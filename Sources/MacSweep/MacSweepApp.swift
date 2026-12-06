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
        if !Permissions.hasFullDiskAccess { Permissions.registerForFullDiskAccess() }
        NSApp.activate(ignoringOtherApps: true)
        // Make sure the window fits on smaller screens (for example a 13 inch MacBook Air).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            for w in NSApp.windows where w.isVisible {
                guard let screen = w.screen ?? NSScreen.main else { continue }
                let vf = screen.visibleFrame
                var f = w.frame
                f.size.width = min(f.width, vf.width)
                f.size.height = min(f.height, vf.height)
                f.origin.x = min(max(f.minX, vf.minX), vf.maxX - f.width)
                f.origin.y = min(max(f.minY, vf.minY), vf.maxY - f.height)
                if f != w.frame { w.setFrame(f, display: true) }
            }
        }
    }
}
