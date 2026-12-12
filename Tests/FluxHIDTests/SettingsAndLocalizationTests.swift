// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import XCTest

final class SettingsAndLocalizationTests: XCTestCase {
    func testSettingsSaveAndLoadRoundTripWithProfilesAndMacros() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: fileURL)

        let macro = MacroDefinition(name: "GG", steps: [.text("gg"), .delayMs(20), .keyTap(keyCode: 36)])
        var profile = DeviceProfile(name: "FPS")
        profile.linkedAppBundleID = "com.valvesoftware.steam"
        profile.sniperDPI = 450
        profile.sideButtonBack = MouseButtonBinding(action: .passthrough, macroID: macro.id)
        profile.rgb = RGBConfig(effect: .rainbowWave, primaryColorHex: "#FF00AA", brightnessPercent: 75, speed: 1.4)

        let settings = AppSettings(
            language: .english,
            profiles: [profile],
            activeProfileID: profile.id,
            autoSwitchProfiles: true,
            macros: [macro],
            lowBatteryAlertsEnabled: true,
            lowBatteryAlertThreshold: 20,
            launchAtLogin: false,
            pollIntervalSeconds: 25
        )

        try store.save(settings)
        let loaded = store.load()
        XCTAssertEqual(loaded, settings)

        // Also test single-profile export/import JSON round-trip
        let exported = try SettingsStore.encodeProfile(profile)
        let imported = try SettingsStore.decodeProfile(from: exported)
        XCTAssertEqual(imported, profile)
    }

    func testLanguageSystemResolutionDefaultsToEnglishExceptGerman() {
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["en-US"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["fr-FR"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["de-DE"]), .german)
        XCTAssertEqual(AppLanguage.english.resolved(preferredLanguages: ["de-DE"]), .english)
        XCTAssertEqual(AppLanguage.german.resolved(preferredLanguages: ["en-US"]), .german)

        XCTAssertEqual(L10n.tr("tab.overview", lang: .english), "Overview")
        XCTAssertEqual(L10n.tr("tab.overview", lang: .german), "Übersicht")
    }

    func testLocalizationKeyParityAcrossAllSupportedLanguages() {
        // Every key must exist in every supported language; otherwise that
        // language silently falls back to English (or shows the key name).
        // Generic over AppLanguage.supportedLanguages: adding a language
        // automatically extends this test — keep tables complete.
        let allKeys = L10n.allKeys
        XCTAssertFalse(allKeys.isEmpty)
        for lang in AppLanguage.supportedLanguages {
            XCTAssertEqual(L10n.keys(for: lang), L10n.englishKeys, "Key parity failed for language \(lang.rawValue)")
            for key in allKeys {
                XCTAssertNotEqual(L10n.tr(key, lang: lang), key, "Missing \(lang.rawValue) translation for \(key)")
            }
        }
    }

    func testSystemLanguageResolutionCoversSupportedLanguages() {
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["en-US"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["de-DE"]), .german)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["fr-FR"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: []), .english)
        for lang in AppLanguage.supportedLanguages {
            XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["\(lang.rawValue)-XX"]), lang)
        }
    }

    func testMigratedEnumLabelsResolveThroughL10n() {
        XCTAssertEqual(ConnectionEvent.Kind.connected.label(in: .english), "Connected")
        XCTAssertEqual(ConnectionEvent.Kind.connected.label(in: .german), "Verbunden")
        XCTAssertEqual(ConnectionEvent.Kind.icueConflict.label(in: .english), "iCUE Conflict")
        XCTAssertEqual(ConnectionEvent.Kind.icueConflict.label(in: .german), "iCUE-Konflikt")
        XCTAssertEqual(ConnectionEvent.Kind.timeout.label(in: .german), "Timeout")
        XCTAssertEqual(MouseButtonAction.sniperDPI.displayName(in: .english), "Sniper DPI (Hold)")
        XCTAssertEqual(MouseButtonAction.sniperDPI.displayName(in: .german), "Sniper-DPI (Halten)")
    }

    func testProfileAndKeyRemapDeletion() {
        var profileA = DeviceProfile(name: "A")
        let remap1 = KeyRemapRule(fromKeyCode: 57, toKeyCode: 53)
        let remap2 = KeyRemapRule(fromKeyCode: 58, toKeyCode: 55)
        profileA.keyRemaps = [remap1, remap2]
        profileA.keyRemaps.removeAll { $0.id == remap1.id }
        XCTAssertEqual(profileA.keyRemaps, [remap2])

        let profileB = DeviceProfile(name: "B")
        var settings = AppSettings(profiles: [profileA, profileB], activeProfileID: profileB.id)
        settings.profiles.removeAll { $0.id == profileB.id }
        settings.sanitize()
        XCTAssertEqual(settings.profiles.count, 1)
        XCTAssertEqual(settings.activeProfileID, profileA.id)
    }

    func testMenuBarMultiDeviceBatteryFormatting() {
        let mouse = PeripheralState(
            id: "M1", dongleKey: "D1", name: "IRONCLAW SE", vid: 0x1B1C, pid: 0x2B32,
            kind: .mouse, childId: 1, locationID: 0x20120000, batteryPercent: 49
        )
        let kb = PeripheralState(
            id: "K1", dongleKey: "D2", name: "K65 PLUS", vid: 0x1B1C, pid: 0x2B11,
            kind: .keyboard, childId: 1, locationID: 0x20130000, batteryPercent: 84
        )
        let dongle = PeripheralState(
            id: "D0", dongleKey: "D1", name: "Receiver", vid: 0x1B1C, pid: 0x2B00,
            kind: .dongle, childId: 0, locationID: 0x20120000
        )

        let all = MenuBarBatteryDisplay.formatLabel(mode: .allDevices, selectedIDs: [], devices: [mouse, kb, dongle])
        XCTAssertEqual(all, "M 49% · K 84%")

        let selectedOnlyKB = MenuBarBatteryDisplay.formatLabel(mode: .selectedDevices, selectedIDs: ["K1"], devices: [mouse, kb, dongle])
        XCTAssertEqual(selectedOnlyKB, "K 84%")

        let primary = MenuBarBatteryDisplay.formatLabel(mode: .primaryOnly, selectedIDs: [], devices: [mouse, kb, dongle])
        XCTAssertEqual(primary, "49%")

        let iconOnly = MenuBarBatteryDisplay.formatLabel(mode: .iconOnly, selectedIDs: [], devices: [mouse, kb, dongle])
        XCTAssertNil(iconOnly)
    }
    func testPerDeviceDPIStagesFallbackAndOverride() {
        var profile = DeviceProfile(name: "Multi")
        let shared = profile.dpiStages
        XCTAssertEqual(profile.dpiStages(forKey: "unknown"), shared)

        var custom = shared
        custom[0].dpiX = 5000
        custom[0].dpiY = 5000
        profile.setDPIStages(custom, forKey: "device-a")

        XCTAssertEqual(profile.dpiStages(forKey: "device-a")[0].dpiX, 5000)
        XCTAssertEqual(profile.dpiStages(forKey: "device-b"), shared)
    }

    func testPerDeviceDPIStagesSurviveCodableRoundTrip() throws {
        var profile = DeviceProfile(name: "Multi")
        var custom = profile.dpiStages
        custom[2].dpiX = 2400
        custom[2].dpiY = 2400
        profile.setDPIStages(custom, forKey: "device-a")

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertEqual(decoded.deviceDPIStages, profile.deviceDPIStages)
        XCTAssertEqual(decoded.dpiStages(forKey: "device-a")[2].dpiX, 2400)
    }

    func testSanitizeClampsPerDeviceStages() {
        var profile = DeviceProfile(name: "Multi")
        var custom = profile.dpiStages
        custom[0].dpiX = 99_999
        custom[0].linkXY = false
        custom[0].dpiY = 1
        profile.setDPIStages(custom, forKey: "device-a")
        profile.sanitize()

        XCTAssertEqual(profile.dpiStages(forKey: "device-a")[0].dpiX, 18_000)
        XCTAssertEqual(profile.dpiStages(forKey: "device-a")[0].dpiY, 200)
    }

    func testPerDeviceButtonBindingsFallbackAndOverride() {
        var profile = DeviceProfile(name: "Multi")
        let sharedBack = profile.binding(forMouseButton: 3, deviceKey: nil)
        XCTAssertEqual(profile.binding(forMouseButton: 3, deviceKey: "device-a"), sharedBack)

        profile.setBinding(MouseButtonBinding(action: .missionControl), forMouseButton: 3, deviceKey: "device-a")
        XCTAssertEqual(profile.binding(forMouseButton: 3, deviceKey: "device-a").action, .missionControl)
        XCTAssertEqual(profile.binding(forMouseButton: 3, deviceKey: "device-b").action, sharedBack.action)
    }

    func testPerDeviceButtonBindingsSurviveCodableRoundTrip() throws {
        var profile = DeviceProfile(name: "Multi")
        profile.setBinding(MouseButtonBinding(action: .appExpose), forMouseButton: 4, deviceKey: "device-a")

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertEqual(decoded.deviceMouseBindings, profile.deviceMouseBindings)
        XCTAssertEqual(decoded.binding(forMouseButton: 4, deviceKey: "device-a").action, .appExpose)
    }

    func testPerDeviceExtraButtonConfiguration() {
        var profile = DeviceProfile(name: "Multi")
        profile.setBinding(MouseButtonBinding(action: .copy), forMouseButton: 7, deviceKey: "device-a")

        XCTAssertTrue(profile.configuredExtraButtonNumbers(forKey: "device-a").contains(7))
        XCTAssertFalse(profile.configuredExtraButtonNumbers(forKey: "device-b").contains(7))

        profile.removeExtraMouseButton(7, deviceKey: "device-a")
        XCTAssertFalse(profile.configuredExtraButtonNumbers(forKey: "device-a").contains(7))
    }

    func testPerDeviceExtraButtonsDoNotLeakToOtherDevices() {
        var profile = DeviceProfile(name: "Multi")
        profile.addExtraMouseButton(7, deviceKey: "device-a")

        XCTAssertTrue(profile.configuredExtraButtonNumbers(forKey: "device-a").contains(7))
        XCTAssertFalse(profile.configuredExtraButtonNumbers(forKey: "device-b").contains(7))
        XCTAssertFalse(profile.configuredExtraButtonNumbers.contains(7), "The shared profile must stay untouched")
    }

    func testPerDeviceVendorBindings() {
        var profile = DeviceProfile(name: "Multi")
        let key = "BRAGI:2B32:1"
        profile.setVendorBinding(MouseButtonBinding(action: .missionControl), for: key, deviceKey: "device-a")

        XCTAssertEqual(profile.vendorBinding(for: key, deviceKey: "device-a").action, .missionControl)
        XCTAssertEqual(profile.vendorBinding(for: key, deviceKey: "device-b").action, .passthrough)

        profile.removeVendorBinding(for: key, deviceKey: "device-a")
        XCTAssertEqual(profile.vendorBinding(for: key, deviceKey: "device-a").action, .passthrough)
    }

    func testPerDeviceExtrasAndVendorSurviveCodableRoundTrip() throws {
        var profile = DeviceProfile(name: "Multi")
        profile.addExtraMouseButton(9, deviceKey: "device-a")
        profile.setVendorBinding(MouseButtonBinding(action: .copy), for: "BRAGI:2B32:2", deviceKey: "device-a")

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertEqual(decoded.deviceExtraButtons, profile.deviceExtraButtons)
        XCTAssertEqual(decoded.deviceVendorButtonBindings, profile.deviceVendorButtonBindings)
    }

    func testCustomShortcutAndOpenTargetBindingsSurviveRoundTrip() throws {
        var profile = DeviceProfile(name: "Custom")
        let shortcut = KeyShortcut(keyCode: 2, modifiers: 1_048_576) // ⌘D
        profile.setBinding(
            MouseButtonBinding(action: .customShortcut, shortcut: shortcut),
            forMouseButton: 3,
            deviceKey: "device-a"
        )
        profile.setBinding(
            MouseButtonBinding(action: .openTarget, openTarget: "https://example.com"),
            forMouseButton: 4,
            deviceKey: "device-a"
        )

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertEqual(decoded.binding(forMouseButton: 3, deviceKey: "device-a").shortcut, shortcut)
        XCTAssertEqual(
            decoded.binding(forMouseButton: 4, deviceKey: "device-a").openTarget,
            "https://example.com"
        )
    }

    func testPerDeviceSniperDPI() {
        var profile = DeviceProfile(name: "Multi", sniperDPI: 400)
        profile.setSniperDPI(800, forKey: "device-a")

        XCTAssertEqual(profile.sniperDPI(forKey: "device-a"), 800)
        XCTAssertEqual(profile.sniperDPI(forKey: "device-b"), 400)
        XCTAssertEqual(profile.sniperDPI(forKey: nil), 400)
    }

    func testPerDeviceSniperSurvivesCodableAndSanitize() throws {
        var profile = DeviceProfile(name: "Multi")
        profile.setSniperDPI(99_999, forKey: "device-a")
        profile.sanitize()
        XCTAssertEqual(profile.sniperDPI(forKey: "device-a"), 18_000)

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertEqual(decoded.deviceSniperDPI, profile.deviceSniperDPI)
    }


    func testPerDeviceThumbwheelSettingsRoundTrip() throws {
        var profile = DeviceProfile(name: "Thumb")
        profile.setThumbwheelEnabled(true, forKey: "device-a")
        profile.setThumbwheelTapBinding(
            MouseButtonBinding(action: .missionControl),
            forKey: "device-a"
        )

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertTrue(decoded.thumbwheelEnabled(forKey: "device-a"))
        XCTAssertFalse(decoded.thumbwheelEnabled(forKey: "device-b"))
        XCTAssertEqual(decoded.thumbwheelTapBinding(forKey: "device-a").action, .missionControl)
    }

}
