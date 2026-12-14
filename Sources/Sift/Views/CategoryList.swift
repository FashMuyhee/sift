import SiftCore
import SwiftUI

/// "Where your space goes": one row per category. Each row opens the category's own screen.
struct CategoryList: View {
    @Environment(AppModel.self) private var model
    let breakdown: StorageBreakdown

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Where your space goes", detail: "Open a category to see what's in it.")
            VStack(spacing: 0) {
                ForEach(Array(breakdown.sorted.enumerated()), id: \.element.category) { index, row in
                    if index > 0 { Divider().padding(.leading, 64) }
                    NavigationRow(
                        symbol: row.category.symbol, color: row.category.color,
                        title: row.category.title, subtitle: row.category.blurb,
                        bytes: row.bytes, fraction: Double(row.bytes) / Double(usedBytes)
                    ) {
                        model.path.append(.category(row.category))
                    } trailing: {
                        Percent(value: Double(row.bytes) / Double(usedBytes))
                    }
                }
                if model.hiddenBytes > 0 {
                    Divider().padding(.leading, 64)
                    NavigationRow(
                        symbol: Hidden.symbol, color: .gray, title: Hidden.title, subtitle: Hidden.blurb,
                        bytes: model.hiddenBytes, fraction: Double(model.hiddenBytes) / Double(usedBytes),
                        action: nil
                    ) {
                        Percent(value: Double(model.hiddenBytes) / Double(usedBytes))
                    }
                }
            }
            .listPanel()
        }
    }

    private var usedBytes: UInt64 { max(model.volume?.usedBytes ?? breakdown.total, 1) }
}

struct Percent: View {
    let value: Double

    var body: some View {
        Text(value, format: .percent.precision(.fractionLength(0)))
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

struct SectionHeader: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title2.bold())
            Text(detail).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.top, 10)
    }
}

/// Thin bar showing a share of a whole.
struct ProportionBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(color.gradient)
                .frame(width: max(3, proxy.size.width * min(max(fraction, 0), 1)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
