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
            }
        }
    }

    private var creditsCard: some View {
        FluxCard(title: viewModel.tr("about.credits"), symbol: "heart.fill") {
            Text(viewModel.tr("about.creditsText"))
                .font(.callout)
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
