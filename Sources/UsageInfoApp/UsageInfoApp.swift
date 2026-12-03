import AppKit
import SwiftUI
import Combine
import UsageInfoCore

@main
enum UsageInfoAppMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let coordinator = UsageCoordinator()
    private var statusController: StatusItemController?
    private let menuPanel = GlassMenuPanelController()
    private var floatingWidgetController: FloatingWidgetController?
    private var onboardingController: OnboardingWindowController?
    private var analyticsController: AnalyticsWindowController?
    private var webAuthWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        self.floatingWidgetController = FloatingWidgetController(coordinator: coordinator)
        self.onboardingController = OnboardingWindowController(coordinator: coordinator)
        self.analyticsController = AnalyticsWindowController(
            coordinator: coordinator,
            onRunOnboarding: { [weak self] in
                self?.openOnboardingWindow()
            }
        )

        let statusCtrl = StatusItemController(
            onActivate: { [weak self] button, provider in
                self?.toggleMenuPanel(relativeTo: button, provider: provider)
            },
            onBuildContextMenu: { [weak self] in
                self?.buildQuickContextMenu() ?? NSMenu()
            }
        )
        self.statusController = statusCtrl

        coordinator.$snapshots
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.statusController?.update(coordinator: self.coordinator)
            }
            .store(in: &cancellables)

        coordinator.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] settings in
                guard let self else { return }
                self.statusController?.update(coordinator: self.coordinator)
                self.floatingWidgetController?.sync(with: settings)
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.coordinator.setSystemAsleep(true) }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.coordinator.setSystemAsleep(false) }
        }

        statusCtrl.update(coordinator: coordinator)
        floatingWidgetController?.sync(with: coordinator.settings)
        coordinator.start()

        if !coordinator.settings.hasCompletedOnboarding {
            onboardingController?.show()
        }
    }

    private func toggleMenuPanel(relativeTo button: NSStatusBarButton, provider: ProviderID?) {
        if !menuPanel.isShown {
            // Opening from the status bar shows everything ("All") unless a specific multi-icon pill was clicked.
            coordinator.selectProvider(provider)
        }
        let height = menuPanel.resolvedPanelHeight(for: button)
        let view = UsagePopoverView(
            coordinator: coordinator,
            panelHeight: height,
            onOpenDashboard: { [weak self] mode in self?.openDashboardWindow(mode: mode) },
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onOpenOnboarding: { [weak self] in self?.openOnboardingWindow() },
            onToggleDesktopWidget: { [weak self] in
                self?.coordinator.updateSettings { $0.floatingWidgetEnabled.toggle() }
            },
            onConnectClaudeLive: { [weak self] in
                self?.openClaudeWebAuthWindow()
            },
            onQuit: { NSApplication.shared.terminate(nil) }
        )
        menuPanel.toggle(relativeTo: button, height: height, content: view)
        if menuPanel.isShown {
            Task {
                let isStale = coordinator.orderedSnapshots().contains {
                    Date().timeIntervalSince($0.fetchedAt) > 25
                }
                await coordinator.refreshAll(force: isStale)
                await coordinator.refreshAnalytics(syncDisk: true)
            }
        }
    }

    private func buildQuickContextMenu() -> NSMenu {
        let menu = NSMenu()

        let dashItem = NSMenuItem(title: "Open Usage & Limits Dashboard", action: #selector(handleMenuOpenDashboard), keyEquivalent: "u")
        dashItem.target = self
        menu.addItem(dashItem)

        let limitsItem = NSMenuItem(title: "Open Limits Overview", action: #selector(handleMenuOpenLimits), keyEquivalent: "")
        limitsItem.target = self
        menu.addItem(limitsItem)

        // Quick Status Bar Source switcher right from the menu bar
        let statusSourceMenu = NSMenu()
        for src in StatusBarSource.availableSources(for: coordinator.settings.enabledProviders) {
            let item = NSMenuItem(title: src.displayTitle, action: #selector(handleSelectStatusBarSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = src.rawValue
            item.state = (coordinator.settings.statusBarSource == src) ? .on : .off
            statusSourceMenu.addItem(item)
        }
        let statusSourceItem = NSMenuItem(title: "Shown in Status Bar", action: nil, keyEquivalent: "")
        statusSourceItem.submenu = statusSourceMenu
        menu.addItem(statusSourceItem)

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(handleMenuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let widgetTitle = coordinator.settings.floatingWidgetEnabled ? "Hide Desktop Widget" : "Show Desktop Widget"
        let widgetItem = NSMenuItem(title: widgetTitle, action: #selector(handleMenuToggleWidget), keyEquivalent: "")
        widgetItem.target = self
        menu.addItem(widgetItem)

        menu.addItem(.separator())

        let setupItem = NSMenuItem(title: "Setup Wizard…", action: #selector(handleMenuOpenOnboarding), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleMenuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit UsageInfo", action: #selector(handleMenuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        let dashItem = NSMenuItem(title: "Open Usage & Limits Dashboard", action: #selector(handleMenuOpenDashboard), keyEquivalent: "u")
        dashItem.target = self
        appMenu.addItem(dashItem)

        let refreshItem = NSMenuItem(title: "Refresh All", action: #selector(handleMenuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        appMenu.addItem(refreshItem)

        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleMenuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        let setupItem = NSMenuItem(title: "Setup Wizard…", action: #selector(handleMenuOpenOnboarding), keyEquivalent: "")
        setupItem.target = self
        appMenu.addItem(setupItem)

        appMenu.addItem(.separator())

        appMenu.addItem(withTitle: "Quit UsageInfo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "Window")
        fileMenuItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        NSApp.mainMenu = mainMenu
    }

    @objc private func handleMenuOpenDashboard() {
        openDashboardWindow(mode: .cost)
    }

    @objc private func handleMenuOpenLimits() {
        openDashboardWindow(mode: .limits)
    }

    @objc private func handleSelectStatusBarSource(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let source = StatusBarSource(rawValue: raw) else { return }
        coordinator.updateSettings {
            $0.statusBarSource = source
            $0.statusBarIconMode = .singleIcon
            if let pid = source.providerID {
                $0.primaryProvider = pid
            }
        }
    }

    @objc private func handleMenuRefresh() {
        Task {
            await coordinator.refreshAll(force: true)
            await coordinator.refreshAnalytics(syncDisk: true)
        }
    }

    @objc private func handleMenuToggleWidget() {
        coordinator.updateSettings { $0.floatingWidgetEnabled.toggle() }
    }

    @objc private func handleMenuOpenOnboarding() {
        openOnboardingWindow()
    }

    @objc private func handleMenuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func handleMenuQuit() {
        NSApplication.shared.terminate(nil)
    }

    private func openDashboardWindow(mode: AnalyticsMetricMode? = nil) {
        menuPanel.close()
        analyticsController?.show(initialMode: mode)
    }

    private func openOnboardingWindow() {
        menuPanel.close()
        onboardingController?.show()
    }

    private func openSettingsWindow() {
        openDashboardWindow(mode: .settings)
    }

    private func openClaudeWebAuthWindow() {
        menuPanel.close()
        if let existing = webAuthWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Connect Claude Live Session"
        win.isReleasedWhenClosed = false
        win.center()
        let sheet = WebAuthSheet(
            kind: .claude,
            coordinator: coordinator,
            onSuccess: { [weak self] in
                self?.webAuthWindow?.close()
                self?.webAuthWindow = nil
            },
            onCancel: { [weak self] in
                self?.webAuthWindow?.close()
                self?.webAuthWindow = nil
            }
        )
        win.contentView = NSHostingView(rootView: sheet)
        self.webAuthWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}
