// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import FluxHIDCore
import SwiftUI

struct AboutView: View {
    @ObservedObject var viewModel: AppViewModel

    private let repositoryURL = URL(string: "https://github.com/MelikhanKundakci/FluxHID")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard
                linksCard
#if !APP_STORE
                updatesCard
#endif
                creditsCard
            }
            .padding(24)
        }
        .navigationTitle(viewModel.tr("tab.about"))
    }

    private var headerCard: some View {
        FluxCard(title: viewModel.tr("tab.about"), symbol: "info.circle.fill") {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 6) {
                    Text("FluxHID")
                        .font(.title2.weight(.semibold))
                    Text(viewModel.tr("about.tagline"))
                        .foregroundStyle(.secondary)
                    Text("© 2026 Melikhan Kundakci")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Text(viewModel.tr("about.version"))
                            .foregroundStyle(.secondary)
                        Text(DiagnosticsFormatter.bundleAppVersion)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    }
                    .font(.callout)
                }
                Spacer()
            }

            Text(viewModel.tr("about.description"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var linksCard: some View {
        FluxCard(title: viewModel.tr("about.links"), symbol: "link") {
            HStack(spacing: 10) {
                linkButton(viewModel.tr("about.source"), systemImage: "chevron.left.forwardslash.chevron.right", url: repositoryURL)
                linkButton(viewModel.tr("about.releases"), systemImage: "shippingbox", url: repositoryURL.appendingPathComponent("releases"))
                linkButton(viewModel.tr("about.license"), systemImage: "doc.text", url: repositoryURL.appendingPathComponent("blob/main/LICENSE"))
                linkButton(viewModel.tr("about.notice"), systemImage: "doc.plaintext", url: repositoryURL.appendingPathComponent("blob/main/NOTICE"))
            }
        }
    }

#if !APP_STORE
    private var updatesCard: some View {
        FluxCard(title: viewModel.tr("update.checkNow"), symbol: "arrow.triangle.2.circlepath") {
            HStack {
                Text(viewModel.tr("update.currentVersion", viewModel.updateService.currentVersion))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                if viewModel.updateService.isChecking {
                    ProgressView()
                        .controlSize(.small)
                } else if let version = viewModel.availableUpdateVersion {
                    Button(viewModel.tr("update.available", version)) {
                        viewModel.updateService.isShowingUpdateSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button(viewModel.tr("update.checkNow")) {
                        viewModel.updateService.checkNow(reason: "manual")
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

            if let errorKey = viewModel.updateService.lastError {
                Text(viewModel.tr(errorKey))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
#endif

    private var creditsCard: some View {
        FluxCard(title: viewModel.tr("about.credits"), symbol: "heart.fill") {
            Text(viewModel.tr("about.creditsText"))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(viewModel.tr("about.licenseLine"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(viewModel.tr("about.disclaimer"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func linkButton(_ title: String, systemImage: String, url: URL) -> some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
