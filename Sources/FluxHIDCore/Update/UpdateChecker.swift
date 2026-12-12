// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// GitHub-release update check (Phase 6 add-on).
///
/// Pure parsing/comparison lives here so it is unit-testable without
/// network: `parseLatestRelease(JSONData)` + `isNewer`. Networking and
/// installation are the app layer's job (`UpdateService` in the app target).
public enum UpdateChecker {
    public struct ReleaseInfo: Equatable, Sendable {
        /// Tag without leading `v`, e.g. `1.0.4`.
        public let version: String
        public let tagName: String
        public let isPrerelease: Bool
        public let htmlURL: String?
        /// ZIP asset (preferred for in-app install) if present.
        public let zipDownloadURL: String?
        public let zipSHA256: String?
        public let zipAssetName: String?

        public init(
            version: String,
            tagName: String,
            isPrerelease: Bool,
            htmlURL: String? = nil,
            zipDownloadURL: String? = nil,
            zipSHA256: String? = nil,
            zipAssetName: String? = nil
        ) {
            self.version = version
            self.tagName = tagName
            self.isPrerelease = isPrerelease
            self.htmlURL = htmlURL
            self.zipDownloadURL = zipDownloadURL
            self.zipSHA256 = zipSHA256
            self.zipAssetName = zipAssetName
        }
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

        var zipURL: String?
        var zipSHA: String?
        var zipName: String?
        if let assets = object["assets"] as? [[String: Any]] {
            for asset in assets {
                let name = asset["name"] as? String ?? ""
                if name.hasSuffix("-macOS-Universal.zip"), !name.hasSuffix(".sha256") {
                    zipName = name
                    zipURL = asset["browser_download_url"] as? String
                    if let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") {
                        zipSHA = String(digest.dropFirst("sha256:".count))
                    }
                }
            }
        }

        return ReleaseInfo(
            version: version,
            tagName: tag,
            isPrerelease: false,
            htmlURL: htmlURL,
            zipDownloadURL: zipURL,
            zipSHA256: zipSHA,
            zipAssetName: zipName
        )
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
    public static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }
}
