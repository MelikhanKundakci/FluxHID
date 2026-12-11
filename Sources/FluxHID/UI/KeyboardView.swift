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
}

struct KeyboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var subTab: KeyboardSubTab = .chatter
    @State private var selectedKeyboardID: String?
    @State private var selectedSleepMinutes: Int = 15
    @State private var remapFromKey: UInt16 = 57 // Caps Lock
    @State private var remapToKey: UInt16 = 53   // Escape
    @State private var capturingTarget: KeyCaptureTarget?
    @State private var keyCaptureMonitor: Any?
    @State private var newMacroName: String = ""
    @State private var newMacroText: String = ""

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
        }
    }

    private func startKeyCapture(for target: KeyCaptureTarget) {
        stopKeyCapture()
        capturingTarget = target
        keyCaptureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            let code = event.keyCode
            if target == .from {
                remapFromKey = code
            } else {
                remapToKey = code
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
                                get: { selectedSleepMinutes },
                                set: { mins in
                                    selectedSleepMinutes = mins
                                    viewModel.setSleepTimeout(minutes: mins, for: kb)
                                }
                            )) {
                                Text(viewModel.tr("kb.sleepOff")).tag(0)
                                Text(viewModel.tr("kb.sleepMin", 5)).tag(5)
                                Text(viewModel.tr("kb.sleepMin", 15)).tag(15)
                                Text(viewModel.tr("kb.sleepMin", 30)).tag(30)
                                Text(viewModel.tr("kb.sleepMin", 60)).tag(60)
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
                        HStack(spacing: 6) {
                            Picker("", selection: $remapFromKey) {
                                ForEach(keyCodeOptions(including: remapFromKey), id: \.code) { item in
                                    Text(item.name).tag(item.code)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                if capturingTarget == .from {
                                    stopKeyCapture()
                                } else {
                                    startKeyCapture(for: .from)
                                }
                            } label: {
                                if capturingTarget == .from {
                                    Text(viewModel.tr("kb.pressAnyKey"))
                                } else {
                                    Image(systemName: "record.circle")
                                }
                            }
                            .help(viewModel.tr("kb.recordKey"))
                            .buttonStyle(.bordered)
                            .tint(capturingTarget == .from ? .orange : .secondary)
                            .controlSize(.small)
                        }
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
        }
    }

    // MARK: - Sub-Tab 3: Macro Studio

    private var macroStudioTab: some View {
        FluxCard(title: viewModel.tr("kb.macroSection"), symbol: "command.square.fill") {
            Text(viewModel.tr("kb.macroRunHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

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

            if !viewModel.settings.macros.isEmpty {
                VStack(spacing: 8) {
                    ForEach(viewModel.settings.macros) { macro in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(macro.name)
                                    .font(.headline)
                                Text(macro.steps.map { step in
                                    switch step.kind {
                                    case .text: return "\"\(step.text)\""
                                    case .keyTap: return KeyChatterFilter.keyName(for: step.keyCode)
                                    case .delayMs: return "\(step.delayMs)ms"
                                    }
                                }.joined(separator: " → "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(viewModel.tr("kb.testMacro")) {
                                viewModel.testRunMacro(macro)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                viewModel.deleteMacro(id: macro.id)
                            } label: {
                                Label(viewModel.tr("kb.delete"), systemImage: "trash")
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }
}
