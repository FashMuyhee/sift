import AppKit
import SwiftUI

/// First-run screen: explains Full Disk Access, walks through granting it, and moves on
/// by itself once macOS reports the grant.
struct PermissionView: View {
    @Environment(AppModel.self) private var model
    let onSkip: () -> Void

    @State private var openedSettings = false

    var body: some View {
        ScrollView {
            VStack(spacing: 30) {
                header
                steps
                promises
                actions
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 32)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .task {
            // Poll while this screen is up; macOS posts no notification for the grant.
            while !Task.isCancelled {
                model.refreshAccess()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            SymbolTile(symbol: "internaldrive.fill", color: .accentColor, size: 76)
                .shadow(color: .accentColor.opacity(0.3), radius: 18, y: 8)
            Text("Let Sift see your whole disk")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
            Text("macOS hides Mail, Messages, Safari and other app data until you turn on Full Disk Access. Without it, gigabytes stay invisible to the scan.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var steps: some View {
        VStack(spacing: 0) {
            StepRow(number: 1, title: "Open Full Disk Access",
                    detail: "System Settings › Privacy & Security", done: openedSettings) {
                Button("Open") { openSettings() }
            }
            Divider().padding(.leading, 52)
            StepRow(number: 2, title: "Switch on Sift",
                    detail: "Not in the list? Drag this icon into it.", done: false) {
                DraggableAppIcon()
            }
            Divider().padding(.leading, 52)
            StepRow(number: 3, title: "Come back here",
                    detail: "If macOS offers Quit & Reopen, choose it. Sift picks up the change.",
                    done: model.hasFullDiskAccess) {
                if model.hasFullDiskAccess {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
                } else if openedSettings {
                    ProgressView().controlSize(.small).help("Waiting for access")
                }
            }
        }
        .card()
    }

    private var promises: some View {
        HStack(alignment: .top, spacing: 18) {
            Promise(symbol: "lock.fill", text: "Everything stays on this Mac")
            Promise(symbol: "eye.fill", text: "Scanning only reads")
            Promise(symbol: "hand.raised.fill", text: "Nothing is deleted without your review")
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button {
                openSettings()
            } label: {
                Text("Open System Settings").frame(minWidth: 220)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)

            Button("Continue Without Full Access", action: onSkip)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
    }

    private func openSettings() {
        FullDiskAccess.openSettings()
        withAnimation(.smooth) { openedSettings = true }
    }
}

private struct StepRow<Accessory: View>: View {
    let number: Int
    let title: String
    let detail: String
    let done: Bool
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(.green) : AnyShapeStyle(.quaternary))
                if done {
                    Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.callout.weight(.semibold).monospacedDigit())
                }
            }
            .frame(width: 30, height: 30)
            .contentTransition(.symbolEffect(.replace))

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

private struct Promise: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint)
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Sift's own icon as a file drag, so it can be dropped into the Full Disk Access list.
private struct DraggableAppIcon: View {
    var body: some View {
        // Sift has no icon file yet, so the Finder icon would be blank; draw the tile instead.
        SymbolTile(symbol: "internaldrive.fill", color: .accentColor, size: 40)
            .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
            .help("Drag into the Full Disk Access list")
            .accessibilityLabel("Sift app icon, drag into the Full Disk Access list")
    }
}
