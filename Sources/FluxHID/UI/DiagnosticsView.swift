// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import SwiftUI

struct DiagnosticsView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var didCopyDump = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                permissionsCard
                inputTimingCard
                pointerCard
                menuBarBatteryCard
                driversCard
                icueConflictCard
#if !APP_STORE
                updateCard
#endif
                generalCard
                eventsCard
            }
            .padding(24)
        }
        .navigationTitle(viewModel.tr("tab.diagnostics"))
    }

    // MARK: - Input timing

    private var inputTimingCard: some View {
        let telemetry = viewModel.tapTelemetry
        return FluxCard(title: viewModel.tr("diag.inputSection"), symbol: "timer") {
            row(
                label: viewModel.tr("diag.tapLatency"),
                value: String(
                    format: "%.0f µs / %.0f µs / %.0f µs",
                    telemetry.averageMicros,
                    telemetry.p99Micros,
                    telemetry.maxMicros
                )
            )
            row(
                label: viewModel.tr("diag.tapRate"),
                value: String(format: "%.0f/s", telemetry.eventsPerSecond)
            )
            row(
                label: viewModel.tr("diag.tapPassed"),
                value: "\(telemetry.passedCount)"
            )
            row(
                label: viewModel.tr("diag.tapSwallowed"),
                value: "\(chatterSwallowed(telemetry)) / \(guardSwallowed(telemetry)) / \(bindingSwallowed(telemetry))"
            )
            Text(viewModel.tr("diag.tapHint"))
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()
            selfTestRow
        }
    }

    /// End-to-end check of the tap: the user presses something, the app
    /// verifies the event actually arrived and how long it took.
    @ViewBuilder
    private var selfTestRow: some View {
        switch viewModel.inputSelfTest {
        case .idle:
            HStack {
                Text(viewModel.tr("diag.selfTest"))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(viewModel.tr("diag.selfTestStart")) {
                    viewModel.startInputSelfTest()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        case .running:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(viewModel.tr("diag.selfTestPrompt"))
                    .font(.callout)
                Spacer()
                Button(viewModel.tr("diag.selfTestCancel")) {
                    viewModel.cancelInputSelfTest()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        case .passed(let elapsedMs, let averageMicros):
            resultRow(
                text: viewModel.tr("diag.selfTestPassed", Int(elapsedMs), String(format: "%.0f", averageMicros)),
                systemImage: "checkmark.circle.fill",
                color: .green
            )
        case .failedNoTap:
            resultRow(
                text: viewModel.tr("diag.selfTestNoTap"),
                systemImage: "xmark.circle.fill",
                color: .red
            )
        case .failedNoEvent:
            resultRow(
                text: viewModel.tr("diag.selfTestNoEvent"),
                systemImage: "exclamationmark.triangle.fill",
                color: .orange
            )
        }
    }

    private func resultRow(text: String, systemImage: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Label(text, systemImage: systemImage)
                .font(.callout)
                .foregroundStyle(color)
            Spacer()
            Button(viewModel.tr("diag.selfTestAgain")) {
                viewModel.startInputSelfTest()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func chatterSwallowed(_ telemetry: TapTelemetry) -> Int {
        telemetry.swallowedByReason[.chatter] ?? 0
    }

    private func guardSwallowed(_ telemetry: TapTelemetry) -> Int {
        telemetry.swallowedByReason[.guardWindow] ?? 0
    }

    private func bindingSwallowed(_ telemetry: TapTelemetry) -> Int {
        telemetry.swallowedByReason[.binding] ?? 0
    }

    // MARK: - Pointer settings

    private var pointerCard: some View {
        let status = viewModel.pointerStatus
        return FluxCard(title: viewModel.tr("diag.pointerSection"), symbol: "cursorarrow.motionlines") {
            row(
                label: viewModel.tr("diag.pointerCurrent"),
                value: pointerDescription(status?.current)
            )
            row(
                label: viewModel.tr("diag.pointerOriginals"),
                value: status?.originals.map(pointerDescription) ?? viewModel.tr("diag.pointerUnknown")
            )
            HStack {
                Label(
                    status?.isOwnedByFluxHID == true
                        ? viewModel.tr("diag.pointerOwned")
                        : viewModel.tr("diag.pointerNotOwned"),
                    systemImage: status?.isOwnedByFluxHID == true ? "arrow.triangle.2.circlepath" : "checkmark.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button(viewModel.tr("diag.pointerRestore")) {
                    viewModel.restorePointerSettings()
                }
                .disabled(status?.canRestoreOriginals != true)
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(viewModel.tr("diag.pointerResetDefaults")) {
                    viewModel.resetPointerSettingsToSystemDefaults()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Text(viewModel.tr("diag.pointerHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func pointerDescription(_ snapshot: PointerSettingsSnapshot?) -> String {
        guard let snapshot, !snapshot.isEmpty else { return viewModel.tr("diag.pointerUnknown") }
        let acceleration = snapshot.linear == true
            ? viewModel.tr("diag.pointerOff")
            : viewModel.tr("diag.pointerOn")
        let speed = snapshot.scaling.map { String(format: "%.2f", $0) } ?? viewModel.tr("diag.pointerUnknown")
        return "\(acceleration) · \(speed)"
    }

    private func row(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.callout.monospacedDigit())
                .textSelection(.enabled)
        }
    }

    private var permissionsCard: some View {
        FluxCard(title: viewModel.tr("diag.permissions"), symbol: "hand.raised.fill") {
            HStack {
                Label(
                    viewModel.hasAccessibilityPermission ? viewModel.tr("diag.axGranted") : viewModel.tr("diag.axMissing"),
                    systemImage: viewModel.hasAccessibilityPermission ? "checkmark.circle.fill" : "xmark.circle.fill"
                )
                .foregroundStyle(viewModel.hasAccessibilityPermission ? .green : .red)
                Spacer()
                Button(viewModel.tr("banner.axOpenSettings")) {
                    viewModel.openAccessibilitySettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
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

            HStack {
                Text(viewModel.tr("diag.bundlePath"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(InputInterceptor.currentBundlePath)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }

            Label(
                viewModel.isEventTapActive ? viewModel.tr("diag.tapActive") : viewModel.tr("diag.tapInactive"),
                systemImage: viewModel.isEventTapActive ? "checkmark.circle.fill" : "pause.circle.fill"
            )
            .foregroundStyle(viewModel.isEventTapActive ? .green : .orange)
        }
    }

    private var menuBarBatteryCard: some View {
        FluxCard(title: viewModel.tr("menubar.bat.title"), symbol: "battery.100percent") {
            Picker("", selection: $viewModel.settings.menuBarBatteryDisplay) {
                ForEach(MenuBarBatteryDisplay.allCases) { mode in
                    Text(mode.displayName(in: viewModel.settings.language)).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)

            if viewModel.settings.menuBarBatteryDisplay == .selectedDevices {
                if viewModel.batteryDevices.isEmpty {
                    Text(viewModel.tr("overview.noDevicesTitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(viewModel.batteryDevices) { dev in
                            Toggle(isOn: Binding(
                                get: { viewModel.settings.menuBarSelectedDeviceIDs.contains(dev.id) },
                                set: { _ in viewModel.toggleMenuBarDevice(id: dev.id) }
                            )) {
                                HStack {
                                    Text(dev.name)
                                    if let bat = dev.batteryPercent {
                                        Text("(\(bat)%)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if let preview = viewModel.menuBarTextBadge {
                Text(viewModel.tr("menubar.bat.preview", preview))
                    .font(.caption.monospaced())
                    .foregroundStyle(.cyan)
            }
        }
    }

    private var icueConflictCard: some View {
        FluxCard(title: viewModel.tr("diag.icueSection"), symbol: "exclamationmark.triangle.fill", accent: .orange) {
            if viewModel.icueStatus.activeHIDConflicts.isEmpty {
                Label(viewModel.tr("diag.icueUserClear"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack {
                    Label(
                        viewModel.tr("diag.icueUserActive", viewModel.icueStatus.activeHIDConflicts.map(\.displayLabel).joined(separator: ", ")),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                    Spacer()
                    Button(viewModel.tr("banner.icueStopUser")) {
                        viewModel.stopUserICUE()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
            }

            if viewModel.icueStatus.rootBackgroundServices.isEmpty {
                Label(viewModel.tr("diag.icueRootClear"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack {
                    Label(
                        viewModel.tr("diag.icueRootActive", viewModel.icueStatus.rootBackgroundServices.map(\.displayLabel).joined(separator: ", ")),
                        systemImage: "lock.shield.fill"
                    )
                    .foregroundStyle(.orange)
                    Spacer()
                    Button(viewModel.tr("banner.icueStopAdmin")) {
                        viewModel.stopRootICUEServices()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
            }

            if !viewModel.icueStatus.systemExtensions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        viewModel.tr("diag.icueDext", viewModel.icueStatus.systemExtensions.joined(separator: ", ")),
                        systemImage: "info.circle"
                    )
                    .foregroundStyle(.secondary)
                    Text(viewModel.tr("diag.icueDextHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.tr("diag.uninstallScript"))
                    .font(.callout)
                Text("scripts/uninstall-icue.sh")
                    .font(.caption.monospaced())
                    .padding(6)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var driversCard: some View {
        FluxCard(
            title: viewModel.tr("diag.driversSection"),
            symbol: "puzzlepiece.extension.fill",
            headerAccessory: {
                Button {
                    viewModel.copyDiagnosticsDumpToClipboard()
                    didCopyDump = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                        didCopyDump = false
                    }
                } label: {
                    Label(
                        didCopyDump ? viewModel.tr("diag.copied") : viewModel.tr("diag.copyDump"),
                        systemImage: didCopyDump ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        ) {
            ForEach(DriverRegistry.shared.registeredDrivers(), id: \.driverID) { drv in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(drv.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text(drv.driverID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("VIDs: " + drv.supportedVendorIDs.map { String(format: "0x%04X", $0) }.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.cyan)
                }
                .padding(8)
                .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

#if !APP_STORE
    private var updateCard: some View {
        FluxCard(title: viewModel.tr("update.checkNow"), symbol: "arrow.down.circle.fill") {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    if let version = viewModel.availableUpdateVersion {
                        Text(viewModel.tr("update.available", version))
                            .font(.callout.weight(.semibold))
                    } else {
                        Text(viewModel.updateService.upToDate ? viewModel.tr("update.upToDate") : viewModel.tr("update.statusIdle"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text(viewModel.tr("update.currentVersion", viewModel.updateService.currentVersion))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if viewModel.updateService.isChecking {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button(viewModel.tr("update.checkNow")) {
                    viewModel.updateService.checkNow(reason: "manual")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.updateService.isChecking)

                if viewModel.availableUpdateVersion != nil {
                    Button(viewModel.tr("update.install")) {
                        viewModel.updateService.isShowingUpdateSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(viewModel.updateService.isInstalling)
                    Button(viewModel.tr("update.openPage")) {
                        viewModel.updateService.openReleasePage()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Toggle(viewModel.tr("update.autoCheck"), isOn: Binding(
                get: { viewModel.updateService.autoCheckEnabled },
                set: { viewModel.updateService.setAutoCheckEnabled($0) }
            ))
            .controlSize(.small)

            if viewModel.updateService.isHomebrewManaged {
                Text(viewModel.tr("update.hint.homebrew"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let errorKey = viewModel.updateService.lastError {
                Text(viewModel.tr(errorKey))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
#endif

    private var generalCard: some View {
        FluxCard(title: viewModel.tr("diag.generalSection"), symbol: "gearshape.fill") {
            Stepper(
                viewModel.tr("diag.pollInterval", viewModel.settings.pollIntervalSeconds),
                value: $viewModel.settings.pollIntervalSeconds,
                in: 5...300,
                step: 5
            )

            Toggle(viewModel.tr("diag.lowBatEnable"), isOn: $viewModel.settings.lowBatteryAlertsEnabled)

            Stepper(
                viewModel.tr("diag.lowBatThreshold", viewModel.settings.lowBatteryAlertThreshold),
                value: $viewModel.settings.lowBatteryAlertThreshold,
                in: 5...50,
                step: 5
            )

            Divider()
            HStack {
                Text(viewModel.tr("diag.hardwareRestoreHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(viewModel.tr("diag.hardwareRestore")) {
                    viewModel.restoreHardwareModes()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var eventsCard: some View {
        FluxCard(
            title: viewModel.tr("diag.eventsSection"),
            symbol: "waveform.path.ecg",
            headerAccessory: {
                if !viewModel.connectionEvents.isEmpty {
                    Button(viewModel.tr("diag.copyEvents")) {
                        viewModel.copyEventLogToClipboard()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button(viewModel.tr("diag.clearEvents")) {
                        viewModel.clearEvents()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        ) {
            if viewModel.connectionEvents.isEmpty {
                Text(viewModel.tr("diag.noEvents"))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(viewModel.connectionEvents.prefix(30)) { event in
                        HStack(alignment: .top, spacing: 10) {
                            Text(event.timestamp, style: .time)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 65, alignment: .leading)
                            Text(event.kind.label(in: viewModel.settings.language))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(badgeColor(for: event.kind).opacity(0.18), in: Capsule())
                                .foregroundStyle(badgeColor(for: event.kind))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.deviceName)
                                    .font(.callout.weight(.medium))
                                Text(event.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func badgeColor(for kind: ConnectionEvent.Kind) -> Color {
        switch kind {
        case .connected: return .green
        case .disconnected: return .red
        case .timeout: return .orange
        case .icueConflict: return .orange
        case .hubWarning: return .yellow
        case .info: return .blue
        }
    }
}
