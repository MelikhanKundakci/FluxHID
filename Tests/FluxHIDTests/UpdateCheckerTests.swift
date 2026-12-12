// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import Foundation
import XCTest

final class UpdateCheckerTests: XCTestCase {
    private func payload(tag: String = "v1.0.4", prerelease: Bool = false, digest: String? = "sha256:abc123") -> Data {
        let digestJSON = digest.map { "\"digest\": \"\($0)\"" } ?? ""
        let json = """
        {
          "tag_name": "\(tag)",
          "prerelease": \(prerelease),
          "draft": false,
          "html_url": "https://github.com/MelikhanKundakci/FluxHID/releases/tag/\(tag)",
          "assets": [
            { "name": "FluxHID-1.0.4-macOS-Universal.zip", "browser_download_url": "https://example.com/z.zip", \(digestJSON) },
            { "name": "FluxHID-1.0.4-macOS-Universal.zip.sha256", "browser_download_url": "https://example.com/z.sha256", "digest": "sha256:fff" },
            { "name": "FluxHID-1.0.4-macOS-Universal.dmg", "browser_download_url": "https://example.com/z.dmg" }
          ]
        }
        """
        return Data(json.utf8)
    }

    func testParseLatestReleaseExtractsZipAndDigest() {
        let info = UpdateChecker.parseLatestRelease(data: payload())
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.version, "1.0.4")
        XCTAssertEqual(info?.tagName, "v1.0.4")
        XCTAssertEqual(info?.isPrerelease, false)
        XCTAssertEqual(info?.zipAssetName, "FluxHID-1.0.4-macOS-Universal.zip")
        XCTAssertEqual(info?.zipDownloadURL, "https://example.com/z.zip")
        XCTAssertEqual(info?.zipSHA256, "abc123")
    }

    func testParseRejectsPrereleaseAndMalformed() {
        XCTAssertNil(UpdateChecker.parseLatestRelease(data: payload(prerelease: true)))
        XCTAssertNil(UpdateChecker.parseLatestRelease(data: Data("not json".utf8)))
        XCTAssertNil(UpdateChecker.parseLatestRelease(data: Data("{}".utf8)))
    }

    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer(candidate: "1.0.4", than: "1.0.3"))
        XCTAssertTrue(UpdateChecker.isNewer(candidate: "1.1.0", than: "1.0.9"))
        XCTAssertTrue(UpdateChecker.isNewer(candidate: "2.0.0", than: "1.9.9"))
        XCTAssertFalse(UpdateChecker.isNewer(candidate: "1.0.3", than: "1.0.3"))
        XCTAssertFalse(UpdateChecker.isNewer(candidate: "1.0.2", than: "1.0.3"))
        XCTAssertEqual(UpdateChecker.compare("1.0.3", "1.0.3"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compare("1.0", "1.0.0"), .orderedSame)
    }

    func testCorsairBluetoothCandidatePredicate() {
        // Discovery predicate mirrors handleDeviceMatched's best-effort gate:
        // Corsair VID + Bragi page => probe directly (battery/DPI may work),
        // everything else stays passive.
        func isCandidate(vid: UInt16, page: UInt32) -> Bool {
            vid == corsairVendorID && page == bragiUsagePage
        }
        XCTAssertTrue(isCandidate(vid: corsairVendorID, page: bragiUsagePage))
        XCTAssertFalse(isCandidate(vid: 0x046D, page: bragiUsagePage))
        XCTAssertFalse(isCandidate(vid: corsairVendorID, page: 0x01))
    }
}
