// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var viewModel: AppViewModel
    let onOpenDashboard: () -> Void
    @State private var backlightDrafts: [String: Double] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !viewModel.icueStatus.activeHIDConflicts.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(viewModel.tr("menubar.icueActive"))
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button(viewModel.tr("menubar.stopNow")) {
                        viewModel.stopUserICUE()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            // Profile Quick Switcher
            HStack {
                Text(viewModel.tr("sidebar.profile"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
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
                .frame(maxWidth: 160)
            }

            if viewModel.devices.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "cable.connector.slash")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(viewModel.tr("menubar.noDevices"))
                        .font(.subheadline.weight(.medium))
                    Text(viewModel.tr("menubar.noDevicesHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 6) {
                    ForEach(viewModel.devices) { device in
                        deviceRow(device)
                    }
                }
            }

            Divider()

            if let mouse = viewModel.selectedDPIMouse {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(viewModel.tr("menubar.dpiQuick"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let dpi = mouse.dpiX {
                            Text("\(dpi) DPI")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if viewModel.dpiMice.count > 1 {
                        Picker("", selection: Binding(
                            get: { mouse.profileKey },
                            set: { viewModel.selectedDPIMouseID = $0 }
                        )) {
                            ForEach(viewModel.dpiMice) { candidate in
                                Text("\(candidate.name) (\(candidate.pidHex))").tag(candidate.profileKey)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.mini)
                    }

                    HStack(spacing: 5) {
                        ForEach(Array(viewModel.dpiStages(for: mouse).enumerated()), id: \.element.id) { idx, stage in
                            Button("\(stage.dpiX)") {
                                viewModel.selectDPIStage(index: idx, for: mouse)
                            }
                            .buttonStyle(.bordered)
                            .tint(viewModel.currentStageIndex(for: mouse) == idx ? .accentColor : .secondary)
                            .controlSize(.mini)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle(
                        viewModel.tr("menubar.antiChatter", Int(viewModel.activeProfile.debounceThresholdMs)),
                        isOn: Binding(
                            get: { viewModel.activeProfile.antiChatterEnabled },
                            set: { value in viewModel.mutateActiveProfile { $0.antiChatterEnabled = value } }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    Spacer()
                    Text("\(viewModel.blockedChatterCount)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.18), in: Capsule())
                }

                if !viewModel.hasAccessibilityPermission {
                    Button(viewModel.tr("menubar.enableAccessibility")) {
                        viewModel.openAccessibilitySettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if !viewModel.rgbDevices.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(viewModel.tr("menubar.rgbBrightness"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(viewModel.activeProfile.rgb.brightnessPercent)%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(viewModel.activeProfile.rgb.brightnessPercent) },
                            set: { viewModel.setBrightnessAll(Int($0)) }
                        ),
                        in: 0...100,
                        step: 5
                    )
                    .controlSize(.small)
                }
            }

            ForEach(backlightKeyboards) { keyboard in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(viewModel.tr("lighting.whiteBacklight")) · \(keyboard.name)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(backlightDrafts[keyboard.id] ?? Double(keyboard.brightnessPercent ?? 0)))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { backlightDrafts[keyboard.id] ?? Double(keyboard.brightnessPercent ?? 0) },
                            set: { backlightDrafts[keyboard.id] = $0 }
                        ),
                        in: 0...100,
                        step: 5,
                        onEditingChanged: { editing in
                            guard !editing else { return }
                            let value = Int(backlightDrafts[keyboard.id] ?? Double(keyboard.brightnessPercent ?? 0))
                            viewModel.setDeviceBrightness(value, for: keyboard)
                            backlightDrafts[keyboard.id] = nil
                        }
                    )
                    .controlSize(.small)
                }
            }

            HStack {
                Text(viewModel.tr("menubar.bat.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $viewModel.settings.menuBarBatteryDisplay) {
                    ForEach(MenuBarBatteryDisplay.allCases) { mode in
                        Text(mode.displayName(in: viewModel.settings.language)).tag(mode)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 165)
            }

#if !APP_STORE
            HStack(spacing: 8) {
                Toggle(viewModel.tr("update.autoCheck"), isOn: Binding(
                    get: { viewModel.updateService.autoCheckEnabled },
                    set: { viewModel.updateService.setAutoCheckEnabled($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                Spacer()
                if viewModel.availableUpdateVersion != nil {
                    Button(viewModel.tr("update.install")) {
                        viewModel.updateService.isShowingUpdateSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                } else {
                    Button(viewModel.tr("update.checkNow")) {
                        viewModel.updateService.checkNow(reason: "manual")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(viewModel.updateService.isChecking)
                }
            }
#endif

            Divider()

            HStack {
                Button(viewModel.tr("menubar.openDashboard")) {
                    onOpenDashboard()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer()

                Button {
                    viewModel.rescanDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(viewModel.tr("toolbar.rescan"))

                Button(viewModel.tr("menubar.quit")) {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 345)
#if !APP_STORE
        .sheet(isPresented: Binding(
            get: { viewModel.updateService.isShowingUpdateSheet },
            set: { viewModel.updateService.isShowingUpdateSheet = $0 }
        )) {
            UpdateSheetView(viewModel: viewModel)
        }
#endif
    }

    private var header: some View {
        HStack {
            Image(systemName: "bolt.shield.fill")
                .foregroundStyle(.cyan)
            Text("FluxHID")
                .font(.headline)
            Spacer()
            Circle()
                .fill(viewModel.isEventTapActive ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(viewModel.isEventTapActive ? viewModel.tr("sidebar.filterActive") : viewModel.tr("sidebar.filterLimited"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var backlightKeyboards: [PeripheralState] {
        viewModel.keyboards.filter { $0.capabilities.supportsBrightness && $0.protocolKind == .hidpp }
    }

    private func deviceRow(_ device: PeripheralState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: device.kind.symbolName)
                .frame(width: 20)
                .foregroundStyle(device.kind == .dongle ? Color.secondary : Color.cyan)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(device.pidHex)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    if let rate = device.pollingRate {
                        Text("• \(rate.shortLabel)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            if let bat = device.batteryPercent {
                HStack(spacing: 3) {
                    if device.batteryStatus == .charging {
                        Image(systemName: "bolt.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                    Text("\(bat)%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(bat < 20 ? .red : .primary)
                }
            } else {
                Text(device.kind.displayName(in: viewModel.settings.language))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }
}
