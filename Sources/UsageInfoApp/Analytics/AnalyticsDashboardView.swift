import SwiftUI
import Charts
import UsageInfoCore

enum BreakdownTabMode: String, CaseIterable {
    case model = "Model"
    case day = "Day"
}

/// Full Usage, Limits & Settings window built on the unified UsageTheme design system.
struct AnalyticsDashboardView: View {
    @ObservedObject var coordinator: UsageCoordinator
    var onRunOnboarding: () -> Void = {}

    @State private var breakdownMode: BreakdownTabMode = .model
    @State private var settingsSection: SettingsSection = .general
    @State private var lastNonSettingsMode: AnalyticsMetricMode = .limits
    @State private var hoveredDate: Date?

    private var metricMode: AnalyticsMetricMode {
        coordinator.dashboardMetricMode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbarHeader
                .padding(.horizontal, UsageTheme.Spacing.dashboardPadding)
                .padding(.vertical, 14)

            Divider().overlay(UsageTheme.separator)

            ScrollView {
                switch metricMode {
                case .settings:
                    SettingsView(
                        coordinator: coordinator,
                        selectedSection: $settingsSection,
                        onRunOnboarding: onRunOnboarding
                    )
                    .padding(UsageTheme.Spacing.dashboardPadding)
                case .limits:
                    limitsGridView
                        .padding(UsageTheme.Spacing.dashboardPadding)
                case .cost, .tokens:
                    analyticsBodyView
                        .padding(UsageTheme.Spacing.dashboardPadding)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 580)
        .foregroundStyle(UsageTheme.ink)
        .onChange(of: coordinator.dashboardMetricMode) { _, newMode in
            if newMode != .settings {
                lastNonSettingsMode = newMode
            }
        }
        .onAppear {
            if coordinator.dashboardMetricMode != .settings {
                lastNonSettingsMode = coordinator.dashboardMetricMode
            }
            Task { await coordinator.refreshAnalytics(syncDisk: true) }
        }
    }

    // MARK: - Unified Top Toolbar

    private var toolbarHeader: some View {
        HStack(spacing: 12) {
            if metricMode == .settings {
                GhostActionButton(
                    title: nil,
                    systemImage: "chevron.left",
                    helpText: "Back to \(lastNonSettingsMode.label)"
                ) {
                    coordinator.dashboardMetricMode = lastNonSettingsMode
                }
            }

            Text(headerTitle)
                .font(.system(size: 16, weight: .bold))

            if metricMode == .cost || metricMode == .tokens {
                Menu {
                    Button("All Providers") {
                        coordinator.setDashboardProviderFilter(nil)
                    }
                    Divider()
                    ForEach([ProviderID.claude, .antigravity, .openai, .cursor], id: \.self) { id in
                        Button(id.defaultTitle) {
                            coordinator.setDashboardProviderFilter([id])
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(UsageTheme.inkMuted)
                        Text(filterTitle)
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(UsageTheme.inkMuted)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                            .fill(UsageTheme.controlTrack)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                            .strokeBorder(UsageTheme.cardStroke, lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if coordinator.isIndexingAnalytics && metricMode != .settings {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Syncing logs…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(UsageTheme.inkMuted)
                }
            }

            Spacer()

            // Contextual Secondary Picker: Settings sections OR Analytics time range
            if metricMode == .settings {
                GlassSegmentedControl(
                    items: SettingsSection.allCases.map { GlassSegmentedItem($0, $0.label) },
                    selection: settingsSection,
                    accentFill: false,
                    fontSize: 12,
                    horizontalPadding: 11,
                    verticalPadding: 5
                ) { section in
                    settingsSection = section
                }
            } else if metricMode == .cost || metricMode == .tokens {
                GlassSegmentedControl(
                    items: AnalyticsTimeRange.allCases.map { GlassSegmentedItem($0, $0.label) },
                    selection: coordinator.dashboardRange,
                    accentFill: false,
                    fontSize: 12,
                    horizontalPadding: 11,
                    verticalPadding: 5
                ) { range in
                    coordinator.setDashboardRange(range)
                }
            }

            // Primary Mode Picker: Cost | Tokens | Limits
            GlassSegmentedControl(
                items: AnalyticsMetricMode.primaryModes.map { GlassSegmentedItem($0, $0.label) },
                selection: coordinator.dashboardMetricMode,
                accentFill: true,
                fontSize: 12,
                horizontalPadding: 12,
                verticalPadding: 5
            ) { mode in
                coordinator.dashboardMetricMode = mode
            }

            GhostActionButton(
                title: nil,
                systemImage: coordinator.isIndexingAnalytics || coordinator.isRefreshing ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise",
                helpText: "Re-index local sessions & refresh limits (⌘R)"
            ) {
                Task {
                    await coordinator.refreshAll(force: true)
                    await coordinator.refreshAnalytics(syncDisk: true)
                }
            }

            GhostActionButton(
                title: nil,
                systemImage: metricMode == .settings ? "gearshape.fill" : "gearshape",
                isActive: metricMode == .settings,
                helpText: metricMode == .settings ? "Exit Settings" : "Settings (⌘,)"
            ) {
                if metricMode == .settings {
                    coordinator.dashboardMetricMode = lastNonSettingsMode
                } else {
                    lastNonSettingsMode = metricMode
                    coordinator.dashboardMetricMode = .settings
                }
            }
        }
    }

    private var headerTitle: String {
        switch metricMode {
        case .settings: return "Settings"
        case .limits: return "Plan Limits"
        case .cost, .tokens: return "Usage Analytics"
        }
    }

    private var filterTitle: String {
        guard let filter = coordinator.dashboardProviderFilter, !filter.isEmpty else {
            return "All Providers"
        }
        if filter.count == 1, let first = filter.first {
            return first.defaultTitle
        }
        return "\(filter.count) providers"
    }

    // MARK: - Analytics Body (Cost / Tokens)

    private var analyticsBodyView: some View {
        let report = coordinator.dashboardReport

        return VStack(alignment: .leading, spacing: UsageTheme.Spacing.dashboardGap) {
            // Row 1: Hero Summary Card + Interactive Chart Card
            HStack(alignment: .top, spacing: UsageTheme.Spacing.dashboardGap) {
                SurfaceCard(padding: UsageTheme.Spacing.dashboardCardPadding) {
                    heroSummaryColumn(report: report)
                }
                .frame(width: 300)

                SurfaceCard(padding: UsageTheme.Spacing.dashboardCardPadding) {
                    dailySeriesChartCard(report: report)
                }
                .frame(maxWidth: .infinity)
            }

            // Row 2: Totals + Cost by Type Card
            SurfaceCard(padding: UsageTheme.Spacing.dashboardCardPadding) {
                VStack(alignment: .leading, spacing: 18) {
                    totalsStrip(report: report)

                    if metricMode == .cost {
                        Divider().overlay(UsageTheme.separator)
                        costByTypeSection(report.costByType)
                    }
                }
            }

            // Row 3: Breakdown Table Card
            SurfaceCard(padding: UsageTheme.Spacing.dashboardCardPadding) {
                breakdownSection(report: report)
            }
        }
    }

    private func heroSummaryColumn(report: AnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(metricMode == .cost ? "Estimated Spend" : "Processed Volume")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(UsageTheme.inkMuted)

                Text(metricMode == .cost
                     ? QuotaFormatter.formatUSD(report.totals.totalCostUSD)
                     : QuotaFormatter.formatTokens(report.totals.processedTokens))
                    .font(.system(size: 32, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text("\(report.totals.sessionCount) sessions · \(report.range.label)")
                    .font(.system(size: 12))
                    .foregroundStyle(UsageTheme.inkMuted)
            }

            Divider().overlay(UsageTheme.separator)

            if report.providerShares.isEmpty {
                Text("No local session events found in \(report.range.label).")
                    .font(.system(size: 12.5))
                    .foregroundStyle(UsageTheme.inkMuted)
                    .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(report.providerShares) { share in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(UsageTheme.providerColor(share.provider))
                                    .frame(width: 8, height: 8)
                                Text(share.provider.defaultTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text(metricMode == .cost
                                     ? QuotaFormatter.formatUSD(share.totalCostUSD)
                                     : QuotaFormatter.formatTokens(share.totalTokens))
                                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                            }
                            let pct = metricMode == .cost ? share.costSharePercent : share.tokenSharePercent
                            Text("\(String(format: "%.1f%%", pct)) · \(share.sessionCount) sessions · \(QuotaFormatter.formatTokens(share.totalTokens)) tok")
                                .font(.system(size: 11))
                                .foregroundStyle(UsageTheme.inkMuted)
                                .padding(.leading, 15)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .frame(minHeight: 220, alignment: .topLeading)
    }

    private func dailySeriesChartCard(report: AnalyticsReport) -> some View {
        let title = report.range == .past24h
            ? (metricMode == .cost ? "Hourly Cost" : "Hourly Tokens")
            : (metricMode == .cost ? "Daily Cost" : "Daily Tokens")

        let hasNonZero = report.series.contains { $0.costUSD > 0 || $0.tokens > 0 }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(UsageTheme.inkMuted)
                Spacer()
                if let hoveredDate {
                    let hoveredPoints = pointsMatching(date: hoveredDate, in: report.series, range: report.range)
                    if !hoveredPoints.isEmpty {
                        hoverSummaryChip(date: hoveredDate, points: hoveredPoints, range: report.range)
                    }
                }
            }
            .frame(height: 26)

            ZStack {
                Chart(report.series) { pt in
                    let yVal = metricMode == .cost ? pt.costUSD : Double(pt.tokens)
                    AreaMark(
                        x: .value("Date", pt.date),
                        y: .value(metricMode.label, yVal)
                    )
                    .foregroundStyle(by: .value("Provider", pt.provider.defaultTitle))
                    .opacity(0.20)
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("Date", pt.date),
                        y: .value(metricMode.label, yVal)
                    )
                    .foregroundStyle(by: .value("Provider", pt.provider.defaultTitle))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)

                    if let hoveredDate, isSameBucket(pt.date, hoveredDate, range: report.range) {
                        RuleMark(x: .value("Hover", pt.date))
                            .foregroundStyle(UsageTheme.inkMuted.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                }
                .chartForegroundStyleScale([
                    ProviderID.claude.defaultTitle: UsageTheme.providerColor(.claude),
                    ProviderID.antigravity.defaultTitle: UsageTheme.providerColor(.antigravity),
                    ProviderID.openai.defaultTitle: UsageTheme.providerColor(.openai),
                    ProviderID.cursor.defaultTitle: UsageTheme.providerColor(.cursor)
                ])
                .chartLegend(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading) { val in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(UsageTheme.separator)
                        AxisValueLabel {
                            if let num = val.as(Double.self) {
                                Text(metricMode == .cost
                                     ? (num >= 1 ? String(format: "$%.0f", num) : String(format: "$%.2f", num))
                                     : QuotaFormatter.formatTokens(Int(num)))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(UsageTheme.inkMuted)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { val in
                        AxisValueLabel {
                            if let d = val.as(Date.self) {
                                Text(axisDateLabel(d, range: report.range))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(UsageTheme.inkMuted)
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { _ in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    hoveredDate = proxy.value(atX: loc.x, as: Date.self)
                                case .ended:
                                    hoveredDate = nil
                                }
                            }
                    }
                }
                .frame(height: 194)

                if !hasNonZero {
                    Text(coordinator.isIndexingAnalytics ? "Indexing local session logs…" : "No token activity in this window")
                        .font(.system(size: 12))
                        .foregroundStyle(UsageTheme.inkMuted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: UsageTheme.Radius.badge, style: .continuous)
                                .fill(UsageTheme.cardElevatedFill)
                        )
                }
            }
        }
    }

    private func hoverSummaryChip(date: Date, points: [AnalyticsSeriesPoint], range: AnalyticsTimeRange) -> some View {
        let nonZero = points.filter { $0.costUSD > 0 || $0.tokens > 0 }
        let displayPoints = nonZero.isEmpty ? Array(points.prefix(2)) : nonZero
        let totalCost = points.reduce(0) { $0 + $1.costUSD }
        let totalTok = points.reduce(0) { $0 + $1.tokens }

        return HStack(spacing: 8) {
            Text(axisDateLabel(date, range: range))
                .fontWeight(.semibold)
            ForEach(displayPoints) { p in
                Text("\(p.provider.shortName): \(metricMode == .cost ? QuotaFormatter.formatUSD(p.costUSD) : QuotaFormatter.formatTokens(p.tokens))")
                    .foregroundStyle(UsageTheme.providerColor(p.provider))
            }
            Text("Total: \(metricMode == .cost ? QuotaFormatter.formatUSD(totalCost) : QuotaFormatter.formatTokens(totalTok))")
                .fontWeight(.bold)
        }
        .font(.system(size: 11).monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous)
                .fill(UsageTheme.cardElevatedFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UsageTheme.Radius.segment, style: .continuous)
                .strokeBorder(UsageTheme.cardStroke, lineWidth: 0.8)
        )
    }

    private func totalsStrip(report: AnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Totals")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(UsageTheme.inkMuted)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .leading), count: 5), spacing: 10) {
                totalCell(title: "Processed tokens", value: QuotaFormatter.formatTokens(report.totals.processedTokens))
                totalCell(title: "Cached input", value: QuotaFormatter.formatTokens(report.totals.cachedInputTokens))
                totalCell(title: "Uncached input", value: QuotaFormatter.formatTokens(report.totals.uncachedInputTokens))
                totalCell(title: "Output", value: QuotaFormatter.formatTokens(report.totals.outputTokens))
                totalCell(title: "Cache savings", value: QuotaFormatter.formatUSD(report.totals.cacheSavingsUSD), valueColor: UsageTheme.green)
            }
        }
    }

    private func totalCell(title: String, value: String, valueColor: Color = UsageTheme.ink) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(UsageTheme.inkMuted)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 17.5, weight: .bold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                .fill(UsageTheme.cardElevatedFill)
        )
    }

    private func costByTypeSection(_ cost: CostByTypeBreakdown) -> some View {
        let items: [(id: String, label: String, usd: Double, color: Color)] = [
            ("input", "Input", cost.inputUSD, UsageTheme.inkMuted.opacity(0.65)),
            ("cache_read", "Cache read", cost.cacheReadUSD, UsageTheme.blue),
            ("cache_write", "Cache write", cost.cacheWriteUSD, UsageTheme.orange),
            ("output", "Output", cost.outputUSD, UsageTheme.green)
        ]
        let barSegments = items.map {
            ProportionalSegmentsBar.Segment(id: $0.id, value: $0.usd, color: $0.color)
        }

        return VStack(alignment: .leading, spacing: 10) {
            Text("Cost by Type")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(UsageTheme.inkMuted)

            ProportionalSegmentsBar(segments: barSegments, height: 8, spacing: 3)

            HStack(spacing: 18) {
                ForEach(items, id: \.id) { seg in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(seg.color)
                            .frame(width: 9, height: 9)
                        Text("\(seg.label) \(QuotaFormatter.formatUSD(seg.usd))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(UsageTheme.inkMuted)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func breakdownSection(report: AnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Breakdown")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                GlassSegmentedControl(
                    items: BreakdownTabMode.allCases.map { GlassSegmentedItem($0, $0.rawValue) },
                    selection: breakdownMode,
                    accentFill: false,
                    fontSize: 12,
                    horizontalPadding: 12,
                    verticalPadding: 4.5
                ) { mode in
                    breakdownMode = mode
                }
            }

            if breakdownMode == .model {
                modelBreakdownTable(rows: report.modelBreakdown)
            } else {
                dayBreakdownTable(rows: report.dayBreakdown)
            }
        }
    }

    private func modelBreakdownTable(rows: [ModelBreakdownRow]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("#").frame(width: 28, alignment: .leading)
                Text("Model").frame(maxWidth: .infinity, alignment: .leading)
                Text("Cost").frame(width: 96, alignment: .trailing)
                Text("Share").frame(width: 72, alignment: .trailing)
                Text("Tokens").frame(width: 96, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(UsageTheme.inkMuted)
            .padding(.bottom, 10)

            Divider().overlay(UsageTheme.separator)

            if rows.isEmpty {
                Text("No model usage recorded for this range.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(UsageTheme.inkMuted)
                    .padding(.vertical, 20)
            } else {
                ForEach(Array(rows.prefix(15).enumerated()), id: \.element.id) { idx, row in
                    VStack(spacing: 6) {
                        HStack {
                            Text("\(idx + 1)")
                                .foregroundStyle(UsageTheme.inkMuted)
                                .frame(width: 28, alignment: .leading)
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(UsageTheme.providerColor(row.provider))
                                    .frame(width: 7, height: 7)
                                Text(row.model)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(QuotaFormatter.formatUSD(row.costUSD))
                                .fontWeight(.semibold)
                                .frame(width: 96, alignment: .trailing)
                            Text(String(format: "%.1f%%", row.sharePercent))
                                .foregroundStyle(UsageTheme.inkMuted)
                                .frame(width: 72, alignment: .trailing)
                            Text(QuotaFormatter.formatTokens(row.tokens))
                                .frame(width: 96, alignment: .trailing)
                        }
                        .font(.system(size: 12.5).monospacedDigit())

                        GeometryReader { geo in
                            Capsule()
                                .fill(UsageTheme.providerColor(row.provider).opacity(0.75))
                                .frame(width: max(4, geo.size.width * min(1.0, row.sharePercent / 100.0)), height: 3)
                        }
                        .frame(height: 3)
                        .padding(.leading, 28)
                    }
                    .padding(.vertical, 9)
                    Divider().overlay(UsageTheme.separator.opacity(0.6))
                }
            }
        }
    }

    private func dayBreakdownTable(rows: [DayBreakdownRow]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Date").frame(maxWidth: .infinity, alignment: .leading)
                Text("Sessions").frame(width: 80, alignment: .trailing)
                Text("Cost").frame(width: 96, alignment: .trailing)
                Text("Saved").frame(width: 96, alignment: .trailing)
                Text("Tokens").frame(width: 96, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(UsageTheme.inkMuted)
            .padding(.bottom, 10)

            Divider().overlay(UsageTheme.separator)

            if rows.isEmpty {
                Text("No daily usage recorded for this range.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(UsageTheme.inkMuted)
                    .padding(.vertical, 20)
            } else {
                ForEach(rows.prefix(30)) { row in
                    HStack {
                        Text(row.dayKey)
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(row.sessions)")
                            .frame(width: 80, alignment: .trailing)
                        Text(QuotaFormatter.formatUSD(row.costUSD))
                            .fontWeight(.semibold)
                            .frame(width: 96, alignment: .trailing)
                        Text(QuotaFormatter.formatUSD(row.cacheSavingsUSD))
                            .foregroundStyle(UsageTheme.green)
                            .frame(width: 96, alignment: .trailing)
                        Text(QuotaFormatter.formatTokens(row.tokens))
                            .frame(width: 96, alignment: .trailing)
                    }
                    .font(.system(size: 12.5).monospacedDigit())
                    .padding(.vertical, 9)
                    Divider().overlay(UsageTheme.separator.opacity(0.6))
                }
            }
        }
    }

    // MARK: - Full Limits Grid Tab

    private var limitsGridView: some View {
        let visible = coordinator.visibleConnectedSnapshots()
        let surfacePalette: [Color] = [UsageTheme.blue, UsageTheme.cyan, UsageTheme.orange, UsageTheme.green]

        return VStack(alignment: .leading, spacing: UsageTheme.Spacing.dashboardGap) {
            HStack {
                Text("Connected Plan Limits")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                PlanPillBadge(text: "\(visible.count) Active", tint: UsageTheme.green)
            }

            if visible.isEmpty {
                SurfaceCard(padding: UsageTheme.Spacing.dashboardCardPadding) {
                    Text("No live or cached provider limits found yet.")
                        .foregroundStyle(UsageTheme.inkMuted)
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                    ForEach(visible) { snap in
                        SurfaceCard(padding: UsageTheme.Spacing.dashboardCardPadding) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(spacing: 10) {
                                    ActivityRingsView(
                                        metrics: ActivityRingMetrics.from(snapshot: snap),
                                        settings: coordinator.settings,
                                        size: 28
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(snap.displayName).font(.system(size: 15, weight: .bold))
                                        Text("\(snap.source.badgeLabel) · Updated \(QuotaFormatter.formatRelativeAge(snap.fetchedAt))")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(UsageTheme.inkMuted)
                                    }
                                    Spacer()
                                    if let badge = snap.planBadge {
                                        PlanPillBadge(text: badge, tint: UsageTheme.blue)
                                    }
                                }

                                if !snap.windowGroups.isEmpty {
                                    ForEach(Array(snap.windowGroups.enumerated()), id: \.element.id) { gIdx, group in
                                        if gIdx > 0 {
                                            Divider().overlay(UsageTheme.separator)
                                        }
                                        VStack(alignment: .leading, spacing: 10) {
                                            HStack(spacing: 6) {
                                                Circle()
                                                    .fill(group.id.contains("claude") ? UsageTheme.orange : UsageTheme.indigo)
                                                    .frame(width: 7, height: 7)
                                                Text(group.title)
                                                    .font(.system(size: 13, weight: .bold))
                                                    .foregroundStyle(UsageTheme.ink)
                                            }
                                            ForEach(group.windows) { w in
                                                dashboardLimitBar(
                                                    label: w.label,
                                                    usedPercent: w.usedPercent,
                                                    subtitle: dashboardWindowSubtitle(w, providerID: snap.id)
                                                )
                                            }
                                        }
                                    }
                                } else {
                                    let fiveHourWindows = snap.windows.filter { $0.kind == .fiveHour }
                                    let otherWindows = snap.windows.filter { $0.kind != .fiveHour }

                                    ForEach(fiveHourWindows) { w in
                                        dashboardLimitBar(
                                            label: w.label,
                                            usedPercent: w.usedPercent,
                                            subtitle: dashboardWindowSubtitle(w, providerID: snap.id)
                                        )
                                    }

                                    ForEach(snap.scopedLimits) { sc in
                                        dashboardLimitBar(
                                            label: "\(sc.scopeLabel) Weekly",
                                            usedPercent: sc.usedPercent,
                                            subtitle: sc.resetDescription ?? sc.resetsAt.map { QuotaFormatter.formatResetPhrase($0) }
                                        )
                                    }

                                    ForEach(otherWindows) { w in
                                        dashboardLimitBar(
                                            label: w.label,
                                            usedPercent: w.usedPercent,
                                            subtitle: dashboardWindowSubtitle(w, providerID: snap.id)
                                        )
                                    }
                                }

                                if !snap.surfaceBreakdown.isEmpty {
                                    Divider().overlay(UsageTheme.separator)
                                    let segs = Array(snap.surfaceBreakdown.enumerated()).map { idx, s in
                                        ProportionalSegmentsBar.Segment(id: s.id, value: s.sharePercent, color: surfacePalette[idx % surfacePalette.count])
                                    }
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("7-Day Usage by Surface")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(UsageTheme.inkMuted)
                                        ProportionalSegmentsBar(segments: segs, height: 6, spacing: 3)
                                        HStack(spacing: 10) {
                                            ForEach(Array(snap.surfaceBreakdown.prefix(4).enumerated()), id: \.element.id) { idx, item in
                                                HStack(spacing: 4) {
                                                    Circle().fill(surfacePalette[idx % surfacePalette.count]).frame(width: 6, height: 6)
                                                    Text("\(item.displayName) \(Int(item.sharePercent.rounded()))%")
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(UsageTheme.inkMuted)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                }
            }
        }
    }

    private func dashboardWindowSubtitle(_ w: QuotaWindow, providerID: ProviderID) -> String? {
        if w.kind == .fiveHour, w.usedPercent == 0, (w.resetsAt == nil || providerID == .antigravity) {
            return "Ready · 5h timer starts on next prompt"
        }
        if let r = w.resetsAt, w.kind == .fiveHour || w.kind == .custom {
            return QuotaFormatter.formatResetPhrase(r)
        }
        return w.resetDescription ?? w.detailText
    }

    private func dashboardLimitBar(label: String, usedPercent: Double, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(coordinator.settings.percentDisplayMode.formatWithSuffix(used: usedPercent))
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
            }
            UsageProgressBar(
                percent: coordinator.settings.percentDisplayMode.displayValue(forUsed: usedPercent),
                color: UsageTheme.barColor(for: usedPercent, settings: coordinator.settings),
                height: 7
            )
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(UsageTheme.inkMuted)
            }
        }
    }

    // MARK: - Helpers

    private func isSameBucket(_ a: Date, _ b: Date, range: AnalyticsTimeRange) -> Bool {
        if range == .past24h {
            return Int(a.timeIntervalSince1970 / 3600) == Int(b.timeIntervalSince1970 / 3600)
        }
        return Calendar.current.isDate(a, inSameDayAs: b)
    }

    private func pointsMatching(date: Date, in series: [AnalyticsSeriesPoint], range: AnalyticsTimeRange) -> [AnalyticsSeriesPoint] {
        series.filter { isSameBucket($0.date, date, range: range) }
    }

    private func axisDateLabel(_ date: Date, range: AnalyticsTimeRange) -> String {
        let f = DateFormatter()
        f.dateFormat = range == .past24h ? "ha" : "MMM d"
        return f.string(from: date)
    }
}
