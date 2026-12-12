// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import SwiftUI

enum MouseActionCategory: String, CaseIterable, Identifiable {
    case custom
    case navigation
    case system
    case media
    case windows
    case editing
    case fluxhid

    var id: String { rawValue }

    func title(_ language: AppLanguage) -> String {
        L10n.tr("mouseCategory.\(rawValue)", lang: language)
    }

    func contains(_ action: MouseButtonAction) -> Bool {
        switch self {
        case .custom:
            return action == .customShortcut || action == .openTarget
        case .navigation:
            return [.passthrough, .nativeSwipeBack, .nativeSwipeForward, .browserBack, .browserForward,
                    .missionControl, .appExpose, .spaceLeft, .spaceRight, .showDesktop, .launchpad, .switchWindow].contains(action)
        case .system:
            return [.spotlight, .screenshotArea, .screenshotFull, .screenshotOptions, .lockScreen].contains(action)
        case .media:
            return [.playPause, .mute, .volumeUp, .volumeDown, .nextTrack, .previousTrack,
                    .brightnessUp, .brightnessDown].contains(action)
        case .windows:
            return [.closeWindow, .quitApp, .fullscreen, .newTab, .reopenTab].contains(action)
        case .editing:
            return [.copy, .paste, .cut, .selectAll, .undo, .redo].contains(action)
        case .fluxhid:
            return [.sniperDPI, .dpiUp, .dpiDown, .dpiCycle, .nextProfile, .previousProfile].contains(action)
        }
    }
}

struct MouseActionPicker: View {
    @Binding var binding: MouseButtonBinding
    let language: AppLanguage
    let macros: [MacroDefinition]

    @State private var isPresented = false
    @State private var search = ""

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(currentTitle)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 260)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                TextField(
                    L10n.tr("mouse.searchActions", lang: language),
                    text: $search
                )
                .textFieldStyle(.roundedBorder)

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(MouseActionCategory.allCases) { category in
                            let actions = filteredActions.filter { category.contains($0) }
                            if !actions.isEmpty {
                                Text(category.title(language))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(actions) { action in
                                    actionRow(action)
                                }
                            }
                        }

                        if !filteredMacros.isEmpty {
                            Text("Macros")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(filteredMacros) { macro in
                                Button {
                                    binding = MouseButtonBinding(action: .passthrough, macroID: macro.id)
                                    isPresented = false
                                } label: {
                                    HStack {
                                        Text(macro.name)
                                        Spacer()
                                        if binding.macroID == macro.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(10)
            .frame(width: 320, height: 420)
        }
    }

    private var currentTitle: String {
        if let macroID = binding.macroID,
           let macro = macros.first(where: { $0.id == macroID }) {
            return "Macro: \(macro.name)"
        }
        return binding.action.displayName(in: language)
    }

    private var filteredActions: [MouseButtonAction] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return MouseButtonAction.allCases }
        return MouseButtonAction.allCases.filter {
            $0.displayName(in: language).localizedCaseInsensitiveContains(query)
                || $0.rawValue.localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredMacros: [MacroDefinition] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return macros }
        return macros.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private func actionRow(_ action: MouseButtonAction) -> some View {
        Button {
            var updated = binding
            updated.action = action
            updated.macroID = nil
            if action != .customShortcut { updated.shortcut = nil }
            if action != .openTarget { updated.openTarget = nil }
            binding = updated
            isPresented = false
        } label: {
            HStack {
                Text(action.displayName(in: language))
                Spacer()
                if binding.macroID == nil && binding.action == action {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.cyan)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}
