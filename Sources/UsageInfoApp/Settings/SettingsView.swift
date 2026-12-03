import SwiftUI
import ServiceManagement
import UsageInfoCore

enum SettingsSection: String, CaseIterable, Hashable, Identifiable {
    case general
    case providers
    case alerts
    case widget

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return "General"
        case .providers: return "Providers"
        case .alerts: return "Alerts"
        case .widget: return "Widget"
        }
    }
}

/// Inline Settings view rendered directly inside the unified UsageInfo window using UsageTheme cards.
struct SettingsView: View {
    @ObservedObject var coordinator: UsageCoordinator
    @Binding var selectedSection: SettingsSection
    let onRunOnboarding: () -> Void

    @State private var bridgeInstalled = ClaudeStatusBridgeInstaller.isInstalled()
    @State private var bridgeStatusMessage: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var openRouterKeyInput = ""
    @State private var cursorTeamKeyInput = ""
    @State private var customScriptInput = ""
    @State private var showClaudeWebAuth = false
    @State private var hasClaudeWebSession = false

    var body: some View {
        VStack(alignment: .leading, spacing: UsageTheme.Spacing.dashboardGap) {
            switch selectedSection {
            case .general:
                generalSection
            case .providers:
                providersSection
            case .alerts:
                alertsSection
            case .widget:
                widgetSection
            }
        }
        .frame(maxWidth: 820, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
        .onAppear {
            customScriptInput = coordinator.settings.customScriptPath ?? ""
            bridgeInstalled = ClaudeStatusBridgeInstaller.isInstalled()
            launchAtLogin = SMAppService.mainApp.status == .enabled
            hasClaudeWebSession = (coordinator.secrets.loadSecret(for: "claude_session_cookie")?.isEmpty == false)
        }
        .sheet(isPresented: $showClaudeWebAuth) {
            WebAuthSheet(
                kind: .claude,
                coordinator: coordinator,
                onSuccess: {
                    hasClaudeWebSession = true
                    showClaudeWebAuth = false
                },
                onCancel: {
                    showClaudeWebAuth = false
                }
            )
        }
    }

    // MARK: - General Section

    private var generalSection: some View {
        let isMulti = coordinator.settings.statusBarIconMode == .multipleIcons
        let resolvedStatus = coordinator.resolvedStatusBarDisplay()
        let multiItems = coordinator.resolvedMultiStatusBarDisplays()
        let availableSources = StatusBarSource.availableSources(for: coordinator.settings.enabledProviders)
        let concreteSources = StatusBarSource.availableConcreteSources(for: coordinator.settings.enabledProviders)
        let previewPctText = coordinator.settings.showMenuBarPercent
            ? resolvedStatus.usedPercent.map { coordinator.settings.percentDisplayMode.format(used: $0) }
            : nil
        let previewLabel = [
            coordinator.settings.showStatusBarProviderName ? resolvedStatus.shortLabel : nil,
            previewPctText
        ].compactMap { $0 }.joined(separator: " ")

        return VStack(alignment: .leading, spacing: UsageTheme.Spacing.dashboardGap) {
            settingsCard(title: "Status Bar Display") {
                // Live Status Bar Preview (renders Single or Multi-Logo strip exactly as shown in macOS menu bar)
                HStack(spacing: 12) {
                    if isMulti {
                        HStack(spacing: 10) {
                            ForEach(Array(multiItems.enumerated()), id: \.element.source.id) { idx, item in
                                if idx > 0 {
                                    Rectangle()
                                        .fill(UsageTheme.separator)
                                        .frame(width: 1, height: 12)
                                }
                                HStack(spacing: 4) {
                                    ProviderLogoView(source: item.source, size: 14)
                                    Text(item.usedPercent.map { coordinator.settings.percentDisplayMode.format(used: $0) } ?? "—")
                                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                                .fill(UsageTheme.cardElevatedFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                                .strokeBorder(UsageTheme.cardStroke, lineWidth: 0.8)
                        )
                    } else {
                        HStack(spacing: 5) {
                            ActivityRingsView(
                                metrics: resolvedStatus.metrics,
                                settings: coordinator.settings,
                                size: 19
                            )
                            if coordinator.settings.showStatusBarLogo {
                                ProviderLogoView(source: resolvedStatus.source, size: 13.5)
                            }
                            if !previewLabel.isEmpty {
                                Text(previewLabel)
                                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                                .fill(UsageTheme.cardElevatedFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                                .strokeBorder(UsageTheme.cardStroke, lineWidth: 0.8)
                        )
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(isMulti ? "Live Preview · \(multiItems.count) Limits in Status Bar" : "Live Preview · \(resolvedStatus.title)")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("You can also switch quickly using 'Show in Bar' on any card in the popover.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(UsageTheme.inkMuted)
                    }
                    Spacer()
                }

                cardDivider

                settingsRow(
                    title: "Status bar mode",
                    subtitle: "Show one selected limit or multiple model limits side by side with their logos"
                ) {
                    GlassSegmentedControl(
                        items: [
                            GlassSegmentedItem(StatusBarIconMode.singleIcon, "Single Limit"),
                            GlassSegmentedItem(StatusBarIconMode.multipleIcons, "Multiple Limits")
                        ],
                        selection: coordinator.settings.statusBarIconMode,
                        accentFill: true,
                        fontSize: 12,
                        horizontalPadding: 12,
                        verticalPadding: 5
                    ) { iconMode in
                        coordinator.updateSettings { $0.statusBarIconMode = iconMode }
                    }
                }

                cardDivider

                if isMulti {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Models shown in top status bar (each displays its logo + limit)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(UsageTheme.inkMuted)

                        ForEach(concreteSources) { src in
                            let resolved = UsageCoordinator.resolveStatusBarDisplay(
                                source: src,
                                snapshots: coordinator.snapshots,
                                visibleSnapshots: coordinator.visibleConnectedSnapshots()
                            )
                            let checked = coordinator.settings.statusBarMultiSources.contains(src)

                            HStack(spacing: 10) {
                                ProviderLogoView(source: src, size: 15)
                                Text(src.displayTitle)
                                    .font(.system(size: 13, weight: .medium))
                                if let pct = resolved.usedPercent, resolved.snapshot?.id == src.providerID {
                                    PlanPillBadge(
                                        text: coordinator.settings.percentDisplayMode.formatWithSuffix(used: pct),
                                        tint: UsageTheme.barColor(for: pct, settings: coordinator.settings)
                                    )
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { checked },
                                    set: { _ in
                                        coordinator.updateSettings {
                                            $0.toggleOrSelectInStatusBar(src)
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                } else {
                    settingsRow(
                        title: "Model shown in status bar",
                        subtitle: "Choose which usage pool drives the top macOS status bar"
                    ) {
                        Picker("", selection: Binding(
                            get: { coordinator.settings.statusBarSource },
                            set: { next in
                                coordinator.updateSettings {
                                    $0.statusBarSource = next
                                    if let pid = next.providerID {
                                        $0.primaryProvider = pid
                                    }
                                }
                            }
                        )) {
                            ForEach(availableSources) { src in
                                Text(src.displayTitle).tag(src)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 245)
                    }

                    cardDivider

                    settingsRow(
                        title: "Show provider logo in status bar",
                        subtitle: "Display the Claude, Antigravity, Cursor, or OpenAI mark beside the percentage"
                    ) {
                        Toggle("", isOn: binding(\.showStatusBarLogo))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    cardDivider

                    settingsRow(title: "Show % number beside icon") {
                        Toggle("", isOn: binding(\.showMenuBarPercent))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    cardDivider

                    settingsRow(
                        title: "Show short text name",
                        subtitle: "Optional text prefix (e.g. Claude, AGY·G, Cursor)"
                    ) {
                        Toggle("", isOn: binding(\.showStatusBarProviderName))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }

                cardDivider

                settingsRow(
                    title: "Show usage as",
                    subtitle: coordinator.settings.percentDisplayMode == .used
                        ? "Percentages count up as you consume quota (e.g. 20% used)."
                        : "Percentages count down like a battery (e.g. 80% left)."
                ) {
                    GlassSegmentedControl(
                        items: [
                            GlassSegmentedItem(PercentDisplayMode.used, "% Used"),
                            GlassSegmentedItem(PercentDisplayMode.remaining, "% Remaining")
                        ],
                        selection: coordinator.settings.percentDisplayMode,
                        accentFill: false,
                        fontSize: 12,
                        horizontalPadding: 11,
                        verticalPadding: 5
                    ) { mode in
                        coordinator.updateSettings { $0.percentDisplayMode = mode }
                    }
                }
            }

            settingsCard(title: "Analytics & Popover") {
                settingsRow(title: "Default dashboard range") {
                    Picker("", selection: binding(\.defaultDashboardRange)) {
                        ForEach(AnalyticsTimeRange.allCases) { r in
                            Text(r.label).tag(r)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                cardDivider

                settingsRow(title: "Popover activity window") {
                    Picker("", selection: binding(\.activityWindowMode)) {
                        Text("Rolling Last 24 Hours").tag(ActivityWindowMode.rolling24h)
                        Text("Calendar Today (Midnight Reset)").tag(ActivityWindowMode.calendarToday)
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }

                cardDivider

                settingsRow(title: "Include T3 Code Antigravity transcripts in analytics") {
                    Toggle("", isOn: binding(\.includeT3AntigravityLogs))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                cardDivider

                settingsRow(title: "Compact popover", subtitle: "Hide secondary Activity card in the menu bar popover") {
                    Toggle("", isOn: binding(\.compactMode))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                cardDivider

                settingsRow(title: "Refresh cadence") {
                    Picker("", selection: binding(\.refreshIntervalSeconds)) {
                        Text("Every 1 minute").tag(TimeInterval(60))
                        Text("Every 2 minutes (Recommended)").tag(TimeInterval(120))
                        Text("Every 5 minutes").tag(TimeInterval(300))
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }
            }

            settingsCard(title: "Setup & Startup") {
                settingsRow(title: "Onboarding", subtitle: "Re-run provider discovery and connection setup") {
                    Button("Open Setup Wizard…", action: onRunOnboarding)
                        .controlSize(.regular)
                }

                cardDivider

                settingsRow(title: "Launch UsageInfo at macOS login") {
                    Toggle("", isOn: $launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .onChange(of: launchAtLogin) { _, enabled in
                            do {
                                if enabled {
                                    try SMAppService.mainApp.register()
                                } else {
                                    try SMAppService.mainApp.unregister()
                                }
                            } catch {
                                launchAtLogin = SMAppService.mainApp.status == .enabled
                            }
                        }
                }
            }
        }
    }

    // MARK: - Providers Section

    private var providersSection: some View {
        VStack(alignment: .leading, spacing: UsageTheme.Spacing.dashboardGap) {
            settingsCard(title: "Discovery & Setup") {
                settingsRow(title: "Local Detection", subtitle: "Scan for installed AI CLIs, editors, and local caches") {
                    HStack(spacing: 8) {
                        Button("Rescan Mac") {
                            coordinator.rescanInstalledProviders()
                        }
                        Button("Setup Wizard…", action: onRunOnboarding)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }

            settingsCard(
                title: "Claude Code Real-Time Sync",
                footer: "Combines FSEvents file watching, async Claude Desktop/IDE Stop hooks, Keychain OAuth refresh, and optional claude.ai WebKit background sync."
            ) {
                settingsRow(
                    title: "Automatic Keychain OAuth refresh",
                    subtitle: "Queries /api/oauth/usage using Apple's security CLI with zero Keychain popups"
                ) {
                    Toggle("", isOn: binding(\.allowOptionalClaudeKeychainRefresh))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                cardDivider

                settingsRow(
                    title: "Real-Time Turn Hook & statusLine Booster",
                    subtitle: bridgeStatusMessage ?? (bridgeInstalled ? "Active for Claude Desktop, VS Code, Cursor & CLI" : "Pushes instant quota updates after every prompt")
                ) {
                    Button(bridgeInstalled ? "Reinstall Booster" : "Install Booster") {
                        do {
                            try ClaudeStatusBridgeInstaller.install()
                            bridgeInstalled = true
                            bridgeStatusMessage = "Active in ~/.claude/settings.json (Stop hook + statusLine)"
                        } catch {
                            bridgeStatusMessage = "Failed: \(error.localizedDescription)"
                        }
                    }
                }

                cardDivider

                settingsRow(
                    title: "claude.ai Live Background Session",
                    subtitle: hasClaudeWebSession ? "Connected — refreshes 24/7 even when Claude Code is closed" : "Optional WebKit sign-in immune to CLI OAuth rate limits"
                ) {
                    HStack(spacing: 8) {
                        if hasClaudeWebSession {
                            Button("Disconnect") {
                                coordinator.secrets.deleteSecret(for: "claude_session_cookie")
                                hasClaudeWebSession = false
                                Task { await coordinator.refreshProvider(.claude, force: true) }
                            }
                        }
                        Button(hasClaudeWebSession ? "Reconnect…" : "Connect claude.ai…") {
                            showClaudeWebAuth = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            settingsCard(title: "Enabled Providers") {
                ForEach(Array(ProviderID.allCases.enumerated()), id: \.element) { idx, id in
                    if idx > 0 {
                        cardDivider
                    }
                    let detected = coordinator.detectedProviders.first(where: { $0.id == id })
                    HStack(alignment: .center, spacing: 12) {
                        Toggle("", isOn: providerEnabledBinding(id))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(id.defaultTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                if detected?.isInstalled == true {
                                    PlanPillBadge(text: "Installed", tint: UsageTheme.green)
                                }
                            }
                            if let ev = detected?.evidence, !ev.isEmpty {
                                Text(ev.joined(separator: " · "))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(UsageTheme.inkMuted)
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        if id == .cursor || id == .copilot {
                            HStack(spacing: 6) {
                                Text("Session Access")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(UsageTheme.inkMuted)
                                Toggle("", isOn: optInBinding(id))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .help("Allow reading local session token for \(id.shortName)")
                            }
                        }
                    }
                }
            }

            settingsCard(title: "API Keys & Custom Script (Keychain)") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("OpenRouter API Key")
                            .font(.system(size: 12.5, weight: .medium))
                        if coordinator.settings.openRouterAPIKeyConfigured {
                            PlanPillBadge(text: "Saved", tint: UsageTheme.green)
                        }
                    }
                    HStack(spacing: 8) {
                        SecureField("sk-or-…", text: $openRouterKeyInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            guard !openRouterKeyInput.isEmpty else { return }
                            try? coordinator.secrets.saveSecret(openRouterKeyInput, for: "openrouter_api_key")
                            openRouterKeyInput = ""
                            coordinator.updateSettings {
                                $0.openRouterAPIKeyConfigured = true
                                $0.enabledProviders.insert(.openrouter)
                            }
                        }
                    }
                }

                cardDivider

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Cursor Team Admin API Key")
                            .font(.system(size: 12.5, weight: .medium))
                        if coordinator.settings.cursorTeamAdminKeyConfigured {
                            PlanPillBadge(text: "Saved", tint: UsageTheme.green)
                        }
                    }
                    HStack(spacing: 8) {
                        SecureField("Team Admin API Key", text: $cursorTeamKeyInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            guard !cursorTeamKeyInput.isEmpty else { return }
                            try? coordinator.secrets.saveSecret(cursorTeamKeyInput, for: "cursor_team_api_key")
                            cursorTeamKeyInput = ""
                            coordinator.updateSettings {
                                $0.cursorTeamAdminKeyConfigured = true
                                $0.enabledProviders.insert(.cursor)
                            }
                        }
                    }
                }

                cardDivider

                VStack(alignment: .leading, spacing: 6) {
                    Text("Custom Script Path")
                        .font(.system(size: 12.5, weight: .medium))
                    HStack(spacing: 8) {
                        TextField("Executable path outputting JSON", text: $customScriptInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Apply") {
                            coordinator.updateSettings {
                                $0.customScriptPath = customScriptInput.isEmpty ? nil : customScriptInput
                                if !customScriptInput.isEmpty { $0.enabledProviders.insert(.custom) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Alerts Section

    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: UsageTheme.Spacing.dashboardGap) {
            settingsCard(title: "Threshold Warnings") {
                settingsRow(title: "Enable macOS notifications") {
                    Toggle("", isOn: binding(\.notificationsEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                cardDivider

                settingsRow(title: "Notify when 5-hour or weekly window resets") {
                    Toggle("", isOn: binding(\.notifyOnReset))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                cardDivider

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Warning threshold (Orange)")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(thresholdLabel(coordinator.settings.warningThresholdPercent))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(UsageTheme.orange)
                    }
                    Slider(value: binding(\.warningThresholdPercent), in: 50...90, step: 5)
                }

                cardDivider

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Critical threshold (Red)")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(thresholdLabel(coordinator.settings.criticalThresholdPercent))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(UsageTheme.red)
                    }
                    Slider(value: binding(\.criticalThresholdPercent), in: 70...98, step: 2)
                }
            }
        }
    }

    // MARK: - Widget Section

    private var widgetSection: some View {
        VStack(alignment: .leading, spacing: UsageTheme.Spacing.dashboardGap) {
            settingsCard(title: "Liquid Glass Floating Desktop Widget") {
                settingsRow(title: "Show Floating Desktop Widget") {
                    Toggle("", isOn: binding(\.floatingWidgetEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                cardDivider

                settingsRow(title: "Lock position & click-through") {
                    Toggle("", isOn: binding(\.floatingWidgetLocked))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                cardDivider

                settingsRow(title: "Widget size") {
                    Picker("", selection: binding(\.floatingWidgetSize)) {
                        Text("Small (Primary Rings & %)").tag(DesktopWidgetSize.small)
                        Text("Medium (4-Plan Grid)").tag(DesktopWidgetSize.medium)
                        Text("Large (Detailed List)").tag(DesktopWidgetSize.large)
                    }
                    .labelsHidden()
                    .frame(width: 220)
                }

                cardDivider

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Background Opacity")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text("\(Int(coordinator.settings.floatingWidgetOpacity * 100))%")
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(UsageTheme.inkMuted)
                    }
                    Slider(value: binding(\.floatingWidgetOpacity), in: 0.45...1.0, step: 0.05)
                }
            }

            settingsCard(title: "WidgetKit Extension (Optional Signed Build)") {
                Text("UsageInfo writes atomic WidgetSnapshotStore JSON files for the optional WidgetKit target in project.yml when built with an Apple Developer Team ID.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(UsageTheme.inkMuted)
                    .lineSpacing(2)
            }
        }
    }

    // MARK: - Card & Row Primitives

    private var cardDivider: some View {
        Divider().overlay(UsageTheme.separator.opacity(0.65))
    }

    private func settingsCard<Content: View>(
        title: String,
        footer: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(UsageTheme.inkMuted)
                .padding(.horizontal, 2)

            SurfaceCard(padding: UsageTheme.Spacing.dashboardCardPadding) {
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
            }

            if let footer {
                Text(footer)
                    .font(.system(size: 11.5))
                    .foregroundStyle(UsageTheme.inkMuted)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func settingsRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(UsageTheme.inkMuted)
                }
            }
            Spacer(minLength: 12)
            control()
        }
    }

    // MARK: - Bindings

    /// Thresholds are stored as % used; phrase them in the user's chosen display mode.
    private func thresholdLabel(_ usedPercent: Double) -> String {
        coordinator.settings.percentDisplayMode.formatWithSuffix(used: usedPercent)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<UsageInfoSettings, T>) -> Binding<T> {
        Binding(
            get: { coordinator.settings[keyPath: keyPath] },
            set: { newVal in coordinator.updateSettings { $0[keyPath: keyPath] = newVal } }
        )
    }

    private func providerEnabledBinding(_ id: ProviderID) -> Binding<Bool> {
        Binding(
            get: { coordinator.settings.enabledProviders.contains(id) },
            set: { enabled in
                coordinator.updateSettings {
                    if enabled {
                        $0.enabledProviders.insert(id)
                    } else {
                        $0.enabledProviders.remove(id)
                    }
                }
            }
        )
    }

    private func optInBinding(_ id: ProviderID) -> Binding<Bool> {
        Binding(
            get: { coordinator.settings.optedInSessionProviders.contains(id) },
            set: { optedIn in
                coordinator.updateSettings {
                    if optedIn {
                        $0.optedInSessionProviders.insert(id)
                    } else {
                        $0.optedInSessionProviders.remove(id)
                    }
                }
            }
        )
    }
}
