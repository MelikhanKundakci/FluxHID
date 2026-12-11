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
        guard let viewModel, let button = statusItem?.button, let buttonWindow = button.window else { return }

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
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.contentView = hosting
            panel.hidesOnDeactivate = true
            self.panel = panel
        }
        guard let panel else { return }

        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let origin = NSPoint(
            x: buttonRect.midX - panel.frame.width / 2,
            y: buttonRect.minY - panel.frame.height
        )
        panel.setFrameOrigin(origin)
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
struct FluxHIDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel: AppViewModel

    init() {
        let store = AppViewModel()
        _viewModel = StateObject(wrappedValue: store)
        appDelegate.viewModel = store
    }

    var body: some Scene {
        // Menu bar + dashboard are managed by AppDelegate (custom status
        // item panel without the system MenuBarExtra gap). This Settings
        // scene only satisfies the SwiftUI App requirement.
        Settings {
            EmptyView()
        }
    }
}
