// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import FluxHIDCore
import SwiftUI
import UniformTypeIdentifiers

struct MouseView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var selectedMouseID: String?
    @State private var selectedStageIndex: Int = 0
    @State private var linkLiveXY: Bool = true
    @State private var recordingShortcutRow: String?
    @State private var shortcutMonitor: Any?
    @State private var smartShiftThresholdDrafts: [String: Double] = [:]
    @State private var smartShiftTorqueDrafts: [String: Double] = [:]

    private var selectedMouse: PeripheralState? {
        if let selectedMouseID, let found = viewModel.mice.first(where: { $0.id == selectedMouseID }) {
            return found
        }
        return viewModel.mice.first
    }

    private var clampedStageIndex: Int {
        guard let mouse = selectedMouse else { return 0 }
        return min(max(0, selectedStageIndex), max(0, viewModel.dpiStages(for: mouse).count - 1))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hardwareCard
                macOSPointersCard
                buttonBindingsCard
            }
            .padding(24)
        }
        .navigationTitle(viewModel.tr("tab.mouse"))
        .onAppear {
            if let mouse = selectedMouse, let stage = viewModel.currentStageIndex(for: mouse) {
                selectedStageIndex = stage
            }
        }
        .onChange(of: selectedMouse?.activeDpiStage) { _, _ in
            if let mouse = selectedMouse, let stage = viewModel.currentStageIndex(for: mouse) {
                selectedStageIndex = stage
            }
        }
        .onChange(of: selectedMouse?.dpiX) { _, _ in
            if let mouse = selectedMouse, let stage = viewModel.currentStageIndex(for: mouse) {
                selectedStageIndex = stage
            }
        }
        .onDisappear {
            viewModel.stopMouseButtonCapture()
            stopShortcutRecording()
        }
    }

    private var hardwareCard: some View {
        FluxCard(title: viewModel.tr("mouse.hardwareSection"), symbol: "computermouse.fill") {
            if viewModel.mice.isEmpty {
                Text(viewModel.tr("mouse.noMouse"))
                    .foregroundStyle(.secondary)
            } else {
                if viewModel.mice.count > 1 {
                    Picker(viewModel.tr("mouse.selectDevice"), selection: Binding(
                        get: { selectedMouse?.id ?? "" },
                        set: { selectedMouseID = $0 }
                    )) {
                        ForEach(viewModel.mice) { m in
                            Text("\(m.name) (\(m.pidHex))").tag(m.id)
                        }
                    }
                    .pickerStyle(.menu)
                }

                if let mouse = selectedMouse {
                    HStack {
                        Text(mouse.name)
                            .font(.subheadline.weight(.semibold))
                        Text(mouse.pidHex)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        ProtocolPill(text: mouse.protocolKind.rawValue)
                        Spacer()
                        if let currentDPI = mouse.dpiX {
                            Text(viewModel.tr("mouse.activeDPI", currentDPI))
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.cyan)
                        }
                    }

                    if mouse.capabilities.supportsDPI || mouse.capabilities.supportsPollingRate || mouse.capabilities.supportsAngleSnapping {
                        if mouse.capabilities.supportsDPI && !viewModel.dpiStages(for: mouse).isEmpty {
                            dpiStagesEditor(mouse: mouse)
                        }

                        if mouse.capabilities.supportsPollingRate {
                            HStack {
                                Text(viewModel.tr("mouse.pollingRate"))
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { mouse.pollingRate ?? viewModel.activeProfile.preferredPollingRate },
                                    set: { viewModel.setPollingRate($0, for: mouse) }
                                )) {
                                    ForEach(PollingRate.allCases) { rate in
                                        Text(rate.shortLabel).tag(rate)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(maxWidth: 340)
                            }
                            pollingRateMismatchHint(mouse: mouse)
                        }

                        if mouse.capabilities.supportsAngleSnapping {
                            Toggle(
                                viewModel.tr("mouse.angleSnapping"),
                                isOn: Binding(
                                    get: { mouse.angleSnapping ?? viewModel.activeProfile.angleSnapping },
                                    set: { viewModel.setAngleSnapping($0, for: mouse) }
                                )
                            )
                        }

                        if mouse.capabilities.supportsSmartShift {
                            Divider()
                            HStack {
                                Text(viewModel.tr("mouse.smartShift"))
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { mouse.smartShiftMode ?? .ratchet },
                                    set: { mode in
                                        viewModel.setSmartShift(
                                            mode: mode,
                                            threshold: mouse.smartShiftThreshold,
                                            torque: mouse.smartShiftTorque,
                                            for: mouse
                                        )
                                    }
                                )) {
                                    ForEach(SmartShiftMode.allCases, id: \.self) { mode in
                                        Text(mode.displayName(in: viewModel.settings.language)).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(maxWidth: 220)
                            }

                            HStack {
                                Text(viewModel.tr("mouse.smartShiftThreshold"))
                                Slider(
                                    value: Binding(
                                        get: {
                                            smartShiftThresholdDrafts[mouse.id]
                                                ?? Double(mouse.smartShiftThreshold ?? 16)
                                        },
                                        set: { smartShiftThresholdDrafts[mouse.id] = $0 }
                                    ),
                                    in: 1...50,
                                    step: 1,
                                    onEditingChanged: { editing in
                                        guard !editing else { return }
                                        let value = Int(smartShiftThresholdDrafts[mouse.id] ?? Double(mouse.smartShiftThreshold ?? 16))
                                        viewModel.setSmartShift(
                                            mode: nil,
                                            threshold: value,
                                            torque: nil,
                                            for: mouse
                                        )
                                        smartShiftThresholdDrafts[mouse.id] = nil
                                    }
                                )
                                Text("\(Int(smartShiftThresholdDrafts[mouse.id] ?? Double(mouse.smartShiftThreshold ?? 16)))")
                                    .font(.callout.monospacedDigit())
                                    .frame(width: 40, alignment: .trailing)
                            }

                            if mouse.capabilities.supportsTunableTorque {
                                HStack {
                                    Text(viewModel.tr("mouse.smartShiftTorque"))
                                    Slider(
                                        value: Binding(
                                            get: {
                                                smartShiftTorqueDrafts[mouse.id]
                                                    ?? Double(mouse.smartShiftTorque ?? 50)
                                            },
                                            set: { smartShiftTorqueDrafts[mouse.id] = $0 }
                                        ),
                                        in: 1...100,
                                        step: 1,
                                        onEditingChanged: { editing in
                                            guard !editing else { return }
                                            let value = Int(smartShiftTorqueDrafts[mouse.id] ?? Double(mouse.smartShiftTorque ?? 50))
                                            viewModel.setSmartShift(
                                                mode: nil,
                                                threshold: nil,
                                                torque: value,
                                                for: mouse
                                            )
                                            smartShiftTorqueDrafts[mouse.id] = nil
                                        }
                                    )
                                    Text("\(Int(smartShiftTorqueDrafts[mouse.id] ?? Double(mouse.smartShiftTorque ?? 50)))%")
                                        .font(.callout.monospacedDigit())
                                        .frame(width: 45, alignment: .trailing)
                                }
                            }
                        }

                        if mouse.capabilities.supportsThumbwheel {
                            Divider()
                            Toggle(viewModel.tr("mouse.thumbwheelEnabled"), isOn: Binding(
                                get: { viewModel.thumbwheelEnabled(for: mouse) },
                                set: { viewModel.setThumbwheelEnabled($0, for: mouse) }
                            ))
                            if viewModel.thumbwheelEnabled(for: mouse) {
                                buttonBindingRow(
                                    title: viewModel.tr("mouse.thumbwheelTap"),
                                    rowKey: "thumbwheel",
                                    binding: Binding(
                                        get: { viewModel.thumbwheelBinding(for: mouse) },
                                        set: { viewModel.setThumbwheelBinding($0, for: mouse) }
                                    )
                                )
                            }
                            Text(viewModel.tr("mouse.thumbwheelHint"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text(viewModel.tr("mouse.nonBragiNote", mouse.protocolKind.rawValue))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func dpiStagesEditor(mouse: PeripheralState) -> some View {
        let stages = viewModel.dpiStages(for: mouse)
        let idx = min(max(0, selectedStageIndex), max(0, stages.count - 1))
        let stage = stages[idx]

        return VStack(alignment: .leading, spacing: 12) {
            Text(viewModel.tr("mouse.dpiStages"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            // 5 clean selectable stage pills
            HStack(spacing: 8) {
                ForEach(Array(stages.enumerated()), id: \.element.id) { stageIdx, st in
                    Button {
                        selectedStageIndex = stageIdx
                        viewModel.selectDPIStage(index: stageIdx, for: mouse)
                    } label: {
                        VStack(spacing: 2) {
                            Text(viewModel.tr("mouse.stageLabel", stageIdx + 1))
                                .font(.caption2)
                            Text("\(st.dpiX)")
                                .font(.callout.bold().monospacedDigit())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(idx == stageIdx ? .cyan : .secondary)
                }
            }

            // Editor for currently selected stage
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle(viewModel.tr("mouse.linkXY"), isOn: Binding(
                        get: { stage.linkXY },
                        set: { value in
                            viewModel.updateDPIStage(for: mouse, index: idx) { $0.linkXY = value }
                            linkLiveXY = value
                        }
                    ))
                    Spacer()
                    Button(viewModel.tr("mouse.applyDPI")) {
                        viewModel.selectDPIStage(index: idx, for: mouse)
                        viewModel.setDPI(
                            dpiX: stage.dpiX,
                            dpiY: stage.linkXY ? stage.dpiX : stage.dpiY,
                            for: mouse
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                HStack {
                    Text("X: \(stage.dpiX) DPI")
                        .font(.callout.monospacedDigit())
                        .frame(width: 95, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(stage.dpiX) },
                            set: { val in
                                let minDPI = Double(mouse.dpiMin ?? 200)
                                let maxDPI = Double(mouse.dpiMax ?? 18000)
                                let value = Int(min(maxDPI, max(minDPI, val)))
                                viewModel.updateDPIStage(for: mouse, index: idx) { updated in
                                    updated.dpiX = value
                                    if updated.linkXY {
                                        updated.dpiY = value
                                    }
                                }
                            }
                        ),
                        in: Double(mouse.dpiMin ?? 200)...Double(mouse.dpiMax ?? 18000),
                        step: 50
                    )
                }

                if !stage.linkXY {
                    HStack {
                        Text("Y: \(stage.dpiY) DPI")
                            .font(.callout.monospacedDigit())
                            .frame(width: 95, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(stage.dpiY) },
                                set: { value in
                                    let minDPI = Double(mouse.dpiMin ?? 200)
                                    let maxDPI = Double(mouse.dpiMax ?? 18000)
                                    let clamped = Int(min(maxDPI, max(minDPI, value)))
                                    viewModel.updateDPIStage(for: mouse, index: idx) { $0.dpiY = clamped }
                                }
                            ),
                            in: Double(mouse.dpiMin ?? 200)...Double(mouse.dpiMax ?? 18000),
                            step: 50
                        )
                    }
                }

                HStack {
                    Text(viewModel.tr("mouse.sniperDPI"))
                        .font(.callout)
                    Slider(
                        value: Binding(
                            get: { Double(viewModel.sniperDPI(for: mouse)) },
                            set: { value in viewModel.setSniperDPI(Int(value), for: mouse) }
                        ),
                        in: 200...3200,
                        step: 50
                    )
                    Text("\(viewModel.sniperDPI(for: mouse)) DPI")
                        .font(.callout.monospacedDigit())
                        .frame(width: 80, alignment: .trailing)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var macOSPointersCard: some View {
        FluxCard(title: viewModel.tr("mouse.macosSection"), symbol: "cursorarrow.motionlines") {
            Toggle(viewModel.tr("mouse.disableAccel"), isOn: Binding(
                get: { viewModel.activeProfile.disableMouseAcceleration },
                set: { value in viewModel.mutateActiveProfile { $0.disableMouseAcceleration = value } }
            ))

            HStack {
                Text(viewModel.tr("mouse.sensitivity"))
                Slider(
                    value: Binding(
                        get: { viewModel.activeProfile.mouseSensitivity },
                        set: { value in viewModel.mutateActiveProfile { $0.mouseSensitivity = value } }
                    ),
                    in: 0.2...3.0,
                    step: 0.05
                )
                Text(String(format: "%.2fx", viewModel.activeProfile.mouseSensitivity))
                    .monospacedDigit()
                    .frame(width: 55, alignment: .trailing)
            }

            Toggle(viewModel.tr("mouse.reverseScroll"), isOn: Binding(
                get: { viewModel.activeProfile.mouseReverseScroll },
                set: { value in viewModel.mutateActiveProfile { $0.mouseReverseScroll = value } }
            ))

            HStack {
                Text(viewModel.tr("mouse.scrollSpeed"))
                Slider(
                    value: Binding(
                        get: { viewModel.activeProfile.mouseScrollMultiplier },
                        set: { value in viewModel.mutateActiveProfile { $0.mouseScrollMultiplier = value } }
                    ),
                    in: 0.5...5.0,
                    step: 0.25
                )
                Text(String(format: "%.2fx", viewModel.activeProfile.mouseScrollMultiplier))
                    .monospacedDigit()
                    .frame(width: 55, alignment: .trailing)
            }
        }
    }

    private var bindingDeviceKey: String? { selectedMouse?.dongleKey }

    /// 125 Hz costs ~8 ms of input latency versus ~1 ms at 1000 Hz — the
    /// single most common cause of "my mouse feels laggy" that has nothing
    /// to do with the app. Shown as advice, never forced: on a wireless
    /// mouse the high rate is a battery trade-off.
    @ViewBuilder
    private func pollingRateMismatchHint(mouse: PeripheralState) -> some View {
        let preferred = viewModel.activeProfile.preferredPollingRate
        if DeviceProfileSync.pollingRateMismatch(deviceRate: mouse.pollingRate, preferred: preferred) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(viewModel.tr("mouse.pollingMismatch",
                                  mouse.pollingRate?.shortLabel ?? "—",
                                  preferred.shortLabel))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                // Some firmware locks the report rate (wireless receivers);
                // showing a button that cannot work would be a lie.
                if !mouse.capabilities.pollingRateReadOnly {
                    Button(viewModel.tr("mouse.pollingApply")) {
                        viewModel.setPollingRate(preferred, for: mouse)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func binding(for buttonNumber: Int) -> MouseButtonBinding {
        viewModel.activeProfile.binding(forMouseButton: buttonNumber, deviceKey: bindingDeviceKey)
    }

    private func setBinding(_ binding: MouseButtonBinding, for buttonNumber: Int) {
        if let key = bindingDeviceKey {
            viewModel.setMouseButtonBinding(binding, for: buttonNumber, deviceKey: key)
        } else {
            viewModel.setMouseButtonBinding(binding, for: buttonNumber)
        }
    }

    private var buttonBindingsCard: some View {
        FluxCard(
            title: viewModel.tr("mouse.buttonsSection"),
            symbol: "hand.tap.fill",
            headerAccessory: {
                HStack(spacing: 8) {
                    Button {
                        if viewModel.isCapturingMouseButton {
                            viewModel.stopMouseButtonCapture()
                        } else {
                            viewModel.startMouseButtonCapture()
                        }
                    } label: {
                        Label(
                            viewModel.isCapturingMouseButton
                                ? viewModel.tr("mouse.detectingButton")
                                : viewModel.tr("mouse.detectButton"),
                            systemImage: viewModel.isCapturingMouseButton ? "dot.radiowaves.left.and.right" : "record.circle"
                        )
                    }
                    .buttonStyle(.bordered)
                    .tint(viewModel.isCapturingMouseButton ? .orange : .cyan)
                    .controlSize(.small)

                    Menu {
                        ForEach(5...15, id: \.self) { buttonNumber in
                            Button(viewModel.tr("mouse.dynamicBtn", buttonNumber + 1, buttonNumber)) {
                                viewModel.addExtraMouseButton(buttonNumber, deviceKey: bindingDeviceKey)
                            }
                        }
                    } label: {
                        Label(viewModel.tr("mouse.addButtonMenu"), systemImage: "plus")
                    }
                    .controlSize(.small)

                    // One click for the most common gaming complaint: a game
                    // never sees mouse4/mouse5 while FluxHID maps them to
                    // Back/Forward, so they feel dead in-game.
                    Button {
                        viewModel.passSideButtonsThroughToGames(for: selectedMouse)
                    } label: {
                        Label(viewModel.tr("mouse.sideButtonsPassthrough"), systemImage: "gamecontroller")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(viewModel.tr("mouse.sideButtonsPassthroughHint"))
                }
            }
        ) {
            if let mouse = selectedMouse {
                Text("\(viewModel.tr("mouse.bindingsFor")) \(mouse.name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            buttonBindingRow(
                title: viewModel.tr("mouse.btnBack"),
                rowKey: "back",
                binding: Binding(
                    get: { binding(for: 3) },
                    set: { setBinding($0, for: 3) }
                )
            )
            buttonBindingRow(
                title: viewModel.tr("mouse.btnForward"),
                rowKey: "forward",
                binding: Binding(
                    get: { binding(for: 4) },
                    set: { setBinding($0, for: 4) }
                )
            )
            buttonBindingRow(
                title: viewModel.tr("mouse.btnMiddle"),
                rowKey: "middle",
                binding: Binding(
                    get: { binding(for: 2) },
                    set: { setBinding($0, for: 2) }
                )
            )

            ForEach(viewModel.configuredExtraButtons(for: selectedMouse), id: \.self) { buttonNumber in
                HStack(spacing: 8) {
                    buttonBindingRow(
                        title: viewModel.tr("mouse.dynamicBtn", buttonNumber + 1, buttonNumber),
                        rowKey: "extra-\(buttonNumber)",
                        binding: Binding(
                            get: { binding(for: buttonNumber) },
                            set: { setBinding($0, for: buttonNumber) }
                        )
                    )
                    Button(role: .destructive) {
                        viewModel.removeExtraMouseButton(buttonNumber, deviceKey: bindingDeviceKey)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }
            }

            ForEach(viewModel.vendorKeys(for: selectedMouse), id: \.self) { vendorKey in
                HStack(spacing: 8) {
                    buttonBindingRow(
                        title: friendlyVendorButtonTitle(for: vendorKey),
                        rowKey: "vendor-\(vendorKey)",
                        binding: Binding(
                            get: { viewModel.vendorBinding(for: vendorKey, device: selectedMouse) },
                            set: { value in
                                if let key = bindingDeviceKey {
                                    viewModel.setVendorButtonBinding(value, for: vendorKey, deviceKey: key)
                                } else {
                                    viewModel.setVendorButtonBinding(value, for: vendorKey)
                                }
                            }
                        )
                    )
                    Button(role: .destructive) {
                        viewModel.removeVendorButtonBinding(for: vendorKey, deviceKey: bindingDeviceKey)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }
            }

            Divider()

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    let hasDetected = (viewModel.lastObservedMouseButton != nil || viewModel.lastObservedVendorButton != nil)
                    Image(systemName: hasDetected ? "checkmark.circle.fill" : "computermouse")
                        .foregroundStyle(hasDetected ? Color.cyan : Color.secondary)
                    if let btnIndex = viewModel.lastObservedMouseButton {
                        Text(viewModel.tr("mouse.lastButton", Int(btnIndex) + 1, Int(btnIndex)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.cyan)
                        if let name = viewModel.lastObservedMouseDeviceName {
                            Text("· \(name)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if viewModel.lastObservedVendorButton == nil {
                        Text(viewModel.tr("mouse.pressToTest"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                if let vendorEvt = viewModel.lastObservedVendorButton {
                    Text(viewModel.tr("mouse.lastVendorButton", vendorEvt.displayName))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.cyan)
                }
                Text(viewModel.tr("mouse.multiButtonHint"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func friendlyVendorButtonTitle(for key: String) -> String {
        let parts = key.split(separator: ":")
        if parts.count == 3, let bit = Int(parts[2]) {
            return viewModel.tr("mouse.hwButton", bit + 1, String(parts[1]))
        }
        return key
    }

    private func buttonBindingRow(
        title: String,
        rowKey: String,
        binding: Binding<MouseButtonBinding>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                MouseActionPicker(
                    binding: binding,
                    language: viewModel.settings.language,
                    macros: viewModel.settings.macros
                )
                .frame(maxWidth: 260)
            }

            if binding.wrappedValue.action == .customShortcut {
                HStack(spacing: 8) {
                    Text(shortcutLabel(binding.wrappedValue.shortcut))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(recordingShortcutRow == rowKey
                        ? viewModel.tr("mouse.shortcutPress")
                        : viewModel.tr("mouse.shortcutRecord")) {
                        if recordingShortcutRow == rowKey {
                            stopShortcutRecording()
                        } else {
                            startShortcutRecording(for: rowKey, binding: binding)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(recordingShortcutRow == rowKey ? .orange : .cyan)
                }
            }

            if binding.wrappedValue.action == .openTarget {
                HStack(spacing: 8) {
                    TextField(
                        viewModel.tr("mouse.openTargetPlaceholder"),
                        text: Binding(
                            get: { binding.wrappedValue.openTarget ?? "" },
                            set: { binding.wrappedValue.openTarget = $0 }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    Button(viewModel.tr("mouse.chooseApp")) {
                        chooseApplication { path in
                            binding.wrappedValue.openTarget = path
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if let target = binding.wrappedValue.openTarget, !target.isEmpty,
                   !isValidOpenTarget(target) {
                    Label(viewModel.tr("mouse.openTargetInvalid"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func isValidOpenTarget(_ target: String) -> Bool {
        if let url = URL(string: target), url.scheme != nil { return true }
        let path = (target as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: path) { return true }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) != nil { return true }
        return FileManager.default.fileExists(atPath: "/Applications/\(target).app")
    }

    private func startShortcutRecording(for rowKey: String, binding: Binding<MouseButtonBinding>) {
        stopShortcutRecording()
        recordingShortcutRow = rowKey
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            if event.keyCode == 53 { // Escape cancels
                stopShortcutRecording()
                return nil
            }
            if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                return nil
            }
            binding.wrappedValue.action = .customShortcut
            binding.wrappedValue.macroID = nil
            binding.wrappedValue.shortcut = KeyShortcut(
                keyCode: event.keyCode,
                modifiers: cgFlags(from: event.modifierFlags).rawValue
            )
            stopShortcutRecording()
            return nil
        }
    }

    private func stopShortcutRecording() {
        if let monitor = shortcutMonitor {
            NSEvent.removeMonitor(monitor)
        }
        shortcutMonitor = nil
        recordingShortcutRow = nil
    }

    private func cgFlags(from modifiers: NSEvent.ModifierFlags) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    private func shortcutLabel(_ shortcut: KeyShortcut?) -> String {
        guard let shortcut else { return viewModel.tr("mouse.shortcutNone") }
        let flags = CGEventFlags(rawValue: shortcut.modifiers)
        var text = ""
        if flags.contains(.maskControl) { text += "⌃" }
        if flags.contains(.maskAlternate) { text += "⌥" }
        if flags.contains(.maskShift) { text += "⇧" }
        if flags.contains(.maskCommand) { text += "⌘" }
        if let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: true),
           let nsEvent = NSEvent(cgEvent: event),
           let characters = nsEvent.charactersIgnoringModifiers,
           let first = characters.unicodeScalars.first,
           first.value >= 32,
           !characters.isEmpty {
            text += characters.uppercased()
        } else {
            text += "Key \(shortcut.keyCode)"
        }
        return text
    }

    private func chooseApplication(_ completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            completion(url.path)
        }
    }
}
