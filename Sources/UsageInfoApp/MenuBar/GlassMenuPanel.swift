import AppKit
import SwiftUI
import UsageInfoCore

/// Borderless key-capable NSPanel so buttons, segmented controls, hover, and ScrollViews respond on the very first click.
private final class KeyableGlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Anchored Liquid Glass menu bar panel.
/// Insets `NSGlassEffectView` inside a clear shadow-less `NSPanel` (`hasShadow = false`) so WindowServer never draws
/// a rectangular 1px rim and `NSGlassEffectView`'s own drop shadow fades smoothly without 4-corner clipping.
@MainActor
final class GlassMenuPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 400
    static let defaultPanelHeight: CGFloat = 636
    private static let shadowBleed: CGFloat = 36

    private var panel: KeyableGlassPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var glassCardView: NSView?
    private var localKeyMonitor: Any?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var lastAutoClosedAt: Date = .distantPast

    var isShown: Bool {
        panel?.isVisible == true
    }

    func resolvedPanelHeight(for button: NSStatusBarButton) -> CGFloat {
        let screen = button.window?.screen ?? NSScreen.main
        let visibleHeight = screen?.visibleFrame.height ?? 900
        return min(Self.defaultPanelHeight, max(420, visibleHeight - 36))
    }

    func toggle<Content: View>(relativeTo button: NSStatusBarButton, height: CGFloat, content: Content) {
        if isShown {
            close()
            return
        }
        if Date().timeIntervalSince(lastAutoClosedAt) < 0.20 {
            return
        }
        show(relativeTo: button, height: height, content: content)
    }

    func show<Content: View>(relativeTo button: NSStatusBarButton, height: CGFloat, content: Content) {
        let rootView = AnyView(content)
        let cardSize = NSSize(width: Self.panelWidth, height: height)

        if panel == nil {
            createPanel(rootView: rootView, cardSize: cardSize)
        } else {
            hostingView?.rootView = rootView
            updateCardSizeIfNeeded(cardSize)
        }
        repositionAndShow(relativeTo: button, cardSize: cardSize)
    }

    func close(isAutoDismiss: Bool = false) {
        if isAutoDismiss && isShown {
            lastAutoClosedAt = Date()
        }
        panel?.orderOut(nil)
        removeEventMonitors()
    }

    private func createPanel(rootView: AnyView, cardSize: NSSize) {
        let bleed = Self.shadowBleed
        let windowSize = NSSize(width: cardSize.width + bleed * 2, height: cardSize.height + bleed * 2)
        let windowRect = NSRect(origin: .zero, size: windowSize)
        let cardRect = NSRect(x: bleed, y: bleed, width: cardSize.width, height: cardSize.height)

        let p = KeyableGlassPanel(
            contentRect: windowRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        // Disable WindowServer's rectangular window rim & rectangular shadow box;
        // NSGlassEffectView renders its own continuous rounded shadow inside the clear bleed margin.
        p.hasShadow = false
        p.level = .popUpMenu
        p.becomesKeyOnlyIfNeeded = false
        p.acceptsMouseMovedEvents = true
        p.isMovable = false
        p.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
        p.delegate = self

        let clearRoot = NSView(frame: windowRect)
        clearRoot.autoresizesSubviews = false

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: cardSize)
        hosting.autoresizingMask = [.width, .height]
        self.hostingView = hosting

        var attachedGlass = false
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: cardRect)
            glass.cornerRadius = UsageTheme.Radius.window
            glass.contentView = hosting
            clearRoot.addSubview(glass)
            self.glassCardView = glass
            attachedGlass = true
        }
        #else
        if #available(macOS 26.0, *), let glassType = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = glassType.init(frame: cardRect)
            glass.setValue(UsageTheme.Radius.window, forKey: "cornerRadius")
            glass.setValue(hosting, forKey: "contentView")
            clearRoot.addSubview(glass)
            self.glassCardView = glass
            attachedGlass = true
        }
        #endif

        if !attachedGlass {
            let shadowWrapper = NSView(frame: cardRect)
            shadowWrapper.wantsLayer = true
            shadowWrapper.layer?.shadowColor = NSColor.black.cgColor
            shadowWrapper.layer?.shadowOpacity = 0.32
            shadowWrapper.layer?.shadowRadius = 18
            shadowWrapper.layer?.shadowOffset = CGSize(width: 0, height: -8)

            let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: cardSize))
            fx.material = .popover
            fx.state = .active
            fx.blendingMode = .behindWindow
            fx.wantsLayer = true
            fx.layer?.cornerRadius = UsageTheme.Radius.window
            fx.layer?.cornerCurve = .continuous
            fx.layer?.masksToBounds = true
            fx.autoresizingMask = [.width, .height]
            fx.addSubview(hosting)

            shadowWrapper.addSubview(fx)
            clearRoot.addSubview(shadowWrapper)
            self.glassCardView = shadowWrapper
        }

        p.contentView = clearRoot
        self.panel = p
    }

    private func updateCardSizeIfNeeded(_ cardSize: NSSize) {
        let bleed = Self.shadowBleed
        let cardRect = NSRect(x: bleed, y: bleed, width: cardSize.width, height: cardSize.height)
        if let glassCardView, glassCardView.frame != cardRect {
            glassCardView.frame = cardRect
            panel?.contentView?.frame = NSRect(
                x: 0,
                y: 0,
                width: cardSize.width + bleed * 2,
                height: cardSize.height + bleed * 2
            )
        }
    }

    private func repositionAndShow(relativeTo button: NSStatusBarButton, cardSize: NSSize) {
        guard let panel,
              let buttonWindow = button.window else { return }

        let btnRectInWin = button.convert(button.bounds, to: nil)
        let btnScreenRect = buttonWindow.convertToScreen(btnRectInWin)
        let screen = buttonWindow.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let cardScreenFrame = PanelAnchorGeometry.anchoredFrame(
            buttonScreenFrame: btnScreenRect,
            contentSize: cardSize,
            visibleScreenFrame: visibleFrame,
            gap: 8
        )

        let bleed = Self.shadowBleed
        let windowScreenFrame = NSRect(
            x: cardScreenFrame.minX - bleed,
            y: cardScreenFrame.minY - bleed,
            width: cardScreenFrame.width + bleed * 2,
            height: cardScreenFrame.height + bleed * 2
        )

        panel.setFrame(windowScreenFrame, display: true)

        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        installEventMonitors()
    }

    private func installEventMonitors() {
        removeEventMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.close()
                return nil
            }
            return event
        }
        // Dismiss if clicking inside the transparent shadow bleed margin outside the glass card.
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel, let card = self.glassCardView else {
                return event
            }
            if !card.frame.contains(event.locationInWindow) {
                self.close(isAutoDismiss: true)
                return nil
            }
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.close(isAutoDismiss: true)
        }
    }

    private func removeEventMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        close(isAutoDismiss: true)
    }
}
