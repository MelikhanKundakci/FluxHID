// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !APP_STORE

import AppKit
import FluxHIDCore
import Foundation

/// In-app update flow: check GitHub `releases/latest` (throttled, ETag
/// aware), surface a hint, and (on user action) download the ZIP, enforce a
/// SHA256 checksum, replace the app bundle, and relaunch. No silent
/// self-overwrite.
///
/// The whole updater is compiled out of App Store builds via
/// `-Xswiftc -DAPP_STORE` (see `scripts/build-app.sh`, `APP_STORE=1`).
@MainActor
final class UpdateService: ObservableObject {
    @Published private(set) var availableUpdate: UpdateChecker.ReleaseInfo?
    @Published private(set) var isChecking = false
    @Published private(set) var isInstalling = false
    @Published private(set) var lastError: String?
    @Published private(set) var downloadProgress: Double?
    @Published private(set) var upToDate = false
    @Published private(set) var autoCheckEnabled: Bool
    @Published private(set) var installEnvironment: UpdateChecker.InstallEnvironment
    @Published var isShowingUpdateSheet = false

    /// Homebrew command used when a Caskroom install is detected.
    static let homebrewCommand = "brew upgrade --cask melikhankundakci/tap/fluxhid"

    private let defaults: UserDefaults
    private let session: URLSession
    private var checkTask: Task<Void, Never>?

    private enum Keys {
        static let etag = "updaterETag"
        static let lastCheck = "updaterLastCheckTimestamp"
        static let autoCheck = "updaterAutoCheckEnabled"
    }

    private enum ChecksumResolution {
        case valid(String)
        case missing
        case mismatch
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: configuration)
        let storedAutoCheck = defaults.object(forKey: Keys.autoCheck) as? Bool ?? true
        self.autoCheckEnabled = storedAutoCheck
        defaults.set(storedAutoCheck, forKey: Keys.autoCheck)
        self.installEnvironment = UpdateChecker.detectInstallEnvironment(
            bundlePath: Bundle.main.bundlePath,
            bundleURL: Bundle.main.bundleURL
        )
    }

    // MARK: - Public state

    var currentVersion: String { UpdateChecker.currentVersion }

    var isHomebrewManaged: Bool { installEnvironment == .homebrewCask }

    var homebrewCommand: String { Self.homebrewCommand }

    var fallbackHintKey: String {
        switch installEnvironment {
        case .appTranslocation: return "update.hint.translocation"
        case .notBundled: return "update.hint.notBundled"
        case .unwritable: return "update.hint.unwritable"
        case .homebrewCask: return "update.hint.homebrew"
        case .normal: return ""
        }
    }

    func setAutoCheckEnabled(_ enabled: Bool) {
        autoCheckEnabled = enabled
        defaults.set(enabled, forKey: Keys.autoCheck)
    }

    /// Silent check at launch: only when auto-check is enabled and the
    /// 24 h interval elapsed. Offline/API errors are swallowed.
    func checkOnLaunchIfDue(now: Date = Date()) {
        guard autoCheckEnabled else { return }
        let lastCheck = defaults.object(forKey: Keys.lastCheck) as? Date
        guard UpdateChecker.shouldAutoCheck(lastCheck: lastCheck, now: now) else { return }
        performCheck(silent: true)
    }

    /// Explicit (manual) check: surfaces a calm error/up-to-date state.
    func checkNow(reason: String = "manual") {
        performCheck(silent: false)
    }

    // MARK: - Checking

    private func performCheck(silent: Bool) {
        guard !isChecking else { return }
        isChecking = true
        if !silent {
            lastError = nil
            upToDate = false
        }
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }
            do {
                let (data, response) = try await self.session.data(for: self.makeRequest())
                guard let http = response as? HTTPURLResponse else { return }
                if http.statusCode == 304 {
                    self.defaults.set(Date(), forKey: Keys.lastCheck)
                    if !silent { self.upToDate = true }
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    if !silent { self.lastError = "update.httpError" }
                    return
                }
                if let etag = http.value(forHTTPHeaderField: "ETag") {
                    self.defaults.set(etag, forKey: Keys.etag)
                }
                self.defaults.set(Date(), forKey: Keys.lastCheck)
                guard let info = UpdateChecker.parseLatestRelease(data: data) else {
                    if !silent { self.lastError = "update.parseFailed" }
                    return
                }
                if UpdateChecker.isNewer(candidate: info.version, than: UpdateChecker.currentVersion) {
                    self.availableUpdate = info
                    self.upToDate = false
                } else {
                    self.availableUpdate = nil
                    if !silent { self.upToDate = true }
                }
            } catch is CancellationError {
                // superseded check — ignore
            } catch {
                if !silent { self.lastError = "update.offline" }
            }
        }
    }

    private func makeRequest() -> URLRequest {
        var request = URLRequest(url: UpdateChecker.latestURL())
        request.timeoutInterval = 5
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("FluxHID/\(UpdateChecker.currentVersion)", forHTTPHeaderField: "User-Agent")
        if let etag = defaults.string(forKey: Keys.etag), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        return request
    }

    // MARK: - Installing

    /// Downloads the release ZIP, verifies SHA256 (mandatory), swaps the app
    /// bundle, and relaunches. Throws localized keys via `lastError` on
    /// failure. Refuses to install when the environment cannot be safely
    /// replaced and guides the user instead.
    func installAvailableUpdate() {
        guard let info = availableUpdate, !isInstalling else { return }
        installEnvironment = UpdateChecker.detectInstallEnvironment(
            bundlePath: Bundle.main.bundlePath,
            bundleURL: Bundle.main.bundleURL
        )

        switch installEnvironment {
        case .appTranslocation, .notBundled, .unwritable:
            if let dmg = info.dmgDownloadURL, let url = URL(string: dmg) {
                NSWorkspace.shared.open(url)
            } else {
                openReleasePage()
            }
            lastError = "update.hint.\(installEnvironmentKey)"
            return
        case .homebrewCask:
            isShowingUpdateSheet = true
            return
        case .normal:
            break
        }

        guard let zipString = info.zipDownloadURL, let zipURL = URL(string: zipString) else {
            lastError = "update.noZipAsset"
            return
        }

        isInstalling = true
        lastError = nil
        downloadProgress = 0
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isInstalling = false
                self.downloadProgress = nil
            }
            do {
                let observer = DownloadProgressObserver { [weak self] fraction in
                    Task { @MainActor in self?.downloadProgress = min(max(fraction, 0), 1) }
                }
                let (downloaded, _) = try await self.session.download(from: zipURL, delegate: observer)
                defer { try? FileManager.default.removeItem(at: downloaded) }

                let data = try Data(contentsOf: downloaded)

                switch await self.resolveExpectedChecksum(info: info) {
                case .valid(let expected):
                    guard UpdateChecker.verifySHA256(data: data, expectedHex: expected) else {
                        try? FileManager.default.removeItem(at: downloaded)
                        self.lastError = "update.checksumMismatch"
                        return
                    }
                case .missing:
                    try? FileManager.default.removeItem(at: downloaded)
                    self.lastError = "update.missingChecksum"
                    return
                case .mismatch:
                    try? FileManager.default.removeItem(at: downloaded)
                    self.lastError = "update.checksumMismatch"
                    return
                }

                try self.stageAndRelaunch(zipURL: downloaded)
            } catch is CancellationError {
                // ignore
            } catch let error as UpdateInstallError {
                self.lastError = error.errorDescription
            } catch {
                self.lastError = "update.installFailed"
            }
        }
    }

    private var installEnvironmentKey: String {
        switch installEnvironment {
        case .appTranslocation: return "translocation"
        case .notBundled: return "notBundled"
        case .unwritable: return "unwritable"
        case .homebrewCask: return "homebrew"
        case .normal: return ""
        }
    }

    /// Resolves the expected checksum, preferring the API `digest` but
    /// cross-checking the published `.zip.sha256` asset when both exist.
    private func resolveExpectedChecksum(info: UpdateChecker.ReleaseInfo) async -> ChecksumResolution {
        var expected = info.zipSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if let shaString = info.sha256AssetURL, let shaURL = URL(string: shaString) {
            if let (data, response) = try? await session.data(from: shaURL),
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let text = String(data: data, encoding: .utf8),
               let parsed = UpdateChecker.parseSha256File(text) {
                if let current = expected, !current.isEmpty, current != parsed {
                    return .mismatch
                }
                expected = parsed
            }
        }

        guard let expected, !expected.isEmpty else { return .missing }
        return .valid(expected)
    }

    /// Opens the release page (fallback when install is unavailable).
    func openReleasePage() {
        guard let info = availableUpdate, let s = info.htmlURL, let url = URL(string: s) else { return }
        NSWorkspace.shared.open(url)
    }

    func copyHomebrewCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(homebrewCommand, forType: .string)
    }

    func runHomebrewCommandInTerminal() {
        let command = homebrewCommand
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "tell application \"Terminal\" to do script \"\(escaped)\"\ntell application \"Terminal\" to activate"
        NSAppleScript(source: source)?.executeAndReturnError(nil)
    }

    func dismiss() {
        availableUpdate = nil
        upToDate = false
        isShowingUpdateSheet = false
    }

    // MARK: - Bundle swap + relaunch

    private func stageAndRelaunch(zipURL: URL) throws {
        let fileManager = FileManager.default
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else { throw UpdateInstallError.notBundled }

        let stagingRoot = fileManager.temporaryDirectory
            .appendingPathComponent("fluxhid-update-\(UUID().uuidString)", isDirectory: true)
        let extractDir = stagingRoot.appendingPathComponent("extract", isDirectory: true)
        try fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipURL.path, extractDir.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw UpdateInstallError.unzipFailed }

        let stagedApp = extractDir.appendingPathComponent("FluxHID.app")
        guard fileManager.fileExists(atPath: stagedApp.path) else { throw UpdateInstallError.appNotFoundInZip }

        let backup = appURL.appendingPathExtension("backup-\(UUID().uuidString)")
        let scriptURL = stagingRoot.appendingPathComponent("swap.sh")
        let script = """
        #!/bin/sh
        set -e
        PID=\(ProcessInfo.processInfo.processIdentifier)
        TARGET_APP=\(shellQuote(appURL.path))
        STAGED_APP=\(shellQuote(stagedApp.path))
        BACKUP=\(shellQuote(backup.path))
        STAGING=\(shellQuote(stagingRoot.path))

        while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done

        /bin/mv "$TARGET_APP" "$BACKUP"
        if /bin/mv "$STAGED_APP" "$TARGET_APP"; then
            /bin/rm -rf "$BACKUP"
            /bin/rm -rf "$STAGING"
            /usr/bin/open -n "$TARGET_APP"
        else
            /bin/mv "$BACKUP" "$TARGET_APP"
            exit 1
        fi
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [scriptURL.path]
        try helper.run()

        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private final class DownloadProgressObserver: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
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

#endif
