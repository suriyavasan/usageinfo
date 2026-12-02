import AppKit
import SwiftUI
import UsageInfoCore

@MainActor
final class AnalyticsWindowController: NSObject {
    private var window: NSWindow?
    private weak var coordinator: UsageCoordinator?
    private let onRunOnboarding: () -> Void

    init(coordinator: UsageCoordinator, onRunOnboarding: @escaping () -> Void = {}) {
        self.coordinator = coordinator
        self.onRunOnboarding = onRunOnboarding
        super.init()
    }

    func show(initialMode: AnalyticsMetricMode? = nil) {
        guard let coordinator else { return }
        if let initialMode {
            coordinator.dashboardMetricMode = initialMode
        }

        if window == nil {
            let hosting = NSHostingController(
                rootView: AnalyticsDashboardView(
                    coordinator: coordinator,
                    onRunOnboarding: onRunOnboarding
                )
            )
            let win = NSWindow(contentViewController: hosting)
            win.title = "UsageInfo"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.setContentSize(NSSize(width: 980, height: 690))
            win.minSize = NSSize(width: 820, height: 560)
            win.setFrameAutosaveName("UsageInfoAnalyticsDashboardV3")
            win.center()
            win.isReleasedWhenClosed = false
            self.window = win
        }

        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}
