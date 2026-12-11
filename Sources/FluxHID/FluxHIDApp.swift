import AppKit
import Combine
import FluxHIDCore
import SwiftUI

/// Borderless panel anchored flush below the status item (MenuBarExtra's
/// `.window` style always leaves a system gap; this removes it).
final class MenuBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Without this, AppKit clamps the panel to the screen's visible frame
    /// and the panel slides under the menu bar (looked "cut into" it).
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// STRONG on purpose: shutdown cleanup must run even if the dashboard
    /// was never opened.
    var viewModel: AppViewModel?

    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var dashboardWindow: NSWindow?
    private var outsideClickMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if NavDebugLog.isEnabled {
            NavDebugLog.log("app launched")
        }
        if viewModel == nil {
            viewModel = AppViewModel()
        }
        setupStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.shutdownCleanly()
    }

    // MARK: - Status item

    private func setupStatusItem() {
        guard let viewModel else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = viewModel.menuBarIcon
            button.image?.size = NSSize(width: 18, height: 18)
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePanel)
        }
        statusItem = item

        viewModel.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.refreshStatusItem() }
            }
            .store(in: &cancellables)
        refreshStatusItem()
    }

    private func refreshStatusItem() {
        guard let button = statusItem?.button, let viewModel else { return }
        button.title = viewModel.menuBarTextBadge ?? ""
        button.image = viewModel.menuBarIcon
        button.image?.size = NSSize(width: 18, height: 18)
    }

    // MARK: - Panel

    @objc private func togglePanel() {
        if let panel, panel.isVisible {
            hidePanel()
            return
        }
        showPanel()
    }

    private func showPanel() {
        guard let viewModel, let button = statusItem?.button else {
            return
        }

        if panel == nil {
            let content = MenuBarView(viewModel: viewModel) { [weak self] in
                self?.hidePanel()
                self?.showDashboard()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial)

            let hosting = NSHostingView(rootView: content)
            let size = hosting.fittingSize
            let width = min(max(size.width, 320), 420)
            let height = min(max(size.height, 200), 720)
            let panel = MenuBarPanel(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.contentView = hosting
            panel.hidesOnDeactivate = false
            self.panel = panel
        }
        guard let panel else { return }

        // Content can grow/shrink (backlight keyboard appears, RGB devices
        // disconnect); recompute the fitting size before positioning.
        if let content = panel.contentView {
            let fitted = content.fittingSize
            let width = min(max(fitted.width, 320), 420)
            let height = min(max(fitted.height, 200), 720)
            if abs(panel.frame.width - width) > 0.5 || abs(panel.frame.height - height) > 0.5 {
                panel.setContentSize(NSSize(width: width, height: height))
            }
        }

        let anchor: NSRect
        if let buttonWindow = button.window {
            anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        } else if let screen = NSScreen.main {
            anchor = NSRect(x: screen.frame.midX, y: screen.visibleFrame.maxY, width: 0, height: 0)
        } else {
            return
        }
        let origin = NSPoint(
            x: anchor.midX - panel.frame.width / 2,
            y: anchor.minY - panel.frame.height
        )
        panel.setFrameOrigin(origin)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.hidePanel()
            }
        }
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    // MARK: - Dashboard

    func showDashboard() {
        guard let viewModel else { return }
        if dashboardWindow == nil {
            let hosting = NSHostingView(rootView: MainWindowView(viewModel: viewModel))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "FluxHID"
            window.contentView = hosting
            window.isReleasedWhenClosed = false
            window.center()
            dashboardWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        dashboardWindow?.makeKeyAndOrderFront(nil)
    }
}

@main
@MainActor
enum FluxHIDMain {
    /// Manual NSApplication entry point: a SwiftUI `App` with only a
    /// Settings scene creates an empty default window on launch (the gray
    /// window seen on first start). Menu bar, panel and dashboard are all
    /// managed by `AppDelegate`.
    /// Strong reference: NSApplication.delegate is weak, so a local
    /// delegate could be deallocated after launch — the icon stayed but
    /// clicks had no target anymore.
    private static let delegate = AppDelegate()

    static func main() {
        let application = NSApplication.shared
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
    }
}
