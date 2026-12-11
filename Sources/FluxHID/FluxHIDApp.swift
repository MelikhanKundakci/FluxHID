import AppKit
import FluxHIDCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// STRONG on purpose (bugfix 4c-2 #3): previously `weak`, so if the
    /// dashboard window was never opened the delegate's reference was nil
    /// and `shutdownCleanly()` (debounced save + hardware restore) silently
    /// never ran. The `@StateObject` in `FluxHIDApp` owns it for the app
    /// lifetime anyway; the delegate just needs a reliable handle.
    var viewModel: AppViewModel?

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.shutdownCleanly()
    }
}

@main
struct FluxHIDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow

    init() {
        let store = AppViewModel()
        _viewModel = StateObject(wrappedValue: store)
        // Wire the strong delegate reference at startup (not on window
        // appearance) so termination cleanup always runs.
        appDelegate.viewModel = store
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(viewModel: viewModel) {
                openDashboard()
            }
        } label: {
            HStack(spacing: 4) {
                if let logo = viewModel.menuBarIcon {
                    Image(nsImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                        .accessibilityLabel("FluxHID")
                } else {
                    Image(systemName: viewModel.menuBarSymbol)
                }
                if let badge = viewModel.menuBarTextBadge {
                    Text(badge)
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("FluxHID", id: "dashboard") {
            MainWindowView(viewModel: viewModel)
                .frame(minWidth: 920, minHeight: 640)
        }
        .defaultSize(width: 980, height: 680)
    }

    private func openDashboard() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "dashboard")
    }
}
