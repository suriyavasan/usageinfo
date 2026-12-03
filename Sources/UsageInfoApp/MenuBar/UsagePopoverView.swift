import SwiftUI
import Charts
import UsageInfoCore

struct UsagePopoverView: View {
    @ObservedObject var coordinator: UsageCoordinator
    let panelHeight: CGFloat
    let onOpenDashboard: (AnalyticsMetricMode?) -> Void
    let onOpenSettings: () -> Void
    let onOpenOnboarding: () -> Void
    let onToggleDesktopWidget: () -> Void
    var onConnectClaudeLive: (() -> Void)? = nil
    let onQuit: () -> Void

    @State private var showHistorySparkline = false
    @State private var compactMetric: AnalyticsMetricMode = .cost

    var body: some View {
        let visible = coordinator.visibleConnectedSnapshots()

        VStack(alignment: .leading, spacing: 0) {
            // 1. Pinned Top Navigation Bar
            VStack(alignment: .leading, spacing: 10) {
                topNavigationRow
                if coordinator.popoverMode == .limits && !visible.isEmpty {
                    providerSwitcherRow(visible: visible)
                }
            }
            .padding(.horizontal, UsageTheme.Spacing.popoverPaddingH)
            .padding(.top, UsageTheme.Spacing.popoverPaddingV)
            .padding(.bottom, 12)

            Divider()
                .overlay(UsageTheme.separator)

            // 2. Smooth Scrollable Content Area (fills exact middle height, zero window jumping)
            ScrollView(.vertical, showsIndicators: false) {
                popoverBodyContent(visible: visible)
                    .padding(.horizontal, UsageTheme.Spacing.popoverPaddingH)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .overlay(UsageTheme.separator)

            // 3. Pinned Bottom Action Bar
            footerBar
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(width: GlassMenuPanelController.panelWidth, height: panelHeight)
        .foregroundStyle(UsageTheme.ink)
    }

    // MARK: - Top Navigation Header

    private var topNavigationRow: some View {
        HStack(spacing: 8) {
            GlassSegmentedControl(
                items: PopoverMode.allCases.map { GlassSegmentedItem($0, $0.label) },
                selection: coordinator.popoverMode,
                accentFill: true,
                fontSize: 12.5,
                horizontalPadding: 14,
                verticalPadding: 5
            ) { mode in
                coordinator.popoverMode = mode
                if mode == .usage {
                    Task { await coordinator.refreshAnalytics(syncDisk: true) }
                }
            }

            Spacer()

            Button {
                onOpenDashboard(coordinator.popoverMode == .limits ? .limits : compactMetric)
            } label: {
                HStack(spacing: 5) {
                    Text("Dashboard")
                        .font(.system(size: 12, weight: .semibold))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .foregroundStyle(UsageTheme.blue)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                        .fill(UsageTheme.blue.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                        .strokeBorder(UsageTheme.blue.opacity(0.25), lineWidth: 0.8)
                )
                .contentShape(RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Open Full Usage & Limits Dashboard (⌘U)")
        }
    }

    private func providerSwitcherRow(visible: [QuotaSnapshot]) -> some View {
        let items: [GlassSegmentedItem<ProviderID?>] =
            [GlassSegmentedItem<ProviderID?>(nil, "All", badge: "\(visible.count)")] +
            visible.map { snap in
                GlassSegmentedItem<ProviderID?>(snap.id, snap.id.shortName)
            }

        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassSegmentedControl(
                    items: items,
                    selection: coordinator.selectedProvider,
                    accentFill: false,
                    fontSize: 11.5,
                    horizontalPadding: 10,
                    verticalPadding: 4.5
                ) { selected in
                    coordinator.selectProvider(selected)
                }
            }

            if !coordinator.unconnectedInstalledProviders().isEmpty {
                GhostActionButton(
                    title: nil,
                    systemImage: "plus",
                    helpText: "Connect another installed AI provider",
                    action: onOpenOnboarding
                )
            }
        }
    }

    // MARK: - Body Router

    @ViewBuilder
    private func popoverBodyContent(visible: [QuotaSnapshot]) -> some View {
        if coordinator.popoverMode == .limits {
            if visible.isEmpty {
                emptyConnectedView
            } else if let selected = coordinator.selectedProvider,
                      let snap = visible.first(where: { $0.id == selected }) {
                singleProviderDetailView(snap)
            } else if coordinator.selectedProvider != nil, let first = visible.first {
                singleProviderDetailView(first)
            } else {
                allProvidersOverview(visible: visible)
            }
        } else {
            compactUsageTabView
        }
    }

    // MARK: - Limits Mode: Empty State

    private var emptyConnectedView: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ActivityRingsView(
                        metrics: ActivityRingMetrics(outerPercent: 0, middlePercent: 0, innerPercent: 0),
                        settings: coordinator.settings,
                        size: 28
                    )
                    Text("No Live Limits Found Yet")
                        .font(.system(size: 15, weight: .bold))
                }
                Text("UsageInfo reads Claude Code, Antigravity, and Codex automatically when local state is available, or you can connect Cursor & optional accounts in Setup.")
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .foregroundStyle(UsageTheme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Open Setup Wizard", action: onOpenOnboarding)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .padding(.top, 2)
            }
        }
    }

    // MARK: - Limits Mode: All Providers Overview

    private func allProvidersOverview(visible: [QuotaSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: UsageTheme.Spacing.cardGap) {
            HStack {
                Text("Connected Plans")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(UsageTheme.inkMuted)
                Spacer()
                PlanPillBadge(text: "\(visible.count) Active", tint: UsageTheme.green)
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)

            ForEach(visible) { snap in
                allOverviewCard(snapshot: snap)
            }
        }
    }

    private func allOverviewCard(snapshot: QuotaSnapshot) -> some View {
        let cardSource: StatusBarSource = {
            if snapshot.id == .antigravity && coordinator.settings.isShownInStatusBar(.antigravityClaude) && !coordinator.settings.isShownInStatusBar(.antigravityGemini) {
                return .antigravityClaude
            }
            return StatusBarSource.defaultSource(for: snapshot.id)
        }()
        let isPinned = coordinator.settings.isShownInStatusBar(cardSource)
        let isMulti = coordinator.settings.statusBarIconMode == .multipleIcons

        return SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 9) {
                    Button {
                        coordinator.selectProvider(snapshot.id)
                    } label: {
                        HStack(spacing: 9) {
                            ActivityRingsView(
                                metrics: ActivityRingMetrics.from(snapshot: snapshot),
                                settings: coordinator.settings,
                                size: 22
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    ProviderLogoView(source: cardSource, size: 13, tint: UsageTheme.inkMuted)
                                    Text(snapshot.displayName)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .lineLimit(1)
                                }
                                HStack(spacing: 5) {
                                    Text("\(snapshot.source.badgeLabel) · \(QuotaFormatter.formatRelativeAge(snapshot.fetchedAt))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(UsageTheme.inkMuted)
                                    if snapshot.id == .claude,
                                       Date().timeIntervalSince(snapshot.fetchedAt) > 900,
                                       let onConnectClaudeLive {
                                        Button(action: onConnectClaudeLive) {
                                            Text("Live Sync ↗")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(UsageTheme.blue)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(Capsule().fill(UsageTheme.blue.opacity(0.14)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    StatusBarPinButton(isActive: isPinned, isMultiMode: isMulti) {
                        coordinator.updateSettings {
                            $0.toggleOrSelectInStatusBar(cardSource)
                        }
                    }

                    if let badge = snapshot.planBadge {
                        PlanPillBadge(text: badge)
                    }
                }

                Button {
                    coordinator.selectProvider(snapshot.id)
                } label: {
                    HStack(spacing: 12) {
                        if snapshot.windowGroups.count >= 2 {
                            ForEach(snapshot.windowGroups.prefix(2)) { group in
                                if let five = group.windows.first(where: { $0.kind == .fiveHour }) ?? group.windows.first {
                                    let shortTitle = group.id.contains("claude") ? "Claude (5h)" : "Gemini (5h)"
                                    miniBarColumn(label: shortTitle, percent: five.usedPercent)
                                }
                            }
                        } else {
                            if let primary = snapshot.primaryWindow {
                                miniBarColumn(label: shortWindowLabel(primary), percent: primary.usedPercent)
                            }
                            if let secondary = snapshot.secondaryWindow {
                                miniBarColumn(label: shortWindowLabel(secondary), percent: secondary.usedPercent)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func miniBarColumn(label: String, percent: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(UsageTheme.inkMuted)
                Spacer()
                Text(coordinator.settings.percentDisplayMode.formatWithSuffix(used: percent))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
            }
            UsageProgressBar(
                percent: coordinator.settings.percentDisplayMode.displayValue(forUsed: percent),
                color: UsageTheme.barColor(for: percent, settings: coordinator.settings),
                height: 6
            )
        }
    }

    // MARK: - Limits Mode: Single Provider Grouped Cards

    private func singleProviderDetailView(_ snap: QuotaSnapshot) -> some View {
        let isMulti = coordinator.settings.statusBarIconMode == .multipleIcons
        let singleSource = StatusBarSource.defaultSource(for: snap.id)

        return VStack(alignment: .leading, spacing: UsageTheme.Spacing.cardGap) {
            // Card 1: Provider Identity Header
            SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                HStack(spacing: 11) {
                    ActivityRingsView(
                        metrics: ActivityRingMetrics.from(snapshot: snap),
                        settings: coordinator.settings,
                        size: 28
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            ProviderLogoView(source: singleSource, size: 14, tint: UsageTheme.inkMuted)
                            Text(snap.displayName)
                                .font(.system(size: 15, weight: .bold))
                                .lineLimit(1)
                        }
                        HStack(spacing: 5) {
                            Text("\(snap.source.badgeLabel) · Updated \(QuotaFormatter.formatRelativeAge(snap.fetchedAt))")
                            if snap.health == .stale {
                                Text("· Cached")
                                    .foregroundStyle(UsageTheme.orange)
                            }
                            if snap.id == .claude,
                               Date().timeIntervalSince(snap.fetchedAt) > 900,
                               let onConnectClaudeLive {
                                Button(action: onConnectClaudeLive) {
                                    Text("Live Sync ↗")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(UsageTheme.blue)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(UsageTheme.blue.opacity(0.14)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(UsageTheme.inkMuted)
                        .lineLimit(1)
                    }
                    Spacer()

                    if snap.windowGroups.isEmpty {
                        StatusBarPinButton(
                            isActive: coordinator.settings.isShownInStatusBar(singleSource),
                            isMultiMode: isMulti
                        ) {
                            coordinator.updateSettings {
                                $0.toggleOrSelectInStatusBar(singleSource)
                            }
                        }
                    }

                    if let badge = snap.planBadge {
                        PlanPillBadge(text: badge, tint: UsageTheme.blue)
                    }
                }
            }

            // Multi-group providers (e.g. Antigravity): render separate containers per model family (Gemini Models, Claude Models).
            if !snap.windowGroups.isEmpty {
                ForEach(snap.windowGroups) { group in
                    let groupSource: StatusBarSource = group.id.contains("claude") ? .antigravityClaude : .antigravityGemini
                    SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                        VStack(alignment: .leading, spacing: UsageTheme.Spacing.sectionGap) {
                            HStack(spacing: 7) {
                                ProviderLogoView(
                                    source: groupSource,
                                    size: 14,
                                    tint: group.id.contains("claude") ? UsageTheme.orange : UsageTheme.indigo
                                )
                                Text(group.title)
                                    .font(.system(size: 13.5, weight: .bold))
                                Spacer()
                                StatusBarPinButton(
                                    isActive: coordinator.settings.isShownInStatusBar(groupSource),
                                    isMultiMode: isMulti
                                ) {
                                    coordinator.updateSettings {
                                        $0.toggleOrSelectInStatusBar(groupSource)
                                    }
                                }
                            }

                            ForEach(Array(group.windows.enumerated()), id: \.element.id) { idx, win in
                                if idx > 0 {
                                    Divider().overlay(UsageTheme.separator.opacity(0.65))
                                }
                                windowSection(win, providerID: snap.id)
                            }
                        }
                    }
                }
            } else {
                // Card 2 (Primary): Hard limits only — 5-hour window(s), model-scoped limits (e.g. Fable), weekly.
                let limitRows = primaryLimitRows(for: snap)
                if !limitRows.isEmpty {
                    SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                        VStack(alignment: .leading, spacing: UsageTheme.Spacing.sectionGap) {
                            ForEach(Array(limitRows.enumerated()), id: \.element.id) { idx, row in
                                if idx > 0 {
                                    Divider().overlay(UsageTheme.separator.opacity(0.65))
                                }
                                switch row {
                                case .window(let win):
                                    windowSection(win, providerID: snap.id)
                                case .scoped(let scoped):
                                    scopedLimitSection(scoped)
                                }
                            }
                        }
                    }
                }
            }

            // Card 3 (Secondary): Where usage went (Claude Code / Cowork / Chats), burn-rate & activity.
            let showActivity = !coordinator.settings.compactMode && snap.todayStats != nil
            if !snap.surfaceBreakdown.isEmpty || snap.forecast != nil || showActivity {
                SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                    VStack(alignment: .leading, spacing: UsageTheme.Spacing.sectionGap) {
                        if !snap.surfaceBreakdown.isEmpty {
                            surfaceBreakdownSection(snap.surfaceBreakdown)
                        }

                        if let forecast = snap.forecast {
                            if !snap.surfaceBreakdown.isEmpty {
                                Divider().overlay(UsageTheme.separator.opacity(0.65))
                            }
                            forecastRow(forecast)
                        }

                        if showActivity, let today = snap.todayStats {
                            if !snap.surfaceBreakdown.isEmpty || snap.forecast != nil {
                                Divider().overlay(UsageTheme.separator.opacity(0.65))
                            }
                            todaySection(today, providerID: snap.id)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Primary Limit Rows

    private enum LimitRow: Identifiable {
        case window(QuotaWindow)
        case scoped(ScopedQuotaWindow)

        var id: String {
            switch self {
            case .window(let w): return "w-\(w.id)"
            case .scoped(let s): return "s-\(s.id)"
            }
        }
    }

    /// Orders hard limits as: 5-hour window(s) → model-scoped weekly limits (Fable…) → weekly / other pools.
    private func primaryLimitRows(for snap: QuotaSnapshot) -> [LimitRow] {
        let fiveHour = snap.windows.filter { $0.kind == .fiveHour }
        let others = snap.windows.filter { $0.kind != .fiveHour }
        return fiveHour.map(LimitRow.window)
            + snap.scopedLimits.map(LimitRow.scoped)
            + others.map(LimitRow.window)
    }

    private func windowSection(_ window: QuotaWindow, providerID: ProviderID) -> some View {
        let subtitle: String = {
            // Antigravity always reports a reset time, even for an untouched pool — treat 0% as "ready".
            if window.kind == .fiveHour, window.usedPercent == 0,
               window.resetsAt == nil || providerID == .antigravity {
                return "Ready · 5h timer starts on next prompt"
            }
            if let resetsAt = window.resetsAt, window.kind == .fiveHour || window.kind == .custom {
                return QuotaFormatter.formatResetPhrase(resetsAt)
            }
            if let desc = window.resetDescription ?? window.detailText, !desc.isEmpty {
                return desc
            }
            return "Active window"
        }()

        return limitSection(
            icon: iconName(for: window.kind),
            title: window.label,
            percent: window.usedPercent,
            subtitle: subtitle
        )
    }

    private func scopedLimitSection(_ scoped: ScopedQuotaWindow) -> some View {
        let subtitle = scoped.resetDescription
            ?? scoped.resetsAt.map { QuotaFormatter.formatResetPhrase($0) }
            ?? "Model-scoped weekly limit"
        return limitSection(
            icon: "sparkles",
            title: "\(scoped.scopeLabel) Weekly",
            percent: scoped.usedPercent,
            subtitle: subtitle
        )
    }

    private func limitSection(icon: String, title: String, percent: Double, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(UsageTheme.inkMuted)
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                Spacer()
                Text(coordinator.settings.percentDisplayMode.formatWithSuffix(used: percent))
                    .font(.system(size: 16, weight: .bold).monospacedDigit())
            }

            UsageProgressBar(
                percent: coordinator.settings.percentDisplayMode.displayValue(forUsed: percent),
                color: UsageTheme.barColor(for: percent, settings: coordinator.settings),
                height: 7
            )

            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(UsageTheme.inkMuted)
                .lineLimit(1)
        }
    }

    // MARK: - Secondary Usage Details

    private func surfaceBreakdownSection(_ surfaceShares: [SurfaceShare]) -> some View {
        let palette: [Color] = [UsageTheme.blue, UsageTheme.cyan, UsageTheme.orange, UsageTheme.green]
        let segments = Array(surfaceShares.enumerated()).map { idx, item in
            ProportionalSegmentsBar.Segment(
                id: item.id,
                value: item.sharePercent,
                color: palette[idx % palette.count]
            )
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "chart.pie")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(UsageTheme.inkMuted)
                Text("7-Day Usage by Surface")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(UsageTheme.inkMuted)
            }

            ProportionalSegmentsBar(segments: segments, height: 6, spacing: 3)

            HStack(spacing: 10) {
                ForEach(Array(surfaceShares.prefix(4).enumerated()), id: \.element.id) { idx, item in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(palette[idx % palette.count])
                            .frame(width: 6, height: 6)
                        Text("\(item.displayName) \(Int(item.sharePercent.rounded()))%")
                            .font(.system(size: 11))
                            .foregroundStyle(UsageTheme.inkMuted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func forecastRow(_ forecast: BurnRateForecast) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "gauge.with.needle")
                .font(.system(size: 12))
                .foregroundStyle(UsageTheme.blue)
            Text(forecast.summary)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(UsageTheme.inkMuted)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func todaySection(_ today: DailyActivity, providerID: ProviderID) -> some View {
        let trends = coordinator.trendBuckets(for: providerID, days: 14)
        let title = "Activity · \(coordinator.settings.activityWindowMode.label)"

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(UsageTheme.inkMuted)
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                }
                Spacer()
                if !trends.isEmpty {
                    Button {
                        showHistorySparkline.toggle()
                    } label: {
                        Text(showHistorySparkline ? "Hide Trend" : "14d Trend")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(UsageTheme.blue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: UsageTheme.Radius.badge, style: .continuous)
                                    .fill(UsageTheme.blue.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                compactStatTile(label: "Messages", value: "\(today.messageCount)")
                if today.totalTokens > 0 {
                    compactStatTile(label: "Tokens", value: QuotaFormatter.formatTokens(today.totalTokens))
                }
            }

            if showHistorySparkline && !trends.isEmpty {
                HStack {
                    Text("14-day peak %")
                        .font(.system(size: 11))
                        .foregroundStyle(UsageTheme.inkMuted)
                    Spacer()
                    SparklineView(buckets: trends, barColor: UsageTheme.green)
                }
                .padding(.top, 2)
            }
        }
    }

    private func compactStatTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(UsageTheme.inkMuted)
            Text(value)
                .font(.system(size: 14, weight: .bold).monospacedDigit())
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                .fill(UsageTheme.cardElevatedFill)
        )
    }

    // MARK: - Compact Usage Tab (24h | 7d | 30d | 90d)

    private var compactUsageTabView: some View {
        let report = coordinator.compactUsageReport

        return VStack(alignment: .leading, spacing: UsageTheme.Spacing.cardGap) {
            // Range & Metric Controls
            HStack(spacing: 8) {
                GlassSegmentedControl(
                    items: AnalyticsTimeRange.allCases.map { GlassSegmentedItem($0, $0.compactLabel) },
                    selection: coordinator.compactAnalyticsRange,
                    accentFill: false,
                    fontSize: 11.5,
                    horizontalPadding: 9,
                    verticalPadding: 4.5
                ) { range in
                    coordinator.setCompactRange(range)
                }

                Spacer()

                GlassSegmentedControl(
                    items: [
                        GlassSegmentedItem(AnalyticsMetricMode.cost, "Cost"),
                        GlassSegmentedItem(AnalyticsMetricMode.tokens, "Tokens")
                    ],
                    selection: compactMetric,
                    accentFill: false,
                    fontSize: 11.5,
                    horizontalPadding: 9,
                    verticalPadding: 4.5
                ) { m in
                    compactMetric = m
                }
            }

            // Hero Summary + Mini Chart Card
            SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(compactMetric == .cost
                                 ? QuotaFormatter.formatUSD(report.totals.totalCostUSD)
                                 : "\(QuotaFormatter.formatTokens(report.totals.processedTokens)) tokens")
                                .font(.system(size: 24, weight: .bold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)

                            HStack(spacing: 5) {
                                Text("\(report.totals.sessionCount) sessions · API estimate")
                                if coordinator.isIndexingAnalytics {
                                    ProgressView().controlSize(.mini)
                                }
                            }
                            .font(.system(size: 11.5))
                            .foregroundStyle(UsageTheme.inkMuted)
                        }
                        Spacer()
                        PlanPillBadge(
                            text: "Saved \(QuotaFormatter.formatUSD(report.totals.cacheSavingsUSD))",
                            tint: UsageTheme.green
                        )
                    }

                    if !report.series.isEmpty {
                        Chart(report.series) { point in
                            let yVal = compactMetric == .cost ? point.costUSD : Double(point.tokens)
                            AreaMark(
                                x: .value("Time", point.date),
                                y: .value(compactMetric == .cost ? "Cost" : "Tokens", yVal)
                            )
                            .foregroundStyle(by: .value("Provider", point.provider.defaultTitle))
                            .opacity(0.22)
                            .interpolationMethod(.monotone)

                            LineMark(
                                x: .value("Time", point.date),
                                y: .value(compactMetric == .cost ? "Cost" : "Tokens", yVal)
                            )
                            .foregroundStyle(by: .value("Provider", point.provider.defaultTitle))
                            .lineStyle(StrokeStyle(lineWidth: 1.8))
                            .interpolationMethod(.monotone)
                        }
                        .chartForegroundStyleScale([
                            ProviderID.claude.defaultTitle: UsageTheme.providerColor(.claude),
                            ProviderID.antigravity.defaultTitle: UsageTheme.providerColor(.antigravity),
                            ProviderID.openai.defaultTitle: UsageTheme.providerColor(.openai),
                            ProviderID.cursor.defaultTitle: UsageTheme.providerColor(.cursor)
                        ])
                        .chartLegend(.hidden)
                        .chartXAxis(.hidden)
                        .chartYAxis(.hidden)
                        .frame(height: 82)
                        .padding(.top, 4)
                    }
                }
            }

            // Top Models Card
            if !report.modelBreakdown.isEmpty {
                SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top Models")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(UsageTheme.inkMuted)

                        ForEach(Array(report.modelBreakdown.prefix(4).enumerated()), id: \.element.id) { idx, row in
                            if idx > 0 {
                                Divider().overlay(UsageTheme.separator.opacity(0.5))
                            }
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(UsageTheme.providerColor(row.provider))
                                    .frame(width: 7, height: 7)
                                Text(row.model)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: "%.0f%%", row.sharePercent))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(UsageTheme.inkMuted)
                                Text(compactMetric == .cost
                                     ? QuotaFormatter.formatUSD(row.costUSD)
                                     : QuotaFormatter.formatTokens(row.tokens))
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .frame(minWidth: 56, alignment: .trailing)
                            }
                        }
                    }
                }
            }

            // Expand CTA
            Button {
                onOpenDashboard(compactMetric)
            } label: {
                HStack {
                    Label("Open Full Analytics Dashboard", systemImage: "chart.xyaxis.line")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .bold))
                }
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: UsageTheme.Radius.card, style: .continuous)
                        .fill(UsageTheme.blue.opacity(0.13))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: UsageTheme.Radius.card, style: .continuous)
                        .strokeBorder(UsageTheme.blue.opacity(0.25), lineWidth: 0.8)
                )
                .foregroundStyle(UsageTheme.blue)
                .contentShape(RoundedRectangle(cornerRadius: UsageTheme.Radius.card, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Balanced Bottom Action Bar

    private var footerBar: some View {
        HStack(spacing: 4) {
            GhostActionButton(
                title: "Settings",
                systemImage: "gearshape",
                helpText: "Open UsageInfo Settings (⌘,)",
                action: onOpenSettings
            )

            GhostActionButton(
                title: coordinator.settings.floatingWidgetEnabled ? "Widget On" : "Widget",
                systemImage: "macwindow.on.rectangle",
                isActive: coordinator.settings.floatingWidgetEnabled,
                helpText: "Toggle Liquid Glass Desktop Widget",
                action: onToggleDesktopWidget
            )

            Spacer()

            GhostActionButton(
                title: "Refresh",
                systemImage: coordinator.isRefreshing ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise",
                helpText: "Refresh limits & local analytics (⌘R)"
            ) {
                Task {
                    await coordinator.refreshAll(force: true)
                    await coordinator.refreshAnalytics(syncDisk: true)
                }
            }

            GhostActionButton(
                title: "Quit",
                systemImage: "power",
                helpText: "Quit UsageInfo (⌘Q)",
                action: onQuit
            )
        }
    }

    private func iconName(for kind: WindowKind) -> String {
        switch kind {
        case .fiveHour: return "clock"
        case .weekly: return "calendar"
        case .monthlyPool, .credits: return "creditcard"
        case .daily: return "sun.max"
        case .custom: return "sparkles"
        }
    }

    private func shortWindowLabel(_ win: QuotaWindow) -> String {
        switch win.kind {
        case .fiveHour:
            // "5-Hour · Gemini Models" -> "5h · Gemini"
            if let scope = win.label.split(separator: "·").dropFirst().first {
                let name = scope.replacingOccurrences(of: "Models", with: "").trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? "5-Hour" : "5h · \(name)"
            }
            return "5-Hour"
        case .weekly: return "Weekly"
        case .monthlyPool:
            if win.label.localizedCaseInsensitiveContains("included") { return "Included" }
            if win.label.localizedCaseInsensitiveContains("frontier") { return "Frontier" }
            return "Cycle"
        case .daily: return "Daily"
        case .credits: return "Credits"
        case .custom: return "Pool"
        }
    }
}
