// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !APP_STORE

import FluxHIDCore
import SwiftUI

/// Native update sheet: version, release notes, download progress,
/// Update Now / Later, and a Homebrew Cask option when detected.
struct UpdateSheetView: View {
    @ObservedObject var viewModel: AppViewModel

    private var service: UpdateService { viewModel.updateService }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if let info = service.availableUpdate {
                releaseNotes(info)
            } else if service.isChecking {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(viewModel.tr("update.checking"))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(viewModel.tr("update.upToDate"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if service.isInstalling {
                VStack(alignment: .leading, spacing: 6) {
                    Text(viewModel.tr("update.downloadProgress"))
                        .font(.callout)
                    ProgressView(value: service.downloadProgress ?? 0)
                    Text("\(Int((service.downloadProgress ?? 0) * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let errorKey = service.lastError {
                Text(viewModel.tr(errorKey))
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if service.isHomebrewManaged {
                homebrewSection
            }

            footer
        }
        .padding(24)
        .frame(width: 480)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 4) {
                Text(titleText)
                    .font(.title3.weight(.semibold))
                Text(viewModel.tr("update.currentVersion", service.currentVersion))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var titleText: String {
        if let info = service.availableUpdate {
            return viewModel.tr("update.available", info.version)
        }
        return viewModel.tr("update.checkNow")
    }

    private func releaseNotes(_ info: UpdateChecker.ReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(viewModel.tr("update.releaseNotes"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                Text(releaseNotesText(info))
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 220)
        }
    }

    private func releaseNotesText(_ info: UpdateChecker.ReleaseInfo) -> String {
        if let body = info.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            return body
        }
        return viewModel.tr("update.noReleaseNotes")
    }

    private var homebrewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(viewModel.tr("update.homebrew"), systemImage: "shippingbox")
                .font(.callout.weight(.medium))
            Text(service.homebrewCommand)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                Button(viewModel.tr("update.copyCommand")) {
                    service.copyHomebrewCommand()
                }
                .controlSize(.small)
                Button(viewModel.tr("update.openTerminal")) {
                    service.runHomebrewCommandInTerminal()
                }
                .controlSize(.small)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            Button(viewModel.tr("update.dismiss")) {
                service.dismiss()
            }
            .keyboardShortcut(.cancelAction)

            if let url = service.availableUpdate?.htmlURL, let link = URL(string: url) {
                Button(viewModel.tr("update.openPage")) {
                    NSWorkspace.shared.open(link)
                }
            }

            if service.availableUpdate != nil, !service.isHomebrewManaged {
                Button(viewModel.tr("update.install")) {
                    service.installAvailableUpdate()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(service.isInstalling)
            }
        }
    }
}

#endif
