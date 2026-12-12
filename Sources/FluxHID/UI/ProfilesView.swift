// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import FluxHIDCore
import SwiftUI

struct ProfilesView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var newProfileName: String = ""

    private var runningAppBundles: [(name: String, bundleID: String)] {
        NSWorkspace.shared.runningApplications
            .compactMap { app -> (String, String)? in
                guard app.activationPolicy == .regular,
                      let bundleID = app.bundleIdentifier,
                      let name = app.localizedName else { return nil }
                return (name, bundleID)
            }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                FluxCard(title: viewModel.tr("profiles.title"), symbol: "person.crop.rectangle.stack.fill") {
                    Toggle(viewModel.tr("profiles.autoSwitch"), isOn: $viewModel.settings.autoSwitchProfiles)

                    HStack(spacing: 10) {
                        TextField(viewModel.tr("profiles.name"), text: $newProfileName)
                            .textFieldStyle(.roundedBorder)
                        Button(viewModel.tr("profiles.newProfile")) {
                            viewModel.createProfile(name: newProfileName)
                            newProfileName = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newProfileName.trimmingCharacters(in: .whitespaces).isEmpty)

                        Button(viewModel.tr("profiles.importJSON")) {
                            viewModel.importProfileJSON()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                ForEach(viewModel.settings.profiles) { profile in
                    profileCard(profile)
                }
            }
            .padding(24)
        }
        .navigationTitle(viewModel.tr("tab.profiles"))
    }

    private func profileCard(_ profile: DeviceProfile) -> some View {
        let isActive = profile.id == viewModel.settings.activeProfileID

        return FluxCard(
            title: profile.name,
            symbol: isActive ? "checkmark.seal.fill" : "slider.horizontal.3",
            accent: isActive ? .green : .cyan,
            headerAccessory: {
                if isActive {
                    Text(viewModel.tr("profiles.activeBadge"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(.green)
                } else {
                    Button(viewModel.tr("profiles.activate")) {
                        viewModel.activateProfile(profile)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        ) {
            HStack {
                Text(viewModel.tr("profiles.name"))
                    .frame(width: 140, alignment: .leading)
                    .foregroundStyle(.secondary)
                TextField(viewModel.tr("profiles.name"), text: Binding(
                    get: { profile.name },
                    set: { newName in
                        viewModel.updateProfile(id: profile.id) { $0.name = newName }
                    }
                ))
                .textFieldStyle(.roundedBorder)
            }

            HStack {
                Text(viewModel.tr("profiles.linkedApp"))
                    .frame(width: 140, alignment: .leading)
                    .foregroundStyle(.secondary)
                TextField("com.example.app", text: Binding(
                    get: { profile.linkedAppBundleID ?? "" },
                    set: { val in
                        viewModel.updateProfile(id: profile.id) { $0.linkedAppBundleID = val.isEmpty ? nil : val }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())

                Menu(viewModel.tr("profiles.pickRunningApp")) {
                    Button(viewModel.tr("profiles.none")) {
                        viewModel.updateProfile(id: profile.id) { $0.linkedAppBundleID = nil }
                    }
                    Divider()
                    ForEach(runningAppBundles, id: \.bundleID) { app in
                        Button("\(app.name) (\(app.bundleID))") {
                            viewModel.updateProfile(id: profile.id) { $0.linkedAppBundleID = app.bundleID }
                        }
                    }
                }
                .controlSize(.small)
            }

            HStack {
                Button(viewModel.tr("profiles.duplicate")) {
                    viewModel.duplicateProfile(profile)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(viewModel.tr("profiles.exportJSON")) {
                    viewModel.exportProfileJSON(profile)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if viewModel.settings.profiles.count > 1 {
                    Button {
                        viewModel.deleteProfile(id: profile.id)
                    } label: {
                        Label(viewModel.tr("kb.delete"), systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }
            }
        }
    }
}
