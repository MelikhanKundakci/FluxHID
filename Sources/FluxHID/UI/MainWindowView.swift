// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable {
    case overview
    case mouse
    case keyboard
    case lighting
    case profiles
    case diagnostics
    case about

    var id: String { rawValue }

    func title(in language: AppLanguage) -> String {
        switch self {
        case .overview: return L10n.tr("tab.overview", lang: language)
        case .mouse: return L10n.tr("tab.mouse", lang: language)
        case .keyboard: return L10n.tr("tab.keyboard", lang: language)
        case .lighting: return L10n.tr("tab.lighting", lang: language)
        case .profiles: return L10n.tr("tab.profiles", lang: language)
        case .diagnostics: return L10n.tr("tab.diagnostics", lang: language)
        case .about: return L10n.tr("tab.about", lang: language)
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .mouse: return "computermouse.fill"
        case .keyboard: return "keyboard.fill"
        case .lighting: return "lightbulb.led.fill"
        case .profiles: return "person.crop.rectangle.stack.fill"
        case .diagnostics: return "waveform.path.ecg"
        case .about: return "info.circle.fill"
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var selectedTab: DashboardTab = .overview

    var body: some View {
        NavigationSplitView {
            List(DashboardTab.allCases, selection: $selectedTab) { tab in
                Label(tab.title(in: viewModel.settings.language), systemImage: tab.symbolName)
                    .tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 250)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
#if !APP_STORE
                    if let version = viewModel.availableUpdateVersion {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(viewModel.tr("update.available", version))
                                .font(.caption.weight(.semibold))
                            HStack(spacing: 6) {
                                Button(viewModel.tr("update.install")) {
                                    viewModel.updateService.isShowingUpdateSheet = true
                                }
                                .controlSize(.small)
                                .disabled(viewModel.updateService.isInstalling)
                                Button(viewModel.tr("update.openPage")) {
                                    viewModel.updateService.openReleasePage()
                                }
                                .controlSize(.small)
                            }
                            Button(viewModel.tr("update.dismiss")) {
                                viewModel.updateService.dismiss()
                            }
                            .controlSize(.mini)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }
#endif

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.tr("sidebar.profile"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("", selection: Binding(
                            get: { viewModel.settings.activeProfileID },
                            set: { id in
                                if let found = viewModel.settings.profiles.first(where: { $0.id == id }) {
                                    viewModel.activateProfile(found)
                                }
                            }
                        )) {
                            ForEach(viewModel.settings.profiles) { profile in
                                Text(profile.name).tag(profile.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.tr("sidebar.language"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $viewModel.settings.language) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.displayName(in: viewModel.settings.language)).tag(lang)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(viewModel.icueStatus.hasKillableConflicts ? Color.orange : Color.green)
                                .frame(width: 8, height: 8)
                            Text(viewModel.icueStatus.hasKillableConflicts ? viewModel.tr("sidebar.icueConflict") : viewModel.tr("sidebar.icueClear"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            Circle()
                                .fill(viewModel.isEventTapActive ? Color.green : Color.red)
                                .frame(width: 8, height: 8)
                            Text(viewModel.isEventTapActive ? viewModel.tr("sidebar.filterActive") : viewModel.tr("sidebar.filterLimited"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
            }
        } detail: {
            Group {
                switch selectedTab {
                case .overview:
                    OverviewView(viewModel: viewModel)
                case .mouse:
                    MouseView(viewModel: viewModel)
                case .keyboard:
                    KeyboardView(viewModel: viewModel)
                case .lighting:
                    LightingView(viewModel: viewModel)
                case .profiles:
                    ProfilesView(viewModel: viewModel)
                case .diagnostics:
                    DiagnosticsView(viewModel: viewModel)
                case .about:
                    AboutView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        viewModel.rescanDevices()
                    } label: {
                        Label(viewModel.tr("toolbar.rescan"), systemImage: "arrow.clockwise")
                    }
                }
            }
        }
#if !APP_STORE
        .sheet(isPresented: Binding(
            get: { viewModel.updateService.isShowingUpdateSheet },
            set: { viewModel.updateService.isShowingUpdateSheet = $0 }
        )) {
            UpdateSheetView(viewModel: viewModel)
        }
#endif
    }
}
