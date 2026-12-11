import AppKit
import FluxHIDCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: AppViewModel?

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.shutdownCleanly()
    }
}

@main
struct FluxHIDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(viewModel: viewModel) {
                openDashboard()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewModel.menuBarSymbol)
                if let badge = viewModel.menuBarTextBadge {
                    Text(badge)
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("FluxHID", id: "dashboard") {
            MainWindowView(viewModel: viewModel)
                .frame(minWidth: 920, minHeight: 640)
                .onAppear {
                    appDelegate.viewModel = viewModel
                }
        }
        .defaultSize(width: 980, height: 680)
    }

    private func openDashboard() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "dashboard")
    }
}
