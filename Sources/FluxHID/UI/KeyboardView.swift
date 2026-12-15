// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import SwiftUI

private enum KeyboardSubTab: String, CaseIterable, Identifiable {
    case chatter
    case hardware
    case macros

    var id: String { rawValue }
}

private enum KeyCaptureTarget {
    case from
    case to
    case macroKey
}

struct KeyboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var subTab: KeyboardSubTab = .chatter
    @State private var selectedKeyboardID: String?
    @State private var remapFromKey: UInt16 = 57 // Caps Lock
    @State private var remapToKey: UInt16 = 53   // Escape
    @State private var newKeyMacroKey: UInt16 = 115 // Home
    @State private var newKeyMacroMacroID: UUID?
    @State private var capturingTarget: KeyCaptureTarget?
    @State private var keyCaptureMonitor: Any?
    @State private var newMacroName: String = ""
    @State private var newMacroText: String = ""
    @State private var newStepKind: MacroStepKind = .text
    @State private var newStepText: String = ""
    @State private var newStepDelayMs: Int = 120
    @State private var newStepButton: UInt16 = 0
    @State private var newStepMoveX: Int = 0
    @State private var newStepMoveY: Int = 0
    @State private var recordingMacroKeyFor: UUID?
    @State private var macroKeyMonitor: Any?

    private var selectedKeyboard: PeripheralState? {
        if let selectedKeyboardID, let found = viewModel.keyboards.first(where: { $0.id == selectedKeyboardID }) {
            return found
        }
        return viewModel.keyboards.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("", selection: $subTab) {
                    Text(viewModel.tr("kb.sub.chatter")).tag(KeyboardSubTab.chatter)
                    Text(viewModel.tr("kb.sub.layout")).tag(KeyboardSubTab.hardware)
                    Text(viewModel.tr("kb.sub.macros")).tag(KeyboardSubTab.macros)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                switch subTab {
                case .chatter:
                    chatterTab
                case .hardware:
                    hardwareAndRemapsTab
                case .macros:
                    macroStudioTab
                }
            }
            .padding(24)
        }
        .navigationTitle(viewModel.tr("tab.keyboard"))
        .onDisappear {
            stopKeyCapture()
            stopMacroKeyRecording()
        }
    }

    private func startKeyCapture(for target: KeyCaptureTarget) {
        stopKeyCapture()
        capturingTarget = target
        keyCaptureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            let code = event.keyCode
            switch target {
            case .from: remapFromKey = code
            case .to: remapToKey = code
            case .macroKey: newKeyMacroKey = code
            }
            stopKeyCapture()
            return nil
        }
    }

    private func stopKeyCapture() {
        if let monitor = keyCaptureMonitor {
            NSEvent.removeMonitor(monitor)
            keyCaptureMonitor = nil
        }
        capturingTarget = nil
    }

    private func keyCodeOptions(including code: UInt16) -> [(code: UInt16, name: String)] {
        if KeyChatterFilter.commonKeyCodes.contains(where: { $0.code == code }) {
            return KeyChatterFilter.commonKeyCodes
        }
        return [(code, KeyChatterFilter.keyName(for: code))] + KeyChatterFilter.commonKeyCodes
    }

    // MARK: - Sub-Tab 1: Anti-Chatter

    private var chatterTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            FluxCard(title: viewModel.tr("kb.chatterSection"), symbol: "keyboard.badge.ellipsis") {
                Toggle(
                    viewModel.tr("kb.enableChatter"),
                    isOn: Binding(
                        get: { viewModel.activeProfile.antiChatterEnabled },
                        set: { value in viewModel.mutateActiveProfile { $0.antiChatterEnabled = value } }
                    )
                )

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(viewModel.tr("kb.debounceTime"))
                        Spacer()
                        Text("\(Int(viewModel.activeProfile.debounceThresholdMs)) ms")
                            .font(.callout.bold().monospacedDigit())
                            .foregroundStyle(.cyan)
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.activeProfile.debounceThresholdMs },
                            set: { value in viewModel.mutateActiveProfile { $0.debounceThresholdMs = value } }
                        ),
                        in: 0...120,
                        step: 5
                    )
                    Text(viewModel.tr("kb.debounceHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("\(viewModel.tr("kb.blockedCount")): \(viewModel.blockedChatterCount)")
                        .font(.callout.monospacedDigit())
                    Spacer()
                    Button(viewModel.tr("kb.resetStats")) {
                        viewModel.resetChatterStats()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                TextField(viewModel.tr("kb.testField"), text: $viewModel.testTypingText)
                    .textFieldStyle(.roundedBorder)
            }

            if !viewModel.keyStats.isEmpty {
                FluxCard(title: viewModel.tr("kb.problemKeys"), symbol: "exclamationmark.bubble.fill", accent: .orange) {
                    ForEach(viewModel.keyStats) { stat in
                        HStack {
                            Text(stat.keyName)
                                .font(.headline)
                                .frame(width: 70, alignment: .leading)
                            Text(viewModel.tr("kb.blockedTimes", stat.blockedCount))
                                .foregroundStyle(.secondary)
                            Text(viewModel.tr("kb.shortestBounce", stat.shortestIntervalMs))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.orange)
                            Spacer()
                            if let overrideMs = viewModel.activeProfile.perKeyDebounceMs[stat.keyCode] {
                                Button(viewModel.tr("kb.overrideReset", Int(overrideMs))) {
                                    viewModel.setPerKeyDebounce(keyCode: stat.keyCode, ms: nil)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else {
                                Button(viewModel.tr("kb.boostKey")) {
                                    viewModel.setPerKeyDebounce(
                                        keyCode: stat.keyCode,
                                        ms: min(120, viewModel.activeProfile.debounceThresholdMs + 20)
                                    )
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    // MARK: - Sub-Tab 2: Hardware & Key Remaps

    private var hardwareAndRemapsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            FluxCard(title: viewModel.tr("kb.hardwareSection"), symbol: "keyboard.fill") {
                if viewModel.keyboards.count > 1 {
                    Picker(viewModel.tr("kb.selectDevice"), selection: Binding(
                        get: { selectedKeyboard?.id ?? "" },
                        set: { selectedKeyboardID = $0 }
                    )) {
                        ForEach(viewModel.keyboards) { kb in
                            Text("\(kb.name) (\(kb.pidHex))").tag(kb.id)
                        }
                    }
                }

                if let kb = selectedKeyboard {
                    HStack {
                        Text(kb.name)
                            .font(.subheadline.weight(.semibold))
                        Text(kb.pidHex)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        ProtocolPill(text: kb.protocolKind.rawValue)
                        Spacer()
                    }

                    if kb.capabilities.supportsPollingRate {
                        HStack {
                            Text(viewModel.tr("kb.pollingRate"))
                            Spacer()
                            if kb.capabilities.pollingRateReadOnly {
                                Text(viewModel.tr("kb.pollingLocked"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                Picker("", selection: Binding(
                                    get: { kb.pollingRate ?? viewModel.activeProfile.preferredPollingRate },
                                    set: { viewModel.setPollingRate($0, for: kb) }
                                )) {
                                    ForEach(PollingRate.allCases) { rate in
                                        Text(rate.shortLabel).tag(rate)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(maxWidth: 340)
                            }
                        }
                    }

                    if kb.capabilities.supportsSleepTimer {
                        HStack {
                            Text(viewModel.tr("kb.sleepTimer"))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { viewModel.sleepTimeoutMinutes(for: kb) ?? 15 },
                                set: { mins in
                                    viewModel.setSleepTimeout(minutes: mins, for: kb)
                                }
                            )) {
                                Text(viewModel.tr("kb.sleepOff")).tag(0)
                                Text(viewModel.tr("kb.sleepMin", 5)).tag(5)
                                Text(viewModel.tr("kb.sleepMin", 15)).tag(15)
                                Text(viewModel.tr("kb.sleepMin", 30)).tag(30)
                                Text(viewModel.tr("kb.sleepMin", 60)).tag(60)
                                // Imported profiles may carry a value outside
                                // the offered presets; keep it selectable
                                // instead of showing an empty picker.
                                if let stored = viewModel.sleepTimeoutMinutes(for: kb),
                                   ![0, 5, 15, 30, 60].contains(stored) {
                                    Text(viewModel.tr("kb.sleepMin", stored)).tag(stored)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 160)
                        }
                    }
                }

                Divider()

                Toggle(
                    viewModel.tr("kb.swapCmdOpt"),
                    isOn: Binding(
                        get: { viewModel.activeProfile.swapCommandOption },
                        set: { value in viewModel.mutateActiveProfile { $0.swapCommandOption = value } }
                    )
                )
                Toggle(
                    viewModel.tr("kb.capsToEsc"),
                    isOn: Binding(
                        get: { viewModel.activeProfile.capsLockToEscape },
                        set: { value in viewModel.mutateActiveProfile { $0.capsLockToEscape = value } }
                    )
                )
            }

            FluxCard(
                title: viewModel.tr("kb.remapSection"),
                symbol: "arrow.left.arrow.right",
                headerAccessory: {
                    if !viewModel.activeProfile.keyRemaps.isEmpty {
                        Button(role: .destructive) {
                            viewModel.clearKeyRemaps()
                        } label: {
                            Label(viewModel.tr("kb.clearAll"), systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.small)
                    }
                }
            ) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(viewModel.tr("kb.fromKey"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Button {
                            if capturingTarget == .from {
                                stopKeyCapture()
                            } else {
                                startKeyCapture(for: .from)
                            }
                        } label: {
                            HStack {
                                Text(capturingTarget == .from
                                    ? viewModel.tr("kb.pressAnyKey")
                                    : KeyChatterFilter.keyName(for: remapFromKey))
                                Spacer()
                                Image(systemName: "record.circle")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .help(viewModel.tr("kb.recordKey"))
                        .buttonStyle(.bordered)
                        .tint(capturingTarget == .from ? .orange : .secondary)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)

                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(viewModel.tr("kb.toKey"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Picker("", selection: $remapToKey) {
                                ForEach(keyCodeOptions(including: remapToKey), id: \.code) { item in
                                    Text(item.name).tag(item.code)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                if capturingTarget == .to {
                                    stopKeyCapture()
                                } else {
                                    startKeyCapture(for: .to)
                                }
                            } label: {
                                if capturingTarget == .to {
                                    Text(viewModel.tr("kb.pressAnyKey"))
                                } else {
                                    Image(systemName: "record.circle")
                                }
                            }
                            .help(viewModel.tr("kb.recordKey"))
                            .buttonStyle(.bordered)
                            .tint(capturingTarget == .to ? .orange : .secondary)
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                HStack {
                    if remapFromKey == remapToKey {
                        Text(viewModel.tr("kb.sameKeyHint"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    Button {
                        stopKeyCapture()
                        viewModel.addKeyRemap(from: remapFromKey, to: remapToKey)
                    } label: {
                        Label(viewModel.tr("kb.addRemap"), systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(remapFromKey == remapToKey)
                }

                if viewModel.activeProfile.keyRemaps.isEmpty {
                    Text(viewModel.tr("kb.remapEmpty"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach(viewModel.activeProfile.keyRemaps) { rule in
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { viewModel.toggleKeyRemap(id: rule.id, enabled: $0) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)

                                Text("\(KeyChatterFilter.keyName(for: rule.fromKeyCode)) → \(KeyChatterFilter.keyName(for: rule.toKeyCode))")
                                    .font(.callout.monospaced().weight(.medium))
                                    .foregroundStyle(rule.isEnabled ? .primary : .secondary)

                                Spacer()

                                Button(role: .destructive) {
                                    viewModel.removeKeyRemap(id: rule.id)
                                } label: {
                                    Label(viewModel.tr("kb.delete"), systemImage: "trash")
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }

            FluxCard(
                title: viewModel.tr("kb.keyMacroSection"),
                symbol: "keyboard.badge.ellipsis"
            ) {
                Text(viewModel.tr("kb.keyMacroHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(viewModel.tr("kb.fromKey"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Button {
                            if capturingTarget == .macroKey {
                                stopKeyCapture()
                            } else {
                                startKeyCapture(for: .macroKey)
                            }
                        } label: {
                            HStack {
                                Text(capturingTarget == .macroKey
                                    ? viewModel.tr("kb.pressAnyKey")
                                    : KeyChatterFilter.keyName(for: newKeyMacroKey))
                                Spacer()
                                Image(systemName: "record.circle")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(capturingTarget == .macroKey ? .orange : .secondary)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)

                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(viewModel.tr("kb.macro"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $newKeyMacroMacroID) {
                            Text(viewModel.tr("kb.chooseMacro")).tag(UUID?.none)
                            ForEach(viewModel.settings.macros) { macro in
                                Text(macro.name).tag(Optional(macro.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity)

                    Button {
                        viewModel.addKeyMacroBinding(from: newKeyMacroKey, macroID: newKeyMacroMacroID)
                    } label: {
                        Label(viewModel.tr("kb.addKeyMacro"), systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(newKeyMacroMacroID == nil)
                    .padding(.bottom, 1)
                }

                if viewModel.activeProfile.keyMacroBindings.isEmpty {
                    Text(viewModel.tr("kb.keyMacroEmpty"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach(viewModel.activeProfile.keyMacroBindings) { binding in
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { binding.isEnabled },
                                    set: { viewModel.setKeyMacroBindingEnabled(id: binding.id, enabled: $0) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)

                                Text(KeyChatterFilter.keyName(for: binding.fromKeyCode))
                                    .font(.callout.monospaced().weight(.medium))
                                Image(systemName: "arrow.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(
                                    viewModel.settings.macros.first(where: { $0.id == binding.macroID })?.name
                                        ?? viewModel.tr("kb.deletedMacro")
                                )
                                .font(.callout.weight(.medium))
                                .foregroundStyle(binding.isEnabled ? .primary : .secondary)

                                Spacer()

                                Button(role: .destructive) {
                                    viewModel.removeKeyMacroBinding(id: binding.id)
                                } label: {
                                    Label(viewModel.tr("kb.delete"), systemImage: "trash")
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Sub-Tab 3: Macro Studio

    private var macroStudioTab: some View {
        FluxCard(title: viewModel.tr("kb.macroSection"), symbol: "command.square.fill") {
            Text(viewModel.tr("kb.macroRunHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if viewModel.activeProfile.swapCommandOption {
                Text(viewModel.tr("kb.macroSwapHint"))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                TextField(viewModel.tr("kb.macroName"), text: $newMacroName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
                TextField(viewModel.tr("kb.macroText"), text: $newMacroText)
                    .textFieldStyle(.roundedBorder)
                Button(viewModel.tr("kb.newMacro")) {
                    viewModel.addMacro(name: newMacroName, text: newMacroText)
                    newMacroName = ""
                    newMacroText = ""
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(newMacroName.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if viewModel.settings.macros.isEmpty {
                Text(viewModel.tr("kb.macroEmpty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(viewModel.settings.macros) { macro in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(macro.name)
                                .font(.headline)
                            Text(macroSummary(macro))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(viewModel.tr("kb.testMacro")) {
                            viewModel.testRunMacro(macro)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            viewModel.duplicateMacro(id: macro.id)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(viewModel.tr("kb.duplicateMacro"))

                        Button {
                            viewModel.deleteMacro(id: macro.id)
                        } label: {
                            Label(viewModel.tr("kb.delete"), systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.small)
                    }

                    if macro.steps.isEmpty {
                        Text(viewModel.tr("kb.macroStepEmpty"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(Array(macro.steps.enumerated()), id: \.element.id) { index, step in
                        HStack(spacing: 8) {
                            Image(systemName: stepIcon(step.kind))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            stepEditor(step, macro: macro)
                            Spacer()
                            Button {
                                viewModel.moveMacroStep(macroID: macro.id, stepID: step.id, offset: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)
                            Button {
                                viewModel.moveMacroStep(macroID: macro.id, stepID: step.id, offset: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == macro.steps.count - 1)
                            Button {
                                viewModel.removeMacroStep(macroID: macro.id, stepID: step.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .tint(.red)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                    }

                    HStack(spacing: 8) {
                        Picker("", selection: $newStepKind) {
                            ForEach(MacroStepKind.allCases, id: \.self) { kind in
                                Text(kind.displayName(in: viewModel.settings.language)).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 130)

                        switch newStepKind {
                        case .text:
                            TextField(viewModel.tr("kb.macroText"), text: $newStepText)
                                .textFieldStyle(.roundedBorder)
                        case .delayMs:
                            Stepper(value: $newStepDelayMs, in: 10...10000, step: 10) {
                                Text("\(newStepDelayMs) ms")
                                    .monospacedDigit()
                                    .frame(width: 80, alignment: .leading)
                            }
                        case .mouseClick:
                            Picker("", selection: $newStepButton) {
                                Text(viewModel.tr("kb.mouseLeft")).tag(UInt16(0))
                                Text(viewModel.tr("kb.mouseRight")).tag(UInt16(1))
                                Text(viewModel.tr("kb.mouseMiddle")).tag(UInt16(2))
                            }
                            .labelsHidden()
                            .frame(maxWidth: 180)
                        case .mouseMove:
                            TextField(viewModel.tr("kb.moveX"), value: $newStepMoveX, formatter: NumberFormatter())
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                            TextField(viewModel.tr("kb.moveY"), value: $newStepMoveY, formatter: NumberFormatter())
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                        case .keyTap:
                            Button(recordingMacroKeyFor == macro.id
                                ? viewModel.tr("kb.pressAnyKey")
                                : viewModel.tr("kb.recordKey")) {
                                if recordingMacroKeyFor == macro.id {
                                    stopMacroKeyRecording()
                                } else {
                                    startMacroKeyRecording(for: macro.id)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(recordingMacroKeyFor == macro.id ? .orange : .secondary)
                        }

                        Spacer()

                        Button {
                            addStep(to: macro)
                        } label: {
                            Label(viewModel.tr("kb.addStep"), systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newStepKind == .text && newStepText.isEmpty)
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    @ViewBuilder
    private func stepEditor(_ step: MacroStep, macro: MacroDefinition) -> some View {
        switch step.kind {
        case .text:
            TextField(
                viewModel.tr("kb.macroText"),
                text: Binding(
                    get: { step.text },
                    set: { value in
                        viewModel.updateMacroStep(macroID: macro.id, stepID: step.id) { $0.text = value }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
        case .delayMs:
            Stepper(
                value: Binding(
                    get: { step.delayMs },
                    set: { value in
                        viewModel.updateMacroStep(macroID: macro.id, stepID: step.id) {
                            $0.delayMs = min(10000, max(1, value))
                        }
                    }
                ),
                in: 10...10000,
                step: 10
            ) {
                Text("\(step.delayMs) ms")
                    .monospacedDigit()
                    .frame(width: 80, alignment: .leading)
            }
        case .keyTap:
            Text(shortcutDisplay(step))
                .font(.callout.monospaced())
        case .mouseClick:
            Text(mouseButtonName(step.keyCode))
                .font(.callout)
        case .mouseMove:
            let parts = step.text.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            let x = parts.count == 2 ? parts[0] : 0
            let y = parts.count == 2 ? parts[1] : 0
            HStack(spacing: 6) {
                TextField(viewModel.tr("kb.moveX"), value: Binding(
                    get: { x },
                    set: { value in
                        viewModel.updateMacroStep(macroID: macro.id, stepID: step.id) {
                            $0.text = "\(value),\(y)"
                        }
                    }
                ), formatter: NumberFormatter())
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                TextField(viewModel.tr("kb.moveY"), value: Binding(
                    get: { y },
                    set: { value in
                        viewModel.updateMacroStep(macroID: macro.id, stepID: step.id) {
                            $0.text = "\(x),\(value)"
                        }
                    }
                ), formatter: NumberFormatter())
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
            }
        }
    }

    private func addStep(to macro: MacroDefinition) {
        switch newStepKind {
        case .text:
            let trimmed = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            viewModel.addMacroStep(macroID: macro.id, step: .text(newStepText))
            newStepText = ""
        case .delayMs:
            viewModel.addMacroStep(macroID: macro.id, step: .delayMs(newStepDelayMs))
        case .mouseClick:
            viewModel.addMacroStep(macroID: macro.id, step: .mouseClick(button: newStepButton))
        case .mouseMove:
            viewModel.addMacroStep(macroID: macro.id, step: .mouseMove(x: newStepMoveX, y: newStepMoveY))
        case .keyTap:
            if recordingMacroKeyFor == macro.id {
                stopMacroKeyRecording()
            } else {
                startMacroKeyRecording(for: macro.id)
            }
        }
    }

    private func startMacroKeyRecording(for macroID: UUID) {
        stopMacroKeyRecording()
        recordingMacroKeyFor = macroID
        macroKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            if event.keyCode == 53 { // Escape cancels
                stopMacroKeyRecording()
                return nil
            }
            let flags = macroEventFlags(from: event.modifierFlags)
            viewModel.addMacroStep(
                macroID: macroID,
                step: .keyTap(keyCode: event.keyCode, modifiers: flags.rawValue)
            )
            stopMacroKeyRecording()
            return nil
        }
    }

    private func stopMacroKeyRecording() {
        if let monitor = macroKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        macroKeyMonitor = nil
        recordingMacroKeyFor = nil
    }

    private func macroEventFlags(from modifiers: NSEvent.ModifierFlags) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    private func macroSummary(_ macro: MacroDefinition) -> String {
        guard !macro.steps.isEmpty else { return viewModel.tr("kb.macroStepEmpty") }
        return macro.steps.map { step in
            switch step.kind {
            case .text: return "\"\(step.text)\""
            case .keyTap: return shortcutDisplay(step)
            case .mouseClick: return mouseButtonName(step.keyCode)
            case .mouseMove: return "move \(step.text)"
            case .delayMs: return "\(step.delayMs) ms"
            }
        }.joined(separator: " → ")
    }

    private func stepIcon(_ kind: MacroStepKind) -> String {
        switch kind {
        case .text: return "text.cursor"
        case .keyTap: return "keyboard"
        case .mouseClick: return "computermouse"
        case .mouseMove: return "cursorarrow.motionlines"
        case .delayMs: return "timer"
        }
    }

    private func mouseButtonName(_ raw: UInt16) -> String {
        switch raw {
        case 0: return viewModel.tr("kb.mouseLeft")
        case 1: return viewModel.tr("kb.mouseRight")
        case 2: return viewModel.tr("kb.mouseMiddle")
        default: return viewModel.tr("kb.mouseButtonN", Int(raw))
        }
    }

    private func shortcutDisplay(_ step: MacroStep) -> String {
        var text = ""
        let flags = CGEventFlags(rawValue: step.modifiersRaw)
        if flags.contains(.maskControl) { text += "⌃" }
        if flags.contains(.maskAlternate) { text += "⌥" }
        if flags.contains(.maskShift) { text += "⇧" }
        if flags.contains(.maskCommand) { text += "⌘" }
        return text + KeyChatterFilter.keyName(for: step.keyCode)
    }
}
