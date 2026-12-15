// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Controls which battery percentage(s) appear next to the Menu Bar icon.
public enum MenuBarBatteryDisplay: String, Codable, Sendable, CaseIterable, Identifiable {
    case allDevices
    case selectedDevices
    case primaryOnly
    case iconOnly

    public var id: String { rawValue }

    public func displayName(in language: AppLanguage = .english) -> String {
        switch self {
        case .allDevices: return L10n.tr("menubar.bat.all", lang: language)
        case .selectedDevices: return L10n.tr("menubar.bat.selected", lang: language)
        case .primaryOnly: return L10n.tr("menubar.bat.primary", lang: language)
        case .iconOnly: return L10n.tr("menubar.bat.iconOnly", lang: language)
        }
    }

    /// Formats the compact Menu Bar battery label for the given peripheral list.
    public static func formatLabel(
        mode: MenuBarBatteryDisplay,
        selectedIDs: [String],
        devices: [PeripheralState]
    ) -> String? {
        let batteryDevices = devices.filter { $0.kind != .dongle && $0.batteryPercent != nil }
        guard !batteryDevices.isEmpty else { return nil }

        let chosen: [PeripheralState]
        switch mode {
        case .iconOnly:
            return nil
        case .primaryOnly:
            chosen = [batteryDevices[0]]
        case .selectedDevices:
            let selected = batteryDevices.filter { selectedIDs.contains($0.id) }
            chosen = selected
        case .allDevices:
            chosen = batteryDevices
        }

        guard !chosen.isEmpty else { return nil }
        if chosen.count == 1, let pct = chosen[0].batteryPercent {
            let prefix = shortPrefix(for: chosen[0].kind)
            return mode == .primaryOnly ? "\(pct)%" : "\(prefix) \(pct)%"
        }
        return chosen.compactMap { dev in
            guard let pct = dev.batteryPercent else { return nil }
            return "\(shortPrefix(for: dev.kind)) \(pct)%"
        }.joined(separator: " · ")
    }

    private static func shortPrefix(for kind: PeripheralKind) -> String {
        switch kind {
        case .mouse: return "M"
        case .keyboard: return "K"
        case .headset: return "H"
        case .accessory: return "A"
        case .dongle: return "R"
        case .unknown: return "D"
        }
    }
}

/// Persistent user configuration for FluxHID.
public struct AppSettings: Codable, Equatable, Sendable {
    public var language: AppLanguage
    public var profiles: [DeviceProfile]
    public var activeProfileID: UUID
    public var autoSwitchProfiles: Bool
    public var macros: [MacroDefinition]
    public var lowBatteryAlertsEnabled: Bool
    public var lowBatteryAlertThreshold: Int
    public var launchAtLogin: Bool
    /// Menu-bar-only mode: the app runs as a background agent without a Dock
    /// icon or app menu. Meant for a driver that should feel like a system
    /// service rather than an application.
    public var menuBarOnly: Bool
    public var pollIntervalSeconds: Int
    public var menuBarBatteryDisplay: MenuBarBatteryDisplay
    public var menuBarSelectedDeviceIDs: [String]

    enum CodingKeys: String, CodingKey {
        case language
        case profiles
        case activeProfileID
        case autoSwitchProfiles
        case macros
        case lowBatteryAlertsEnabled
        case lowBatteryAlertThreshold
        case launchAtLogin
        case menuBarOnly
        case pollIntervalSeconds
        case menuBarBatteryDisplay
        case menuBarSelectedDeviceIDs
    }

    public init(
        language: AppLanguage = .system,
        profiles: [DeviceProfile] = DeviceProfile.defaultStarterProfiles(),
        activeProfileID: UUID? = nil,
        autoSwitchProfiles: Bool = true,
        macros: [MacroDefinition] = [],
        lowBatteryAlertsEnabled: Bool = true,
        lowBatteryAlertThreshold: Int = 15,
        launchAtLogin: Bool = false,
        menuBarOnly: Bool = false,
        pollIntervalSeconds: Int = 30,
        menuBarBatteryDisplay: MenuBarBatteryDisplay = .allDevices,
        menuBarSelectedDeviceIDs: [String] = []
    ) {
        let nonEmptyProfiles = profiles.isEmpty ? DeviceProfile.defaultStarterProfiles() : profiles
        self.language = language
        self.profiles = nonEmptyProfiles
        self.activeProfileID = activeProfileID ?? nonEmptyProfiles[0].id
        self.autoSwitchProfiles = autoSwitchProfiles
        self.macros = macros
        self.lowBatteryAlertsEnabled = lowBatteryAlertsEnabled
        self.lowBatteryAlertThreshold = lowBatteryAlertThreshold
        self.launchAtLogin = launchAtLogin
        self.menuBarOnly = menuBarOnly
        self.pollIntervalSeconds = pollIntervalSeconds
        self.menuBarBatteryDisplay = menuBarBatteryDisplay
        self.menuBarSelectedDeviceIDs = menuBarSelectedDeviceIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let loadedProfiles = try container.decodeIfPresent([DeviceProfile].self, forKey: .profiles) ?? DeviceProfile.defaultStarterProfiles()
        let nonEmpty = loadedProfiles.isEmpty ? DeviceProfile.defaultStarterProfiles() : loadedProfiles

        self.language = try container.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        self.profiles = nonEmpty
        self.activeProfileID = try container.decodeIfPresent(UUID.self, forKey: .activeProfileID) ?? nonEmpty[0].id
        self.autoSwitchProfiles = try container.decodeIfPresent(Bool.self, forKey: .autoSwitchProfiles) ?? true
        self.macros = try container.decodeIfPresent([MacroDefinition].self, forKey: .macros) ?? []
        self.lowBatteryAlertsEnabled = try container.decodeIfPresent(Bool.self, forKey: .lowBatteryAlertsEnabled) ?? true
        self.lowBatteryAlertThreshold = try container.decodeIfPresent(Int.self, forKey: .lowBatteryAlertThreshold) ?? 15
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.menuBarOnly = try container.decodeIfPresent(Bool.self, forKey: .menuBarOnly) ?? false
        self.pollIntervalSeconds = try container.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds) ?? 30
        self.menuBarBatteryDisplay = try container.decodeIfPresent(MenuBarBatteryDisplay.self, forKey: .menuBarBatteryDisplay) ?? .allDevices
        self.menuBarSelectedDeviceIDs = try container.decodeIfPresent([String].self, forKey: .menuBarSelectedDeviceIDs) ?? []
    }

    public var activeProfile: DeviceProfile {
        get {
            if let found = profiles.first(where: { $0.id == activeProfileID }) {
                return found
            }
            return profiles[0]
        }
        set {
            if let idx = profiles.firstIndex(where: { $0.id == newValue.id }) {
                profiles[idx] = newValue
            } else {
                profiles.append(newValue)
            }
            activeProfileID = newValue.id
        }
    }

    public mutating func sanitize() {
        if profiles.isEmpty {
            profiles = DeviceProfile.defaultStarterProfiles()
        }
        for i in profiles.indices {
            profiles[i].sanitize()
        }
        if !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles[0].id
        }
        lowBatteryAlertThreshold = min(50, max(5, lowBatteryAlertThreshold))
        pollIntervalSeconds = min(300, max(5, pollIntervalSeconds))
    }
}

/// Loads, saves, imports, and exports `AppSettings` and `DeviceProfile` JSON files.
public final class SettingsStore: Sendable {
    public let fileURL: URL

    public static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("FluxHID", isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
    }

    public init(fileURL: URL = SettingsStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    public func load() -> AppSettings {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return AppSettings()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            var decoded = try JSONDecoder().decode(AppSettings.self, from: data)
            decoded.sanitize()
            return decoded
        } catch {
            return AppSettings()
        }
    }

    public func save(_ settings: AppSettings) throws {
        var copy = settings
        copy.sanitize()
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(copy)
        try data.write(to: fileURL, options: .atomic)
    }

    public static func encodeProfile(_ profile: DeviceProfile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(profile)
    }

    public static func decodeProfile(from data: Data) throws -> DeviceProfile {
        var profile = try JSONDecoder().decode(DeviceProfile.self, from: data)
        profile.sanitize()
        return profile
    }
}
