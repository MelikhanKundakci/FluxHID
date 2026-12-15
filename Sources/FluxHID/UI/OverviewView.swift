// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import SwiftUI

struct OverviewView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection

                if viewModel.icueStatus.hasKillableConflicts {
                    icueConflictBanner
                }

                if !viewModel.hasAccessibilityPermission {
                    accessibilityBanner
                }

                if let lowBat = viewModel.lowBatteryBannerDevice {
                    lowBatteryBanner(lowBat)
                }

                ForEach(viewModel.hubWarnings, id: \.hubGroupHex) { warning in
                    usbHubWarningBanner(warning)
                }

                devicesSection

                quickStatsSection
            }
            .padding(24)
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.tr("overview.title"))
                    .font(.title2.bold())
                Text(viewModel.tr("app.subtitle"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(viewModel.tr("overview.menuBarOnly"), isOn: Binding(
                get: { viewModel.settings.menuBarOnly },
                set: { viewModel.settings.menuBarOnly = $0 }
            ))
            .toggleStyle(.switch)
            .help(viewModel.tr("overview.menuBarOnlyHint"))
            Toggle(viewModel.tr("overview.launchAtLogin"), isOn: Binding(
                get: { viewModel.settings.launchAtLogin },
                set: { viewModel.updateLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
        }

        if viewModel.launchAtLoginNeedsApproval {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(viewModel.tr("overview.launchAtLoginNotActive"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(viewModel.tr("overview.openLoginItems")) {
                    viewModel.openLoginItemsSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        }
    }

    private var icueConflictBanner: some View {
        let allLabels = (viewModel.icueStatus.activeHIDConflicts + viewModel.icueStatus.rootBackgroundServices)
            .map(\.displayLabel)
            .joined(separator: ", ")
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.tr("banner.icueTitle"))
                    .font(.headline)
                Text(viewModel.tr("banner.icueDesc", allLabels))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let err = viewModel.statusBannerMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if !viewModel.icueStatus.activeHIDConflicts.isEmpty {
                    Button(viewModel.tr("banner.icueStopUser")) {
                        viewModel.stopUserICUE()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }
                if !viewModel.icueStatus.rootBackgroundServices.isEmpty {
                    Button(viewModel.tr("banner.icueStopAdmin")) {
                        viewModel.stopRootICUEServices()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
        }
        .padding(14)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.orange.opacity(0.35), lineWidth: 1))
    }

    private var accessibilityBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.tr("banner.axTitle"))
                    .font(.headline)
                Text(viewModel.tr("banner.axDesc", InputInterceptor.currentBundlePath))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Button(viewModel.tr("banner.axOpenSettings")) {
                    viewModel.openAccessibilitySettings()
                }
                .buttonStyle(.borderedProminent)

                HStack(spacing: 6) {
                    Button(viewModel.tr("banner.axRevealFinder")) {
                        viewModel.revealAppInFinder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button(viewModel.tr("banner.axRelaunch")) {
                        viewModel.relaunchApp()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.blue.opacity(0.30), lineWidth: 1))
    }

    /// "≈ 4.2 %/h · ~12 h left" — the number that answers "does my battery
    /// drain faster than it should?".
    private func batteryDrainLabel(_ percentPerHour: Double, percent: Int) -> String {
        let rate = viewModel.tr("overview.batteryDrainRate", String(format: "%.1f", percentPerHour))
        guard let hours = BatteryTrend.estimatedRemainingHours(
            currentPercent: percent,
            drainPercentPerHour: percentPerHour
        ) else {
            return rate
        }
        let remaining = hours >= 48
            ? viewModel.tr("overview.batteryRemaining", 48)
            : viewModel.tr("overview.batteryRemaining", Int(hours.rounded()))
        return "\(rate) · \(remaining)"
    }

    private func lowBatteryBanner(_ deviceInfo: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "battery.25")
                .font(.title2)
                .foregroundStyle(.red)
            Text("\(viewModel.tr("diag.lowBatEnable")): \(deviceInfo)")
                .font(.headline)
            Spacer()
        }
        .padding(12)
        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.red.opacity(0.35), lineWidth: 1))
    }

    private func usbHubWarningBanner(_ warning: USBHubWarning) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title2)
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.tr("banner.hubTitle", warning.hubGroupHex))
                    .font(.headline)
                Text(viewModel.tr("banner.hubDesc", warning.receivers.joined(separator: " & "), warning.locationIDs.joined(separator: ", ")))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.yellow.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.yellow.opacity(0.35), lineWidth: 1))
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(viewModel.tr("overview.hardware"))
                .font(.headline)

            if viewModel.devices.isEmpty {
                ContentUnavailableView(
                    viewModel.tr("overview.noDevicesTitle"),
                    systemImage: "cable.connector.slash",
                    description: Text(viewModel.tr("overview.noDevicesDesc"))
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 14)], spacing: 14) {
                    ForEach(viewModel.devices) { device in
                        deviceCard(device)
                    }
                }
            }
        }
    }

    private func deviceCard(_ device: PeripheralState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: device.kind.symbolName)
                    .font(.title2)
                    .foregroundStyle(device.kind == .dongle ? Color.secondary : Color.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text("\(device.kind.displayName(in: viewModel.settings.language)) • \(device.pidHex)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ProtocolPill(text: device.protocolKind.rawValue)
                    }
                }
                Spacer()
                if let bat = device.batteryPercent {
                    Gauge(value: Double(bat), in: 0...100) {
                        EmptyView()
                    } currentValueLabel: {
                        Text("\(bat)%")
                            .font(.caption2.bold().monospacedDigit())
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(bat < 20 ? .red : (device.batteryStatus == .charging ? .green : .cyan))
                    .frame(width: 40, height: 40)
                } else {
                    Circle()
                        .fill(device.isConnected ? Color.green : Color.red)
                        .frame(width: 9, height: 9)
                }
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                if let bat = device.batteryPercent {
                    GridRow {
                        Text(viewModel.tr("overview.battery"))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text(
                                device.batteryStatus == .unknown
                                    ? "\(bat)%"
                                    : "\(bat)% (\(device.batteryStatus.displayName(in: viewModel.settings.language)))"
                            )
                            .fontWeight(.semibold)
                            if device.batteryStatus == .charging {
                                Image(systemName: "bolt.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    if let analysis = BatteryTrend.analyze(viewModel.batterySamples(for: device)),
                       analysis.direction == .draining {
                        GridRow {
                            Text(viewModel.tr("overview.batteryDrain"))
                                .foregroundStyle(.secondary)
                            Text(batteryDrainLabel(analysis.percentPerHour, percent: bat))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let rate = device.pollingRate {
                    GridRow {
                        Text(viewModel.tr("overview.pollingRate"))
                            .foregroundStyle(.secondary)
                        Text(rate.shortLabel)
                    }
                }
                if let dpi = device.dpiX {
                    GridRow {
                        Text(viewModel.tr("overview.dpi"))
                            .foregroundStyle(.secondary)
                        Text("\(dpi) DPI")
                    }
                }
                if let fw = device.firmwareVersion {
                    GridRow {
                        Text(viewModel.tr("overview.firmware"))
                            .foregroundStyle(.secondary)
                        Text(fw)
                            .font(.caption.monospaced())
                    }
                }
                GridRow {
                    Text(viewModel.tr("overview.location"))
                        .foregroundStyle(.secondary)
                    Text(device.locationHex)
                        .font(.caption.monospaced())
                }
                if let lat = device.lastLatencyMs {
                    GridRow {
                        Text(viewModel.tr("overview.latency"))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f ms", lat))
                            .font(.caption.monospacedDigit())
                    }
                }
            }
            .font(.callout)
        }
        .padding(14)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.08), lineWidth: 1))
    }

    private var quickStatsSection: some View {
        HStack(spacing: 14) {
            statTile(
                title: viewModel.tr("overview.blockedChatter"),
                value: "\(viewModel.blockedChatterCount)",
                subtitle: viewModel.activeProfile.antiChatterEnabled
                    ? viewModel.tr("overview.debounceSub", Int(viewModel.activeProfile.debounceThresholdMs))
                    : viewModel.tr("overview.filterDisabled"),
                symbol: "keyboard.badge.ellipsis"
            )
            statTile(
                title: viewModel.tr("overview.mouseAccel"),
                value: viewModel.activeProfile.disableMouseAcceleration ? viewModel.tr("overview.accelOff") : viewModel.tr("overview.accelDefault"),
                subtitle: viewModel.tr("overview.sensitivitySub", viewModel.activeProfile.mouseSensitivity),
                symbol: "cursorarrow.motionlines"
            )
            statTile(
                title: viewModel.tr("sidebar.profile"),
                value: viewModel.activeProfile.name,
                subtitle: viewModel.activeProfile.rgb.effect.displayName(in: viewModel.settings.language),
                symbol: "person.crop.rectangle.stack"
            )
        }
    }

    private func statTile(title: String, value: String, subtitle: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: symbol)
                    .foregroundStyle(.cyan)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title3.bold().monospacedDigit())
                .lineLimit(1)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.08), lineWidth: 1))
    }
}
