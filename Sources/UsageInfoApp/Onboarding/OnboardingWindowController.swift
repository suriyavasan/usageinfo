import AppKit
import SwiftUI
import ServiceManagement
import UsageInfoCore

@MainActor
final class OnboardingWindowController: NSObject {
    private var window: NSWindow?
    private weak var coordinator: UsageCoordinator?

    init(coordinator: UsageCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    func show() {
        guard let coordinator else { return }
        if window == nil {
            let root = OnboardingWizardView(coordinator: coordinator) { [weak self] in
                self?.close()
            }
            let hosting = NSHostingController(rootView: root)
            let win = NSWindow(contentViewController: hosting)
            win.title = "Welcome to UsageInfo"
            win.styleMask = [.titled, .closable, .miniaturizable]
            win.setContentSize(NSSize(width: 640, height: 560))
            win.center()
            win.isReleasedWhenClosed = false
            self.window = win
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func close() {
        window?.orderOut(nil)
    }
}

/// Zero-friction 3-step setup built on the unified UsageTheme design system.
struct OnboardingWizardView: View {
    @ObservedObject var coordinator: UsageCoordinator
    let onFinish: () -> Void

    @State private var step: Int = 1
    @State private var selectedProviders: Set<ProviderID> = []
    @State private var activeWebAuth: WebAuthProviderKind?
    @State private var busyProvider: ProviderID?
    @State private var statusFeedback: [ProviderID: String] = [:]
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepHeader
                .padding(.horizontal, 24)
                .padding(.vertical, 18)

            Divider().overlay(UsageTheme.separator)

            ScrollView {
                Group {
                    switch step {
                    case 1: step1AutoReadyView
                    case 2: step2PrimaryAndRingsView
                    default: step3SummaryView
                    }
                }
                .padding(24)
            }

            Divider().overlay(UsageTheme.separator)

            footerNavigation
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 640, height: 560)
        .onAppear {
            coordinator.rescanInstalledProviders()
            let installedIDs = Set(coordinator.detectedProviders.filter(\.isInstalled).map(\.id))
            selectedProviders = installedIDs.intersection(coordinator.settings.enabledProviders)
            if selectedProviders.isEmpty {
                selectedProviders = installedIDs.isEmpty ? [.claude, .antigravity, .openai, .cursor] : installedIDs
            }
            Task { await coordinator.refreshAll(force: true) }
        }
        .sheet(item: $activeWebAuth) { kind in
            WebAuthSheet(
                kind: kind,
                coordinator: coordinator,
                onSuccess: {
                    activeWebAuth = nil
                    let id: ProviderID = kind == .claude ? .claude : .openai
                    statusFeedback[id] = "Connected live!"
                },
                onCancel: {
                    activeWebAuth = nil
                }
            )
        }
    }

    private var stepHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(1...3, id: \.self) { idx in
                    Capsule()
                        .fill(idx <= step ? UsageTheme.blue : UsageTheme.track)
                        .frame(height: 5)
                }
            }
            HStack {
                Text("Step \(step) of 3 · \(stepTitle(step))")
                    .font(.system(size: 16.5, weight: .bold))
                Spacer()
                PlanPillBadge(text: "Zero Sign-In Default", tint: UsageTheme.green)
            }
        }
    }

    private func stepTitle(_ n: Int) -> String {
        switch n {
        case 1: return "Auto-Detected Plans & Optional Connects"
        case 2: return "Choose Status Bar Display"
        default: return "Live Limits & Analytics Ready"
        }
    }

    // MARK: - Step 1: Zero-Sign-In Auto-Ready + Optional Connects
    private var step1AutoReadyView: some View {
        let installed = coordinator.detectedProviders.filter(\.isInstalled)
        return VStack(alignment: .leading, spacing: 12) {
            Text("UsageInfo reads local Claude Code, Antigravity, and Codex limits & 90-day logs automatically with zero login. Connect optional accounts like Cursor in 1 click.")
                .font(.system(size: 13))
                .lineSpacing(2)
                .foregroundStyle(UsageTheme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)

            ForEach(installed) { det in
                let snap = coordinator.snapshots[det.id]
                let hasLimits = snap != nil && !(snap?.windows.isEmpty ?? true)
                SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                    HStack(spacing: 12) {
                        Toggle("", isOn: Binding(
                            get: { selectedProviders.contains(det.id) },
                            set: { isOn in
                                if isOn { selectedProviders.insert(det.id) } else { selectedProviders.remove(det.id) }
                            }
                        ))
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(det.id.defaultTitle)
                                    .font(.system(size: 13.5, weight: .semibold))
                                if hasLimits, let pct = snap?.primaryWindow?.usedPercent {
                                    PlanPillBadge(text: "Live · \(coordinator.settings.percentDisplayMode.formatWithSuffix(used: pct))", tint: UsageTheme.green)
                                } else {
                                    PlanPillBadge(text: "Installed", tint: UsageTheme.inkMuted)
                                }
                            }
                            Text(statusFeedback[det.id] ?? (hasLimits ? "Auto-detected via \(snap?.source.badgeLabel ?? "local cache")" : det.evidence.joined(separator: " · ")))
                                .font(.system(size: 11.5))
                                .foregroundStyle(UsageTheme.inkMuted)
                                .lineLimit(2)
                        }

                        Spacer()

                        if busyProvider == det.id {
                            ProgressView().controlSize(.small)
                        } else {
                            optionalActionButtons(for: det.id, hasLimits: hasLimits)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func optionalActionButtons(for id: ProviderID, hasLimits: Bool) -> some View {
        switch id {
        case .claude:
            if !hasLimits {
                Button("Sign in claude.ai") { activeWebAuth = .claude }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        case .openai:
            if !hasLimits {
                Button("Sign in ChatGPT") { activeWebAuth = .openai }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        case .antigravity:
            Button(hasLimits ? "Add Cloud Sync" : "Google Cloud") {
                Task {
                    busyProvider = .antigravity
                    do {
                        let token = try await GoogleAntigravityOAuthHelper.startSignIn()
                        try? coordinator.secrets.saveSecret(token, for: "antigravity_google_refresh_token")
                        _ = await coordinator.testAndConnect(provider: .antigravity)
                        statusFeedback[.antigravity] = "Connected 24/7 via Google Cloud!"
                    } catch {
                        statusFeedback[.antigravity] = error.localizedDescription
                    }
                    busyProvider = nil
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
        case .cursor:
            Button(hasLimits ? "Connected" : "1-Click Connect") {
                Task {
                    busyProvider = .cursor
                    coordinator.updateSettings {
                        $0.enabledProviders.insert(.cursor)
                        $0.optedInSessionProviders.insert(.cursor)
                    }
                    let snap = await coordinator.testAndConnect(provider: .cursor)
                    busyProvider = nil
                    statusFeedback[.cursor] = snap.windows.isEmpty ? (snap.statusMessage ?? "Sign into Cursor.app first.") : "Cycle pools connected!"
                }
            }
            .buttonStyle(.borderedProminent).controlSize(.small)
        default:
            EmptyView()
        }
    }

    // MARK: - Step 2: Status Bar Display & Preferences
    private var step2PrimaryAndRingsView: some View {
        let effectiveEnabled = selectedProviders.isEmpty ? Set([ProviderID.claude, .antigravity, .openai, .cursor]) : selectedProviders
        let candidateSources = StatusBarSource.availableSources(for: effectiveEnabled)
        let resolved = UsageCoordinator.resolveStatusBarDisplay(
            source: coordinator.settings.statusBarSource,
            snapshots: coordinator.snapshots,
            visibleSnapshots: coordinator.visibleConnectedSnapshots()
        )
        let pctStr = coordinator.settings.showMenuBarPercent
            ? resolved.usedPercent.map { coordinator.settings.percentDisplayMode.format(used: $0) }
            : nil
        let previewText = [
            coordinator.settings.showStatusBarProviderName ? resolved.shortLabel : nil,
            pctStr
        ].compactMap { $0 }.joined(separator: " ")

        return VStack(alignment: .leading, spacing: 14) {
            Text("Choose which usage pool appears in your top macOS Status Bar. Clicking the status bar icon will always open all of your connected providers together.")
                .font(.system(size: 13))
                .lineSpacing(2)
                .foregroundStyle(UsageTheme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)

            SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                HStack(spacing: 14) {
                    HStack(spacing: 6) {
                        ActivityRingsView(metrics: resolved.metrics, settings: coordinator.settings, size: 22)
                        if !previewText.isEmpty {
                            Text(previewText)
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: UsageTheme.Radius.control, style: .continuous)
                            .fill(UsageTheme.cardElevatedFill)
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Status Bar Preview · \(resolved.title)")
                            .font(.system(size: 14, weight: .semibold))
                        Text("You can change this anytime in Settings → General")
                            .font(.system(size: 12))
                            .foregroundStyle(UsageTheme.inkMuted)
                    }
                    Spacer()
                }
            }

            SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Shown in Status Bar", selection: Binding(
                        get: { coordinator.settings.statusBarSource },
                        set: { next in
                            coordinator.updateSettings {
                                $0.statusBarSource = next
                                $0.statusBarIconMode = .singleIcon
                                if let pid = next.providerID {
                                    $0.primaryProvider = pid
                                }
                            }
                        }
                    )) {
                        ForEach(candidateSources) { src in
                            Text(src.displayTitle).tag(src)
                        }
                    }
                    .pickerStyle(.radioGroup)

                    Divider().overlay(UsageTheme.separator)

                    Toggle("Show % beside the 3-ring status bar icon", isOn: Binding(
                        get: { coordinator.settings.showMenuBarPercent },
                        set: { val in coordinator.updateSettings { $0.showMenuBarPercent = val } }
                    ))

                    Toggle("Show short name in status bar (e.g. Claude, AGY·G)", isOn: Binding(
                        get: { coordinator.settings.showStatusBarProviderName },
                        set: { val in coordinator.updateSettings { $0.showStatusBarProviderName = val } }
                    ))

                    Toggle("Enable Liquid Glass Desktop Widget", isOn: Binding(
                        get: { coordinator.settings.floatingWidgetEnabled },
                        set: { val in coordinator.updateSettings { $0.floatingWidgetEnabled = val } }
                    ))

                    Toggle("Launch UsageInfo at macOS login", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { _, enabled in
                            if enabled {
                                try? SMAppService.mainApp.register()
                            } else {
                                try? SMAppService.mainApp.unregister()
                            }
                        }
                }
            }
        }
    }

    // MARK: - Step 3: Ready Summary
    private var step3SummaryView: some View {
        let visible = coordinator.visibleConnectedSnapshots()
        let activeSource = coordinator.settings.statusBarSource
        return VStack(alignment: .leading, spacing: 12) {
            Text("All connected limits and local 24h / 7d / 30d / 90d analytics are ready. Open the menu bar anytime to view all connected plans, compact Usage, or the Full Dashboard (⌘U).")
                .font(.system(size: 13))
                .lineSpacing(2)
                .foregroundStyle(UsageTheme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)

            ForEach(visible) { snap in
                SurfaceCard(padding: UsageTheme.Spacing.cardPadding) {
                    HStack(spacing: 12) {
                        ActivityRingsView(metrics: ActivityRingMetrics.from(snapshot: snap), settings: coordinator.settings, size: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(snap.displayName).font(.system(size: 13.5, weight: .semibold))
                                if activeSource.providerID == snap.id {
                                    PlanPillBadge(text: "In Status Bar", tint: UsageTheme.blue)
                                }
                            }
                            Text(snap.windows.prefix(2).map { "\($0.label): \(coordinator.settings.percentDisplayMode.formatWithSuffix(used: $0.usedPercent))" }.joined(separator: " · "))
                                .font(.system(size: 11.5))
                                .foregroundStyle(UsageTheme.inkMuted)
                        }
                        Spacer()
                        PlanPillBadge(text: "Updated \(QuotaFormatter.formatRelativeAge(snap.fetchedAt))", tint: UsageTheme.green)
                    }
                }
            }
        }
    }

    private var footerNavigation: some View {
        HStack {
            if step > 1 {
                Button("Back") { step -= 1 }
                    .buttonStyle(.bordered)
            } else {
                Button("Finish Immediately") {
                    completeOnboarding()
                }
                .buttonStyle(.plain)
                .foregroundStyle(UsageTheme.inkMuted)
            }

            Spacer()

            if step < 3 {
                Button("Continue") {
                    if step == 1 {
                        coordinator.updateSettings {
                            if !selectedProviders.isEmpty {
                                $0.enabledProviders = selectedProviders
                            }
                            if let pid = $0.statusBarSource.providerID, !selectedProviders.contains(pid),
                               let first = selectedProviders.first {
                                $0.statusBarSource = StatusBarSource.defaultSource(for: first)
                            }
                        }
                    }
                    step += 1
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Start Using UsageInfo") {
                    completeOnboarding()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func completeOnboarding() {
        coordinator.updateSettings {
            $0.hasCompletedOnboarding = true
            $0.enabledProviders = selectedProviders.isEmpty ? $0.enabledProviders : selectedProviders
        }
        // Always open the popover showing all connected providers together.
        coordinator.selectProvider(nil)
        onFinish()
    }
}
