import AppKit
import SiftCore
import SwiftUI

@main
struct SiftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @AppStorage("showMenuBarExtra") private var showMenuBar = true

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
                Button(model.phase == .finished ? "Rescan" : "Scan Disk") {
                    model.phase == .finished ? model.rescan() : model.startScan()
                }
                .keyboardShortcut("r")
                .disabled(model.phase == .scanning || model.refreshing)
                Button("Full Scan") { model.startScan() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.phase == .scanning)
                Button("Stop Scan") { model.cancelScan() }
                    .keyboardShortcut(".")
                    .disabled(model.phase != .scanning)
            }
            CommandMenu("Go") {
                Button("Home") { model.path = [] }
                    .keyboardShortcut("1")
                Button("Developer") { model.path = [.developer] }
                    .keyboardShortcut("2")
                    .disabled(model.developer == nil)
                Button("Duplicates") { model.path = [.duplicates] }
                    .keyboardShortcut("3")
                    .disabled(model.result == nil)
                Button("Applications") { model.path = [.apps] }
                    .keyboardShortcut("4")
                    .disabled(model.result == nil)
            }
        }

        MenuBarExtra("Sift", systemImage: "internaldrive", isInserted: $showMenuBar) {
            MenuBarPanel().environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run Sift`) rather than from Sift.app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// With the menu bar item on, closing the window leaves Sift in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(UserDefaults.standard.object(forKey: "showMenuBarExtra") as? Bool ?? true)
    }
}
