import SiftCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("skippedFullDiskAccess") private var skippedAccess = false

    var body: some View {
        ZStack {
            if model.hasFullDiskAccess || skippedAccess {
                HomeView()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                PermissionView { withAnimation(.smooth) { skippedAccess = true } }
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.45), value: model.hasFullDiskAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
        }
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            ScrollView {
                VStack(spacing: 20) {
                    DiskCard()
                    if !model.hasFullDiskAccess {
                        LimitedAccessNote()
                    }
                    if model.phase == .finished, let breakdown = model.breakdown {
                        if let developer = model.developer, developer.totalBytes > 0 {
                            DeveloperSpotlight(report: developer)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        MoreTools()
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        RecentCleanups()
                        CategoryList(breakdown: breakdown)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        LargestFiles(files: model.largestFiles)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: 820)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Sift")
            .modifier(PickedToolbar())
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .category(let category): CategoryView(category: category)
                case .folder(let folder): FolderView(node: folder.node)
                case .developer: DeveloperView()
                case .devGroup(let group): DevGroupView(group: group)
                case .devTarget(let id): DevTargetView(id: id)
                case .duplicates: DuplicatesView()
                case .duplicateGroup(let id): DuplicateGroupView(id: id)
                case .apps: AppsView()
                case .app(let path): AppDetailView(path: path)
                case .orphans: OrphansView()
                }
            }
        }
        .sheet(isPresented: $model.showingReview, onDismiss: { model.closeReview() }) {
            ReviewSheet()
        }
    }
}

/// Shown when the person continued without Full Disk Access.
private struct LimitedAccessNote: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.trianglebadge.exclamationmark").font(.title3).foregroundStyle(.orange)
            Text("Protected folders are skipped until Full Disk Access is on.")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Turn On") { FullDiskAccess.openSettings() }
                .buttonStyle(.glass)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.orange.opacity(0.08), in: .rect(cornerRadius: 16, style: .continuous))
    }
}
