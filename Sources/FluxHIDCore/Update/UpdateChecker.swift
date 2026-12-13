// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !APP_STORE

import CryptoKit
import Foundation

/// GitHub-release update check (Phase 6 add-on).
///
/// Pure parsing/comparison lives here so it is unit-testable without
/// network: `parseLatestRelease(JSONData)` + `isNewer`. Networking and
/// installation are the app layer's job (`UpdateService` in the app target).
///
/// The whole updater is compiled out of App Store builds via
/// `-Xswiftc -DAPP_STORE` (see `scripts/build-app.sh`, `APP_STORE=1`).
public enum UpdateChecker {
    public struct ReleaseInfo: Equatable, Sendable {
        /// Tag without leading `v`, e.g. `1.0.4`.
        public let version: String
        public let tagName: String
        public let isPrerelease: Bool
        public let htmlURL: String?
        /// Release notes (GitHub release `body`).
        public let body: String?
        /// ZIP asset (preferred for in-app install) if present.
        public let zipDownloadURL: String?
        public let zipSHA256: String?
        public let zipAssetName: String?
        /// URL of the published `…-macOS-Universal.zip.sha256` asset.
        public let sha256AssetURL: String?
        /// DMG asset (fallback when in-place install is not possible).
        public let dmgDownloadURL: String?

        public init(
            version: String,
            tagName: String,
            isPrerelease: Bool,
            htmlURL: String? = nil,
            body: String? = nil,
            zipDownloadURL: String? = nil,
            zipSHA256: String? = nil,
            zipAssetName: String? = nil,
            sha256AssetURL: String? = nil,
            dmgDownloadURL: String? = nil
        ) {
            self.version = version
            self.tagName = tagName
            self.isPrerelease = isPrerelease
            self.htmlURL = htmlURL
            self.body = body
            self.zipDownloadURL = zipDownloadURL
            self.zipSHA256 = zipSHA256
            self.zipAssetName = zipAssetName
            self.sha256AssetURL = sha256AssetURL
            self.dmgDownloadURL = dmgDownloadURL
        }
    }

    /// Where the running bundle lives, which determines whether FluxHID may
    /// replace itself in place or must hand off to Homebrew / the browser.
    public enum InstallEnvironment: Equatable, Sendable {
        /// A normal, writable `.app` outside any package manager.
        case normal
        /// macOS App Translocation (read-only randomized mount).
        case appTranslocation
        /// Not running from a `.app` bundle (e.g. `swift run`).
        case notBundled
        /// The parent directory is not writable.
        case unwritable
        /// Installed through Homebrew (Caskroom) — defer to `brew upgrade`.
        case homebrewCask
    }

    /// GitHub `GET /repos/{owner}/{repo}/releases/latest` endpoint.
    public static func latestURL(owner: String = "MelikhanKundakci", repo: String = "FluxHID") -> URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!
    }

    /// Parses a GitHub latest-release JSON payload. Returns nil for
    /// prereleases/drafts or malformed payloads (the `latest` endpoint
    /// already excludes prereleases, this is belt-and-braces).
    public static func parseLatestRelease(data: Data) -> ReleaseInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let tag = object["tag_name"] as? String, !tag.isEmpty else { return nil }
        let isPrerelease = (object["prerelease"] as? Bool) ?? false
        let isDraft = (object["draft"] as? Bool) ?? false
        guard !isPrerelease, !isDraft else { return nil }

        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let htmlURL = object["html_url"] as? String
        let body = object["body"] as? String

        var zipURL: String?
        var zipSHA: String?
        var zipName: String?
        var sha256URL: String?
        var dmgURL: String?
        if let assets = object["assets"] as? [[String: Any]] {
            for asset in assets {
                let name = asset["name"] as? String ?? ""
                let download = asset["browser_download_url"] as? String
                if name.hasSuffix("-macOS-Universal.zip.sha256") {
                    sha256URL = download
                } else if name.hasSuffix("-macOS-Universal.zip") {
                    zipName = name
                    zipURL = download
                    if let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") {
                        zipSHA = String(digest.dropFirst("sha256:".count))
                    }
                } else if name.hasSuffix("-macOS-Universal.dmg") {
                    dmgURL = download
                }
            }
        }

        return ReleaseInfo(
            version: version,
            tagName: tag,
            isPrerelease: false,
            htmlURL: htmlURL,
            body: body,
            zipDownloadURL: zipURL,
            zipSHA256: zipSHA,
            zipAssetName: zipName,
            sha256AssetURL: sha256URL,
            dmgDownloadURL: dmgURL
        )
    }

    /// Extracts a 64-character hex SHA256 digest from a `shasum -a 256`
    /// style file (`<hex>  <filename>`). Returns nil when the first
    /// whitespace-separated token is not a 64-char hex digest.
    public static func parseSha256File(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }).first else {
            return nil
        }
        let hex = String(first).lowercased()
        guard hex.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            return nil
        }
        return hex
    }

    /// Lowercase hex SHA256 of `data`.
    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Strict SHA256 verification. Returns `false` when `expectedHex` is
    /// nil, empty, not a 64-char hex digest, or does not match `data`.
    public static func verifySHA256(data: Data, expectedHex: String?) -> Bool {
        guard let expected = expectedHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              expected.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            return false
        }
        return sha256Hex(of: data) == expected
    }

    /// Whether an automatic check is due (default: once per 24 hours).
    public static func shouldAutoCheck(lastCheck: Date?, now: Date, interval: TimeInterval = 86_400) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }

    /// Classifies the running bundle so the installer knows whether it may
    /// replace itself, must defer to Homebrew, or should open the browser.
    public static func detectInstallEnvironment(
        bundlePath: String,
        bundleURL: URL? = nil,
        fileManager: FileManager = .default,
        caskroomPaths: [String] = ["/opt/homebrew/Caskroom/fluxhid", "/usr/local/Caskroom/fluxhid"]
    ) -> InstallEnvironment {
        let path = bundleURL?.resolvingSymlinksInPath().path ?? bundlePath
        if path.contains("/AppTranslocation/") || path.hasPrefix("/private/var/folders/") {
            return .appTranslocation
        }
        guard path.hasSuffix(".app") else { return .notBundled }
        if caskroomPaths.contains(where: { path.hasPrefix($0) }) {
            return .homebrewCask
        }
        let parent = (path as NSString).deletingLastPathComponent
        if parent.isEmpty || !fileManager.isWritableFile(atPath: parent) {
            return .unwritable
        }
        return .normal
    }

    /// Semantic-version comparison for `X.Y.Z` (optional `-suffix` ignored
    /// for ordering beyond equality). Returns true iff `candidate > current`.
    public static func isNewer(candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }

    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = parseVersion(a)
        let pb = parseVersion(b)
        for i in 0..<max(pa.count, pb.count) {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb {
                return va < vb ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }

    static func parseVersion(_ s: String) -> [Int] {
        let core = s.split(separator: "-").first.map(String.init) ?? s
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// Current app version from the bundle (`CFBundleShortVersionString`).
    /// Falls back to the release this source tree targets when unbundled
    /// (e.g. `swift run`).
    public static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
    }
}

#endif
