import AppKit
import SwiftUI

@main
struct SiftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Sift", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 620)
        }
        .defaultSize(width: 920, height: 780)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            // Every action is reachable from the menu bar, with a shortcut.
            CommandGroup(replacing: .newItem) {
                Button("Scan Disk") { model.startScan() }
                    .keyboardShortcut("r")
                    .disabled(model.phase == .scanning)
                Button("Stop Scan") { model.cancelScan() }
                    .keyboardShortcut(".")
                    .disabled(model.phase != .scanning)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run Sift`) rather than from Sift.app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
