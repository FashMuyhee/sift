import AppKit
import SiftCore
import SwiftUI

/// The disk at a glance: free space, the capacity bar, and the scan control.
/// The bar shows used/free before a scan, fills as the scan runs, and splits into
/// categories once it is done.
struct DiskCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                headline
                Spacer(minLength: 16)
                scanButton
            }
            CapacityBar(segments: segments)
                .frame(height: 22)
            footer
        }
        .card()
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(model.volume?.name ?? "Startup Disk", systemImage: "internaldrive")
                .font(.headline)
                .foregroundStyle(.secondary)
            if let volume = model.volume {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(volume.availableBytes.formattedBytes)
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text("free")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text("\(volume.usedBytes.formattedBytes) used of \(volume.totalBytes.formattedBytes)")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var scanButton: some View {
        switch model.phase {
        case .scanning:
            Button("Stop", systemImage: "stop.fill") { model.cancelScan() }
                .buttonStyle(.glass)
                .controlSize(.extraLarge)
        case .idle:
            Button {
                model.startScan()
            } label: {
                Label("Scan Disk", systemImage: "sparkle.magnifyingglass").padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
        case .finished:
            Button {
                if NSEvent.modifierFlags.contains(.shift) { model.startScan() } else { model.rescan() }
            } label: {
                if model.refreshing {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Refreshing") }
                } else {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
            .disabled(model.refreshing)
            .help(model.pendingChanges > 0
                  ? "Re-reads only the \(model.pendingChanges.formatted()) folders that changed. Hold ⇧ for a full scan."
                  : "Re-reads what changed since the scan.")
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch model.phase {
        case .idle:
            HStack(spacing: 18) {
                LegendDot(color: .accentColor, title: "Used")
                LegendDot(color: Color.secondary.opacity(0.25), title: "Free")
                Spacer()
                Text("Scan to see what's using the space.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        case .scanning:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Scanning · \(model.progress.files.formatted()) files · \(model.progress.bytes.formattedBytes)")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Spacer()
                    Text(model.scanFraction, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.callout.weight(.medium))
                Text(Finder.display(model.progress.currentPath))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        case .finished:
            if let result = model.result {
                HStack {
                    Text(summary(result))
                    Spacer()
                    if model.pendingChanges > 0 && !model.refreshing {
                        Label("\(model.pendingChanges.formatted()) folders changed", systemImage: "circle.fill")
                            .symbolRenderingMode(.monochrome)
                            .imageScale(.small)
                            .contentTransition(.numericText())
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func summary(_ result: ScanResult) -> String {
        let seconds = result.duration.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))
        var text = "\(result.fileCount.formatted()) files in \(result.directoryCount.formatted()) folders, scanned in \(seconds)"
        if result.wasCancelled { text += " · stopped early" }
        if result.restrictedDirectories > 0 { text += " · \(result.restrictedDirectories) folders not readable" }
        return text
    }

    private var segments: [CapacityBar.Segment] {
        guard let volume = model.volume else { return [] }
        let total = volume.totalBytes
        switch model.phase {
        case .idle:
            return [.init(id: "used", bytes: volume.usedBytes, total: total, color: .accentColor)]
        case .scanning:
            let found = min(model.progress.bytes, volume.usedBytes)
            return [
                .init(id: "found", bytes: found, total: total, color: .accentColor),
                .init(id: "pending", bytes: volume.usedBytes - found, total: total,
                      color: .accentColor.opacity(0.3)),
            ]
        case .finished:
            guard let breakdown = model.breakdown else { return [] }
            var list = breakdown.sorted.map {
                CapacityBar.Segment(id: $0.category.rawValue, bytes: $0.bytes, total: total,
                                    color: $0.category.color, label: $0.category.title)
            }
            if model.hiddenBytes > 0 {
                list.append(.init(id: "hidden", bytes: model.hiddenBytes, total: total,
                                  color: .secondary.opacity(0.45), label: Hidden.title))
            }
            return list
        }
    }
}

/// Horizontal capacity bar in the style of System Settings › Storage.
struct CapacityBar: View {
    struct Segment: Identifiable {
        let id: String
        let bytes: UInt64
        let total: UInt64
        let color: Color
        var label: String? = nil
    }

    let segments: [Segment]

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(segments) { segment in
                    let fraction = Double(segment.bytes) / Double(max(segment.total, 1))
                    segment.color
                        .frame(width: max(fraction > 0 ? 3 : 0, proxy.size.width * fraction))
                        .help(segment.label.map { "\($0): \(segment.bytes.formattedBytes)" } ?? "")
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.18))
            .clipShape(.rect(cornerRadius: 7, style: .continuous))
        }
        .accessibilityElement()
        .accessibilityLabel("Disk usage")
        .accessibilityValue(segments.compactMap { s in s.label.map { "\($0) \(s.bytes.formattedBytes)" } }
            .joined(separator: ", "))
    }
}

private struct LegendDot: View {
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(title)
        }
    }
}
