import WidgetKit
import SwiftUI
import UsageInfoCore

/// Optional WidgetKit Extension target for macOS builds signed with an Apple Developer Team ID & App Groups.
struct UsageTimelineEntry: TimelineEntry {
    let date: Date
    let payload: WidgetSnapshotPayload?
}

struct UsageTimelineProvider: TimelineProvider {
    private let store = WidgetSnapshotStore()

    func placeholder(in context: Context) -> UsageTimelineEntry {
        UsageTimelineEntry(
            date: Date(),
            payload: WidgetSnapshotPayload(providers: [
                QuotaSnapshot(
                    id: .claude,
                    displayName: "Claude Usage",
                    planBadge: "Pro",
                    windows: [
                        QuotaWindow(kind: .fiveHour, label: "5-Hour Window", usedPercent: 20, resetDescription: "Resets in 4h 54m"),
                        QuotaWindow(kind: .weekly, label: "Weekly", usedPercent: 51, resetDescription: "Resets Mon 2:59 PM")
                    ]
                )
            ])
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (UsageTimelineEntry) -> Void) {
        completion(UsageTimelineEntry(date: Date(), payload: store.readLatest()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageTimelineEntry>) -> Void) {
        let entry = UsageTimelineEntry(date: Date(), payload: store.readLatest())
        let next = Calendar.current.date(byAdding: .minute, value: 5, to: Date()) ?? Date().addingTimeInterval(300)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct UsageWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: UsageTimelineEntry

    var body: some View {
        let providers = entry.payload?.providers ?? []
        let mode = entry.payload?.percentDisplayMode ?? .used
        Group {
            switch family {
            case .systemSmall:
                smallBody(providers.first, mode: mode)
            default:
                mediumBody(Array(providers.prefix(4)), mode: mode)
            }
        }
        .containerBackground(for: .widget) {
            Color(nsColor: .windowBackgroundColor)
        }
    }

    private func smallBody(_ snap: QuotaSnapshot?, mode: PercentDisplayMode) -> some View {
        let pct = snap?.primaryWindow?.usedPercent ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(snap?.id.shortName ?? "UsageInfo")
                    .font(.caption.bold())
                Spacer()
                if let badge = snap?.planBadge {
                    Text(badge)
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
            }
            Text(mode.formatWithSuffix(used: pct))
                .font(.system(size: 28, weight: .bold).monospacedDigit())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(snap?.primaryWindow?.label ?? "5-Hour Window")
                .font(.caption2)
                .foregroundStyle(.secondary)
            ProgressView(value: mode.displayValue(forUsed: pct), total: 100)
                .tint(pct >= 90 ? .red : (pct >= 75 ? .orange : .green))
        }
    }

    private func mediumBody(_ providers: [QuotaSnapshot], mode: PercentDisplayMode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("UsageInfo")
                    .font(.caption.bold())
                Spacer()
                Text("\(providers.count) Active")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(providers) { snap in
                    let p1 = snap.primaryWindow?.usedPercent ?? 0
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(snap.id.shortName).font(.caption2.bold())
                            Spacer()
                            Text(mode.formatWithSuffix(used: p1)).font(.caption2.monospacedDigit())
                        }
                        ProgressView(value: mode.displayValue(forUsed: p1), total: 100)
                            .tint(p1 >= 90 ? .red : (p1 >= 75 ? .orange : .green))
                    }
                }
            }
        }
    }
}

@main
struct UsageInfoWidgetBundle: WidgetBundle {
    var body: some Widget {
        UsageInfoStatusWidget()
    }
}

struct UsageInfoStatusWidget: Widget {
    let kind: String = "UsageInfoStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: UsageTimelineProvider()) { entry in
            UsageWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("AI Usage Limits")
        .description("Track 5-hour and weekly usage across Claude, Antigravity, OpenAI, and Cursor.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
