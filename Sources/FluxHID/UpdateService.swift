// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CryptoKit
import FluxHIDCore
import Foundation

/// In-app update flow: check GitHub `releases/latest`, surface a hint,
/// and (on user action) download the ZIP, verify its SHA256, replace the
/// app bundle, and relaunch. No silent self-overwrite.
@MainActor
final class UpdateService: ObservableObject {
    @Published private(set) var availableUpdate: UpdateChecker.ReleaseInfo?
    @Published private(set) var isChecking = false
    @Published private(set) var isInstalling = false
    @Published private(set) var lastError: String?

    private var checkTask: Task<Void, Never>?

    /// Checks once (also called automatically at launch, throttled).
    func checkNow(reason: String = "manual") {
        guard !isChecking else { return }
        isChecking = true
        lastError = nil
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: UpdateChecker.latestURL())
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    self.lastError = "HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)"
                    return
                }
                guard let info = UpdateChecker.parseLatestRelease(data: data) else {
                    self.lastError = "update.parseFailed"
                    return
                }
                if UpdateChecker.isNewer(candidate: info.version, than: UpdateChecker.currentVersion) {
                    self.availableUpdate = info
                } else {
                    self.availableUpdate = nil
                }
            } catch is CancellationError {
                // superseded check — ignore
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    /// Downloads the release ZIP, verifies SHA256 (when the release
    /// provides a digest), swaps the app bundle, and relaunches.
    /// Throws localized keys via `lastError` on failure.
    func installAvailableUpdate() {
        guard let info = availableUpdate, !isInstalling else { return }
        guard let zipString = info.zipDownloadURL, let zipURL = URL(string: zipString) else {
            lastError = "update.noZipAsset"
            return
        }
        isInstalling = true
        lastError = nil
        Task { [weak self] in
            guard let self else { return }
            defer { self.isInstalling = false }
            do {
                let (downloaded, _) = try await URLSession.shared.download(from: zipURL)
                if let expected = info.zipSHA256, !expected.isEmpty {
                    let data = try Data(contentsOf: downloaded)
                    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard actual.lowercased() == expected.lowercased() else {
                        self.lastError = "update.checksumMismatch"
                        return
                    }
                }
                try self.replaceAppBundle(withZipAt: downloaded)
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    /// Opens the release page (fallback when install is unavailable).
    func openReleasePage() {
        guard let info = availableUpdate, let s = info.htmlURL, let url = URL(string: s) else { return }
        NSWorkspace.shared.open(url)
    }

    func dismiss() {
        availableUpdate = nil
    }

    // MARK: - Install (replace bundle + relaunch)

    private func replaceAppBundle(withZipAt zipURL: URL) throws {
        let fm = FileManager.default
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else {
            // Running via `swift run` (no bundle) — nothing to replace.
            throw UpdateInstallError.notBundled
        }

        let tmpDir = fm.temporaryDirectory.appendingPathComponent("fluxhid-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // Unzip (ditto handles the resource-fork-safe archive we ship).
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, tmpDir.path]
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else { throw UpdateInstallError.unzipFailed }

        let stagedApp = tmpDir.appendingPathComponent("FluxHID.app")
        guard fm.fileExists(atPath: stagedApp.path) else { throw UpdateInstallError.appNotFoundInZip }

        // Swap: move current aside, move new in, remove old.
        let parent = appURL.deletingLastPathComponent()
        let backup = parent.appendingPathComponent(".FluxHID.app.backup-\(UUID().uuidString)")
        try fm.moveItem(at: appURL, to: backup)
        do {
            try fm.moveItem(at: stagedApp, to: appURL)
        } catch {
            try? fm.moveItem(at: backup, to: appURL)
            throw error
        }
        try? fm.removeItem(at: backup)

        // Relaunch the new bundle.
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

enum UpdateInstallError: LocalizedError {
    case notBundled
    case unzipFailed
    case appNotFoundInZip

    var errorDescription: String? {
        switch self {
        case .notBundled: return "update.notBundled"
        case .unzipFailed: return "update.unzipFailed"
        case .appNotFoundInZip: return "update.appNotFound"
        }
    }
}
