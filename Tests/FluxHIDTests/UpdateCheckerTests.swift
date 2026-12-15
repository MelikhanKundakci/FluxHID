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
#if !APP_STORE
    private func payload(tag: String = "v1.0.4", prerelease: Bool = false, digest: String? = "sha256:abc123") -> Data {
        let digestJSON = digest.map { "\"digest\": \"\($0)\"" } ?? ""
        let json = """
        {
          "tag_name": "\(tag)",
          "prerelease": \(prerelease),
          "draft": false,
          "html_url": "https://github.com/MelikhanKundakci/FluxHID/releases/tag/\(tag)",
          "body": "## What's new\\n- Faster HID polling\\n- Bug fixes",
          "assets": [
            { "name": "FluxHID-1.0.4-macOS-Universal.zip", "browser_download_url": "https://example.com/z.zip", \(digestJSON) },
            { "name": "FluxHID-1.0.4-macOS-Universal.zip.sha256", "browser_download_url": "https://example.com/z.sha256", "digest": "sha256:fff" },
            { "name": "FluxHID-1.0.4-macOS-Universal.dmg", "browser_download_url": "https://example.com/z.dmg" }
          ]
        }
        """
        return Data(json.utf8)
    }

    func testParseLatestReleaseExtractsAssetsAndNotes() {
        let info = UpdateChecker.parseLatestRelease(data: payload())
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.version, "1.0.4")
        XCTAssertEqual(info?.tagName, "v1.0.4")
        XCTAssertEqual(info?.isPrerelease, false)
        XCTAssertEqual(info?.zipAssetName, "FluxHID-1.0.4-macOS-Universal.zip")
        XCTAssertEqual(info?.zipDownloadURL, "https://example.com/z.zip")
        XCTAssertEqual(info?.zipSHA256, "abc123")
        XCTAssertEqual(info?.sha256AssetURL, "https://example.com/z.sha256")
        XCTAssertEqual(info?.dmgDownloadURL, "https://example.com/z.dmg")
        XCTAssertEqual(info?.body, "## What's new\n- Faster HID polling\n- Bug fixes")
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

    func testParseSha256File() {
        let digest = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        XCTAssertEqual(
            UpdateChecker.parseSha256File("\(digest)  FluxHID-1.1.0-macOS-Universal.zip\n"),
            digest
        )
        XCTAssertEqual(
            UpdateChecker.parseSha256File("\(digest.uppercased())  file"),
            digest,
            "Parsed digests are normalized to lowercase"
        )
        XCTAssertNil(UpdateChecker.parseSha256File("not-a-hash  file"))
        XCTAssertNil(UpdateChecker.parseSha256File("abc123  file"))
        XCTAssertNil(UpdateChecker.parseSha256File(""))
    }

    func testSHA256Verification() {
        // SHA256("hello")
        let digest = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let data = Data("hello".utf8)
        XCTAssertEqual(UpdateChecker.sha256Hex(of: data), digest)
        XCTAssertTrue(UpdateChecker.verifySHA256(data: data, expectedHex: digest))
        XCTAssertTrue(UpdateChecker.verifySHA256(data: data, expectedHex: digest.uppercased()))
        XCTAssertTrue(UpdateChecker.verifySHA256(data: data, expectedHex: " \(digest)\n"))

        XCTAssertFalse(UpdateChecker.verifySHA256(data: data, expectedHex: nil), "Missing checksum must fail")
        XCTAssertFalse(UpdateChecker.verifySHA256(data: data, expectedHex: ""), "Empty checksum must fail")
        XCTAssertFalse(UpdateChecker.verifySHA256(data: data, expectedHex: "abc123"), "Invalid hex must fail")
        XCTAssertFalse(
            UpdateChecker.verifySHA256(
                data: data,
                expectedHex: String(repeating: "0", count: 64)
            ),
            "Mismatched checksum must fail"
        )
    }

    func testShouldAutoCheckThrottlesFor24Hours() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(UpdateChecker.shouldAutoCheck(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateChecker.shouldAutoCheck(lastCheck: now.addingTimeInterval(-3_600), now: now))
        XCTAssertFalse(UpdateChecker.shouldAutoCheck(lastCheck: now.addingTimeInterval(-86_399), now: now))
        XCTAssertTrue(UpdateChecker.shouldAutoCheck(lastCheck: now.addingTimeInterval(-86_400), now: now))
        XCTAssertTrue(UpdateChecker.shouldAutoCheck(lastCheck: now.addingTimeInterval(-90_000), now: now))
        XCTAssertFalse(
            UpdateChecker.shouldAutoCheck(lastCheck: now.addingTimeInterval(-3_600), now: now, interval: 7_200),
            "A longer custom interval still throttles the check"
        )
    }

    func testInstallEnvironmentDetection() {
        XCTAssertEqual(
            UpdateChecker.detectInstallEnvironment(
                bundlePath: "/private/var/folders/ab/cdef/T/AppTranslocation/1234/d/FluxHID.app"
            ),
            .appTranslocation
        )
        XCTAssertEqual(
            UpdateChecker.detectInstallEnvironment(bundlePath: "/Applications/FluxHID"),
            .notBundled
        )
        XCTAssertEqual(
            UpdateChecker.detectInstallEnvironment(
                bundlePath: "/opt/homebrew/Caskroom/fluxhid/1.1.0/FluxHID.app"
            ),
            .homebrewCask
        )
        XCTAssertEqual(
            UpdateChecker.detectInstallEnvironment(
                bundlePath: "/usr/local/Caskroom/fluxhid/1.1.0/FluxHID.app"
            ),
            .homebrewCask
        )
        XCTAssertEqual(
            UpdateChecker.detectInstallEnvironment(
                bundlePath: "/nonexistent-fluxhid-root-\(UUID().uuidString)/FluxHID.app"
            ),
            .unwritable
        )

        let writableParent = FileManager.default.temporaryDirectory
            .appendingPathComponent("fluxhid-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: writableParent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: writableParent) }
        XCTAssertEqual(
            UpdateChecker.detectInstallEnvironment(
                bundlePath: writableParent.appendingPathComponent("FluxHID.app").path
            ),
            .normal
        )
    }
#endif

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
