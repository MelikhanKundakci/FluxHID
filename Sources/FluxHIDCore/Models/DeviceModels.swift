// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Vendor ID for Corsair Components, Inc.
public let corsairVendorID: UInt16 = 0x1B1C

/// Vendor-specific HID usage page used by Bragi protocol devices.
public let bragiUsagePage: UInt32 = 0xFF42

/// Vendor-specific HID usage pages used by legacy NXP devices.
public let legacyNXPUsagePages: Set<UInt32> = [0xFFC2, 0xFF00]

/// Communication protocol family spoken by an attached HID device.
public enum HIDProtocolKind: String, Codable, Sendable, Equatable {
    case bragi = "Bragi HID"
    case hidpp = "HID++"
    case legacyNXP = "Legacy NXP"
    case standardHID = "Standard HID"
}

/// Classification of a peripheral or wireless receiver.
public enum PeripheralKind: String, Codable, Sendable, CaseIterable {
    case mouse
    case keyboard
    case dongle
    case headset
    case accessory
    case unknown

    public func displayName(in language: AppLanguage = .english) -> String {
        switch self {
        case .mouse: return L10n.tr("kind.mouse", lang: language)
        case .keyboard: return L10n.tr("kind.keyboard", lang: language)
        case .dongle: return L10n.tr("kind.dongle", lang: language)
        case .headset: return L10n.tr("kind.headset", lang: language)
        case .accessory: return L10n.tr("kind.accessory", lang: language)
        case .unknown: return L10n.tr("kind.unknown", lang: language)
        }
    }

    public var symbolName: String {
        switch self {
        case .mouse: return "computermouse.fill"
        case .keyboard: return "keyboard.fill"
        case .dongle: return "antenna.radiowaves.left.and.right"
        case .headset: return "headphones"
        case .accessory: return "rectangle.roundedbottom.fill"
        case .unknown: return "cpu"
        }
    }
}

/// Bragi LED memory layout format.
public enum BragiLightingLayout: String, Codable, Sendable, Equatable {
    /// Planar `[R_0..R_{n-1}, G_0..G_{n-1}, B_0..B_{n-1}]` (`BRAGI_RES_LIGHTING = 0x01`).
    case planarRGB
    /// Interleaved `[0x12, 0x00, R_0, G_0, B_0, ...]` (`BRAGI_RES_ALT_LIGHTING = 0x22`).
    case altInterleavedRGB
    /// K65 PLUS Wireless hardware effect handle (`0x6D60`) chunked protocol.
    case k65PlusWireless
}

/// Hardware capabilities discovered dynamically via Bragi probing or catalog defaults.
public struct DeviceCapabilities: Equatable, Sendable {
    public var supportsBattery: Bool
    public var supportsDPI: Bool
    public var supportsPollingRate: Bool
    public var pollingRateReadOnly: Bool
    public var supportsAngleSnapping: Bool
    public var supportsBrightness: Bool
    public var supportsRGB: Bool
    public var supportsSubdevices: Bool
    public var supportsSleepTimer: Bool
    public var supportsSmartShift: Bool
    public var supportsTunableTorque: Bool
    public var supportsThumbwheel: Bool
    public var ledZoneCount: Int

    public init(
        supportsBattery: Bool = false,
        supportsDPI: Bool = false,
        supportsPollingRate: Bool = false,
        pollingRateReadOnly: Bool = false,
        supportsAngleSnapping: Bool = false,
        supportsBrightness: Bool = false,
        supportsRGB: Bool = false,
        supportsSubdevices: Bool = false,
        supportsSleepTimer: Bool = false,
        supportsSmartShift: Bool = false,
        supportsTunableTorque: Bool = false,
        supportsThumbwheel: Bool = false,
        ledZoneCount: Int = 16
    ) {
        self.supportsBattery = supportsBattery
        self.supportsDPI = supportsDPI
        self.supportsPollingRate = supportsPollingRate
        self.pollingRateReadOnly = pollingRateReadOnly
        self.supportsAngleSnapping = supportsAngleSnapping
        self.supportsBrightness = supportsBrightness
        self.supportsRGB = supportsRGB
        self.supportsSubdevices = supportsSubdevices
        self.supportsSleepTimer = supportsSleepTimer
        self.supportsSmartShift = supportsSmartShift
        self.supportsTunableTorque = supportsTunableTorque
        self.supportsThumbwheel = supportsThumbwheel
        self.ledZoneCount = ledZoneCount
    }
}

/// Composite catalog key (vendor + product). Replaces the old PID-only
/// dictionary (Phase 5a) so e.g. a Logitech PID can never collide with a
/// Corsair entry sharing the same product ID.
public struct VIDPID: Hashable, Sendable {
    public let vid: UInt16
    public let pid: UInt16
    public init(vid: UInt16, pid: UInt16) { self.vid = vid; self.pid = pid }
    public init(_ device: KnownHIDDevice) { self.vid = device.vid; self.pid = device.pid }
}

/// Known USB product catalog entry.
public struct KnownHIDDevice: Sendable, Equatable {
    public let vid: UInt16
    public let pid: UInt16
    public let name: String
    public let kind: PeripheralKind
    public let supportsDPI: Bool
    public let supportsLighting: Bool
    public let ledZoneCount: Int

    public init(
        vid: UInt16 = corsairVendorID,
        pid: UInt16,
        name: String,
        kind: PeripheralKind,
        supportsDPI: Bool = false,
        supportsLighting: Bool = true,
        ledZoneCount: Int? = nil
    ) {
        self.vid = vid
        self.pid = pid
        self.name = name
        self.kind = kind
        self.supportsDPI = supportsDPI
        self.supportsLighting = supportsLighting
        if let ledZoneCount {
            self.ledZoneCount = ledZoneCount
        } else {
            switch kind {
            case .keyboard: self.ledZoneCount = 105
            case .mouse: self.ledZoneCount = 6
            case .accessory: self.ledZoneCount = 15
            case .dongle, .headset, .unknown: self.ledZoneCount = 1
            }
        }
    }

    /// Registry of known Corsair receivers, mice, keyboards, headsets, and accessories.
    public static let catalog: [VIDPID: KnownHIDDevice] = {
        let entries: [KnownHIDDevice] = [
            // Wireless Receivers / Dongles
            KnownHIDDevice(pid: 0x2B00, name: "CORSAIR SLIPSTREAM WIRELESS USB Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1BA6, name: "CORSAIR SLIPSTREAM WIRELESS Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x2B07, name: "K65 PLUS Wireless Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1B62, name: "CORSAIR K57 Wireless Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1B66, name: "CORSAIR IRONCLAW Wireless Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1B65, name: "CORSAIR HARPOON Wireless Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1B64, name: "CORSAIR DARK CORE Wireless Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1B51, name: "CORSAIR DARK CORE SE Wireless Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1B81, name: "CORSAIR DARK CORE RGB PRO Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),
            KnownHIDDevice(pid: 0x1B7F, name: "CORSAIR DARK CORE RGB PRO SE Receiver", kind: .dongle, supportsDPI: false, supportsLighting: false),

            // Keyboards
            KnownHIDDevice(pid: 0x2B10, name: "CORSAIR K65 PLUS WIRELESS", kind: .keyboard, ledZoneCount: 84),
            KnownHIDDevice(pid: 0x1BEE, name: "CORSAIR K65 PLUS WIRELESS (Bluetooth)", kind: .keyboard, supportsLighting: false, ledZoneCount: 0),
            KnownHIDDevice(pid: 0x2B11, name: "CORSAIR K65 PLUS WIRELESS", kind: .keyboard, ledZoneCount: 84),
            KnownHIDDevice(pid: 0x1B3D, name: "CORSAIR K55 RGB", kind: .keyboard, ledZoneCount: 6),
            KnownHIDDevice(pid: 0x1BA4, name: "CORSAIR K55 RGB PRO", kind: .keyboard, ledZoneCount: 6),
            KnownHIDDevice(pid: 0x1BA1, name: "CORSAIR K55 RGB PRO XT", kind: .keyboard, ledZoneCount: 137),
            KnownHIDDevice(pid: 0x1B6E, name: "CORSAIR K57 RGB WIRELESS", kind: .keyboard, ledZoneCount: 137),
            KnownHIDDevice(pid: 0x1BA0, name: "CORSAIR K60 RGB PRO", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1BAD, name: "CORSAIR K60 RGB PRO Low Profile", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B8D, name: "CORSAIR K60 RGB PRO SE", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B83, name: "CORSAIR K60 PRO", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1BC7, name: "CORSAIR K60 PRO TKL", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B40, name: "CORSAIR K63", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B45, name: "CORSAIR K63 WIRELESS", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B50, name: "CORSAIR K63 WIRELESS", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B8C, name: "CORSAIR K63 WIRELESS", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B8F, name: "CORSAIR K63 WIRELESS", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B07, name: "CORSAIR K65", kind: .keyboard, supportsLighting: false, ledZoneCount: 0),
            KnownHIDDevice(pid: 0x1B17, name: "CORSAIR K65 RGB", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B37, name: "CORSAIR K65 LUX RGB", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B39, name: "CORSAIR K65 RGB RAPIDFIRE", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1BAF, name: "CORSAIR K65 RGB MINI", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B79, name: "CORSAIR K65 RGB MINI", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B41, name: "CORSAIR K66", kind: .keyboard, supportsLighting: false, ledZoneCount: 0),
            KnownHIDDevice(pid: 0x1B4F, name: "CORSAIR K68 RGB", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B3F, name: "CORSAIR K68", kind: .keyboard, ledZoneCount: 105),
            KnownHIDDevice(pid: 0x1B09, name: "CORSAIR K70", kind: .keyboard, supportsLighting: false, ledZoneCount: 0),
            KnownHIDDevice(pid: 0x1B13, name: "CORSAIR K70 RGB", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B33, name: "CORSAIR K70 LUX", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B36, name: "CORSAIR K70 LUX RGB", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B38, name: "CORSAIR K70 RAPIDFIRE", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B3A, name: "CORSAIR K70 RGB RAPIDFIRE", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B49, name: "CORSAIR K70 RGB MK.2", kind: .keyboard, ledZoneCount: 140),
            KnownHIDDevice(pid: 0x1B6B, name: "CORSAIR K70 RGB MK.2 SE", kind: .keyboard, ledZoneCount: 140),
            KnownHIDDevice(pid: 0x1B55, name: "CORSAIR K70 RGB MK.2 Low Profile", kind: .keyboard, ledZoneCount: 140),
            KnownHIDDevice(pid: 0x1B73, name: "CORSAIR K70 RGB TKL", kind: .keyboard, ledZoneCount: 193),
            KnownHIDDevice(pid: 0x1BB9, name: "CORSAIR K70 RGB TKL Champion OPX", kind: .keyboard, ledZoneCount: 193),
            KnownHIDDevice(pid: 0x1BB3, name: "CORSAIR K70 RGB PRO", kind: .keyboard, ledZoneCount: 193),
            KnownHIDDevice(pid: 0x1BD4, name: "CORSAIR K70 PRO OPX", kind: .keyboard, ledZoneCount: 193),
            KnownHIDDevice(pid: 0x2B0A, name: "CORSAIR K70 CORE RGB", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1BFF, name: "CORSAIR K70 CORE RGB", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1BFD, name: "CORSAIR K70 CORE RGB", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B02, name: "CORSAIR K90", kind: .keyboard, supportsLighting: false, ledZoneCount: 0),
            KnownHIDDevice(pid: 0x1B08, name: "CORSAIR K95", kind: .keyboard, supportsLighting: false, ledZoneCount: 0),
            KnownHIDDevice(pid: 0x1B11, name: "CORSAIR K95 RGB", kind: .keyboard, ledZoneCount: 156),
            KnownHIDDevice(pid: 0x1B2D, name: "CORSAIR K95 RGB PLATINUM", kind: .keyboard, ledZoneCount: 156),
            KnownHIDDevice(pid: 0x1B89, name: "CORSAIR K95 RGB PLATINUM XT", kind: .keyboard, ledZoneCount: 156),
            KnownHIDDevice(pid: 0x1B15, name: "CORSAIR STRAFE", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B20, name: "CORSAIR STRAFE RGB", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B44, name: "CORSAIR STRAFE", kind: .keyboard, ledZoneCount: 123),
            KnownHIDDevice(pid: 0x1B48, name: "CORSAIR STRAFE RGB MK.2", kind: .keyboard, ledZoneCount: 140),
            KnownHIDDevice(pid: 0x1B7C, name: "CORSAIR K100 RGB Optical", kind: .keyboard, ledZoneCount: 193),
            KnownHIDDevice(pid: 0x1B7D, name: "CORSAIR K100 RGB Mechanical", kind: .keyboard, ledZoneCount: 193),
            KnownHIDDevice(pid: 0x1BC5, name: "CORSAIR K100 RGB", kind: .keyboard, ledZoneCount: 193),

            // Mice
            KnownHIDDevice(pid: 0x1B70, name: "CORSAIR M55 RGB PRO", kind: .mouse, supportsDPI: true, ledZoneCount: 2),
            KnownHIDDevice(pid: 0x1B12, name: "CORSAIR M65 RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B2E, name: "CORSAIR M65 PRO RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B5A, name: "CORSAIR M65 RGB ELITE", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B99, name: "CORSAIR M65 RGB ULTRA", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1BB5, name: "CORSAIR M65 RGB ULTRA WIRELESS", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B06, name: "CORSAIR M95", kind: .mouse, supportsDPI: true, supportsLighting: false, ledZoneCount: 0),
            KnownHIDDevice(pid: 0x1B14, name: "CORSAIR SABRE RGB Optical", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B19, name: "CORSAIR SABRE RGB Laser", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B2F, name: "CORSAIR SABRE RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B32, name: "CORSAIR SABRE RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B98, name: "CORSAIR SABRE RGB PRO", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B1E, name: "CORSAIR SCIMITAR RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 5),
            KnownHIDDevice(pid: 0x1B3E, name: "CORSAIR SCIMITAR PRO RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 5),
            KnownHIDDevice(pid: 0x1B8B, name: "CORSAIR SCIMITAR RGB ELITE", kind: .mouse, supportsDPI: true, ledZoneCount: 5),
            KnownHIDDevice(pid: 0x1BE3, name: "CORSAIR SCIMITAR ELITE WIRELESS", kind: .mouse, supportsDPI: true, ledZoneCount: 5),
            KnownHIDDevice(pid: 0x1B3C, name: "CORSAIR HARPOON RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 2),
            KnownHIDDevice(pid: 0x1B75, name: "CORSAIR HARPOON RGB PRO", kind: .mouse, supportsDPI: true, ledZoneCount: 2),
            KnownHIDDevice(pid: 0x1B5E, name: "CORSAIR HARPOON RGB WIRELESS", kind: .mouse, supportsDPI: true, ledZoneCount: 2),
            KnownHIDDevice(pid: 0x1B34, name: "CORSAIR GLAIVE RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B74, name: "CORSAIR GLAIVE RGB PRO", kind: .mouse, supportsDPI: true, ledZoneCount: 4),
            KnownHIDDevice(pid: 0x1B22, name: "CORSAIR KATAR", kind: .mouse, supportsDPI: true, ledZoneCount: 1),
            KnownHIDDevice(pid: 0x1B93, name: "CORSAIR KATAR PRO", kind: .mouse, supportsDPI: true, ledZoneCount: 1),
            KnownHIDDevice(pid: 0x1BAC, name: "CORSAIR KATAR PRO XT", kind: .mouse, supportsDPI: true, ledZoneCount: 1),
            KnownHIDDevice(pid: 0x1B5D, name: "CORSAIR IRONCLAW RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 6),
            KnownHIDDevice(pid: 0x1B4C, name: "CORSAIR IRONCLAW RGB WIRELESS", kind: .mouse, supportsDPI: true, ledZoneCount: 6),
            KnownHIDDevice(pid: 0x2B32, name: "CORSAIR IRONCLAW RGB WIRELESS SE", kind: .mouse, supportsDPI: true, ledZoneCount: 6),
            KnownHIDDevice(pid: 0x1B5C, name: "CORSAIR NIGHTSWORD RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 6),
            KnownHIDDevice(pid: 0x1B94, name: "CORSAIR NIGHTSABRE WIRELESS", kind: .mouse, supportsDPI: true, ledZoneCount: 8),
            KnownHIDDevice(pid: 0x1B95, name: "CORSAIR NIGHTSABRE WIRELESS", kind: .mouse, supportsDPI: true, ledZoneCount: 8),
            KnownHIDDevice(pid: 0x1B35, name: "CORSAIR DARK CORE RGB", kind: .mouse, supportsDPI: true, ledZoneCount: 12),
            KnownHIDDevice(pid: 0x1B4B, name: "CORSAIR DARK CORE RGB SE", kind: .mouse, supportsDPI: true, ledZoneCount: 12),
            KnownHIDDevice(pid: 0x1B7E, name: "CORSAIR DARK CORE RGB PRO SE", kind: .mouse, supportsDPI: true, ledZoneCount: 12),
            KnownHIDDevice(pid: 0x1B80, name: "CORSAIR DARK CORE RGB PRO", kind: .mouse, supportsDPI: true, ledZoneCount: 12),

            // Accessories (Mousepads & Headset Stands)
            KnownHIDDevice(pid: 0x1B3B, name: "CORSAIR MM800 POLARIS", kind: .accessory, ledZoneCount: 15),
            KnownHIDDevice(pid: 0x1B9B, name: "CORSAIR MM700 RGB", kind: .accessory, ledZoneCount: 3),
            KnownHIDDevice(pid: 0x0A34, name: "CORSAIR ST100 RGB", kind: .accessory, ledZoneCount: 9),
        ]
        var dict: [VIDPID: KnownHIDDevice] = [:]
        for entry in entries {
            dict[VIDPID(entry)] = entry
        }
        return dict
    }()

    /// Returns true if the PID belongs to the K65 PLUS Wireless keyboard.
    ///
    /// `0x2B10` / `0x2B11` are the keyboard's own identities and `0x1BEE` is
    /// the same model over Bluetooth. `0x2B07` is the 2.4 GHz receiver
    /// (catalogued as a dongle on purpose): a Bragi child may report its
    /// receiver's identity instead of its own, and the K65 path must be taken
    /// in that case too — only the hardware-mode lighting path keeps this
    /// wireless keyboard from being driven by the host around the clock.
    public static func isK65PlusWireless(pid: UInt16) -> Bool {
        switch pid {
        case 0x2B10, 0x2B11, 0x2B07, 0x1BEE:
            return true
        default:
            return false
        }
    }

    /// Looks up a known device by PID, returning a generic fallback if unknown.
    public static func lookup(vid: UInt16 = corsairVendorID, pid: UInt16, fallbackName: String? = nil) -> KnownHIDDevice {
        if let found = catalog[VIDPID(vid: vid, pid: pid)] {
            return found
        }
        let name = fallbackName ?? String(format: "HID Device (0x%04X)", pid)
        let lower = name.lowercased()
        let kind: PeripheralKind
        if lower.contains("receiver") || lower.contains("dongle") || lower.contains("slipstream") {
            kind = .dongle
        } else if lower.contains("mouse") || lower.contains("ironclaw") || lower.contains("m65") || lower.contains("m55") || lower.contains("m75") || lower.contains("sabre") || lower.contains("dark core") || lower.contains("harpoon") || lower.contains("nightsabre") || lower.contains("nightsword") || lower.contains("scimitar") || lower.contains("katar") || lower.contains("glaive") {
            kind = .mouse
        } else if lower.contains("k55") || lower.contains("k57") || lower.contains("k60") || lower.contains("k63") || lower.contains("k65") || lower.contains("k68") || lower.contains("k70") || lower.contains("k95") || lower.contains("k100") || lower.contains("strafe") || lower.contains("keyboard") || lower.contains("tastatur") {
            kind = .keyboard
        } else if lower.contains("headset") || lower.contains("virtuoso") || lower.contains("hs80") || lower.contains("hs70") || lower.contains("void") {
            kind = .headset
        } else if lower.contains("mm700") || lower.contains("mm800") || lower.contains("polaris") || lower.contains("st100") || lower.contains("lt100") {
            kind = .accessory
        } else {
            kind = .unknown
        }
        return KnownHIDDevice(
            vid: vid,
            pid: pid,
            name: name,
            kind: kind,
            supportsDPI: kind == .mouse,
            supportsLighting: kind != .dongle
        )
    }
}

/// Battery charging state reported by Bragi property `0x10`.
public enum BatteryStatus: Int, Codable, Sendable, Equatable {
    case unknown = 0
    case charging = 1
    case discharging = 2
    case full = 3

    public func displayName(in language: AppLanguage = .english) -> String {
        switch self {
        case .unknown: return L10n.tr("bat.unknown", lang: language)
        case .charging: return L10n.tr("bat.charging", lang: language)
        case .discharging: return L10n.tr("bat.discharging", lang: language)
        case .full: return L10n.tr("bat.full", lang: language)
        }
    }

    public init(bragiRaw: UInt32) {
        switch bragiRaw {
        case 1: self = .charging
        case 2: self = .discharging
        case 3: self = .full
        default: self = .unknown
        }
    }
}

/// Logitech SmartShift wheel mode (`0x2110`/`0x2111`).
public enum SmartShiftMode: Int, Codable, Sendable, CaseIterable {
    case freespin = 1
    case ratchet = 2

    public func displayName(in language: AppLanguage = .english) -> String {
        L10n.tr("smartshift.\(self == .freespin ? "freespin" : "ratchet")", lang: language)
    }
}

/// USB/Wireless polling rate values used by the Bragi protocol (`0x01`).
public enum PollingRate: UInt16, Codable, Sendable, CaseIterable, Identifiable {
    case hz125 = 1
    case hz250 = 2
    case hz500 = 3
    case hz1000 = 4
    case hz2000 = 5

    public var id: UInt16 { rawValue }

    public var hz: Int {
        switch self {
        case .hz125: return 125
        case .hz250: return 250
        case .hz500: return 500
        case .hz1000: return 1000
        case .hz2000: return 2000
        }
    }

    public func displayName(in language: AppLanguage = .english) -> String {
        switch self {
        case .hz500: return L10n.tr("poll.500", lang: language)
        default: return "\(hz) Hz"
        }
    }

    public var shortLabel: String {
        "\(hz) Hz"
    }

    /// HID++ represents rates as report intervals; this maps hertz back.
    public init?(hz: Int) {
        switch hz {
        case 125: self = .hz125
        case 250: self = .hz250
        case 500: self = .hz500
        case 1000: self = .hz1000
        case 2000: self = .hz2000
        default: return nil
        }
    }
}

/// Bragi operating mode (`0x03`).
public enum DeviceMode: UInt16, Codable, Sendable {
    case hardware = 1
    case software = 2
}

/// Live state of an attached receiver or wireless/wired peripheral.
public struct PeripheralState: Identifiable, Equatable, Sendable {
    public let id: String
    public var dongleKey: String
    public var name: String
    public var vid: UInt16
    public var pid: UInt16
    public var kind: PeripheralKind
    public var protocolKind: HIDProtocolKind
    public var capabilities: DeviceCapabilities
    public var childId: UInt8
    public var locationID: UInt32
    public var serialNumber: String?
    public var isConnected: Bool
    public var batteryPercent: Int?
    public var batteryStatus: BatteryStatus
    public var pollingRate: PollingRate?
    public var brightnessPercent: Int?
    public var dpiX: Int?
    public var dpiY: Int?
    /// Device-reported DPI bounds (HID++ 0x2201 list); nil = generic range.
    public var dpiMin: Int?
    public var dpiMax: Int?
    public var activeDpiStage: Int?
    public var angleSnapping: Bool?
    public var mode: DeviceMode?
    public var firmwareVersion: String?
    public var radioFirmwareVersion: String?
    public var modelID: String?
    public var smartShiftMode: SmartShiftMode?
    public var smartShiftThreshold: Int?
    public var smartShiftTorque: Int?
    public var lastLatencyMs: Double?
    public var packetErrors: Int
    public var lastSeen: Date

    public init(
        id: String,
        dongleKey: String,
        name: String,
        vid: UInt16,
        pid: UInt16,
        kind: PeripheralKind,
        protocolKind: HIDProtocolKind = .bragi,
        capabilities: DeviceCapabilities = DeviceCapabilities(),
        childId: UInt8,
        locationID: UInt32,
        serialNumber: String? = nil,
        isConnected: Bool = true,
        batteryPercent: Int? = nil,
        batteryStatus: BatteryStatus = .unknown,
        pollingRate: PollingRate? = nil,
        brightnessPercent: Int? = nil,
        dpiX: Int? = nil,
        dpiY: Int? = nil,
        dpiMin: Int? = nil,
        dpiMax: Int? = nil,
        activeDpiStage: Int? = nil,
        angleSnapping: Bool? = nil,
        mode: DeviceMode? = nil,
        firmwareVersion: String? = nil,
        radioFirmwareVersion: String? = nil,
        modelID: String? = nil,
        smartShiftMode: SmartShiftMode? = nil,
        smartShiftThreshold: Int? = nil,
        smartShiftTorque: Int? = nil,
        lastLatencyMs: Double? = nil,
        packetErrors: Int = 0,
        lastSeen: Date = Date()
    ) {
        self.id = id
        self.dongleKey = dongleKey
        self.name = name
        self.vid = vid
        self.pid = pid
        self.kind = kind
        self.protocolKind = protocolKind
        self.capabilities = capabilities
        self.childId = childId
        self.locationID = locationID
        self.serialNumber = serialNumber
        self.isConnected = isConnected
        self.batteryPercent = batteryPercent
        self.batteryStatus = batteryStatus
        self.pollingRate = pollingRate
        self.brightnessPercent = brightnessPercent
        self.dpiX = dpiX
        self.dpiY = dpiY
        self.dpiMin = dpiMin
        self.dpiMax = dpiMax
        self.activeDpiStage = activeDpiStage
        self.angleSnapping = angleSnapping
        self.mode = mode
        self.firmwareVersion = firmwareVersion
        self.radioFirmwareVersion = radioFirmwareVersion
        self.modelID = modelID
        self.smartShiftMode = smartShiftMode
        self.smartShiftThreshold = smartShiftThreshold
        self.smartShiftTorque = smartShiftTorque
        self.lastLatencyMs = lastLatencyMs
        self.packetErrors = packetErrors
        self.lastSeen = lastSeen
    }

    /// Stable identity for per-device settings: prefer the serial number,
    /// fall back to the runtime device id.
    public var profileKey: String {
        if let serialNumber, !serialNumber.isEmpty {
            // Receiver children share the receiver's serial and VID/PID;
            // the HID++ child index keeps mouse and keyboard apart.
            return "\(vid):\(pid):\(serialNumber):\(childId)"
        }
        return id
    }

    public var pidHex: String {
        String(format: "0x%04X", pid)
    }

    public var locationHex: String {
        String(format: "0x%08X", locationID)
    }

    /// Parent USB hub topology ID (clears the device's port nibble when behind a hub).
    public var usbHubGroup: UInt32 {
        for shift in stride(from: 0, through: 20, by: 4) {
            let mask = UInt32(0xF) << shift
            if (locationID & mask) != 0 {
                return locationID & ~mask
            }
        }
        return locationID & 0xFF000000
    }
}

/// Diagnostic connection and driver event.
public struct ConnectionEvent: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case connected
        case disconnected
        case timeout
        case icueConflict
        case hubWarning
        case info

        public func label(in language: AppLanguage = .english) -> String {
            L10n.tr("evt.\(rawValue)", lang: language)
        }
    }

    public let id: UUID
    public let timestamp: Date
    public let deviceName: String
    public let kind: Kind
    public let detail: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        deviceName: String,
        kind: Kind,
        detail: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.deviceName = deviceName
        self.kind = kind
        self.detail = detail
    }
}

/// Recorded key bounce / chatter event from the anti-chatter filter.
public struct ChatterEvent: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let keyCode: UInt16
    public let keyName: String
    public let intervalMs: Double
    public let blocked: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        keyCode: UInt16,
        keyName: String,
        intervalMs: Double,
        blocked: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.keyCode = keyCode
        self.keyName = keyName
        self.intervalMs = intervalMs
        self.blocked = blocked
    }
}

/// Per-key debounce statistics.
public struct KeyChatterStat: Identifiable, Equatable, Sendable {
    public var id: UInt16 { keyCode }
    public let keyCode: UInt16
    public let keyName: String
    public var blockedCount: Int
    public var shortestIntervalMs: Double
    public var lastSeen: Date

    public init(
        keyCode: UInt16,
        keyName: String,
        blockedCount: Int,
        shortestIntervalMs: Double,
        lastSeen: Date = Date()
    ) {
        self.keyCode = keyCode
        self.keyName = keyName
        self.blockedCount = blockedCount
        self.shortestIntervalMs = shortestIntervalMs
        self.lastSeen = lastSeen
    }
}

/// Warning emitted when two wireless 2.4 GHz receivers share the same USB hub.
public struct USBHubWarning: Equatable, Sendable {
    public let hubGroupHex: String
    public let receivers: [String]
    public let locationIDs: [String]

    public init(hubGroupHex: String, receivers: [String], locationIDs: [String]) {
        self.hubGroupHex = hubGroupHex
        self.receivers = receivers
        self.locationIDs = locationIDs
    }
}

// MARK: - Wireless polling cadence

/// Adaptive cadence for the read-only DPI-sync poll.
///
/// The poll used to run every 2 s forever, which on a wireless Bragi mouse
/// means roughly 90 radio wake-ups per minute for a value nobody is looking
/// at. The cadence therefore follows attention: fast while FluxHID is
/// frontmost and the user is active, slower while another app is frontmost,
/// and fully suspended (`nil`) when the display is off or the user is idle —
/// those are the only states in which HID traffic buys nothing.
///
/// Pure value type: the manager feeds it measurements, unit tests feed it
/// fixed values, so the policy is testable without hardware.
public struct PollingCadence: Equatable, Sendable {
    public enum Mode: String, Sendable, Equatable {
        case foregroundActive
        case backgroundActive
        case suspended
    }

    /// Interval while FluxHID is frontmost and the user is active (5 s).
    public var foregroundInterval: TimeInterval
    /// Interval while the user is active but another app is frontmost (20 s).
    public var backgroundInterval: TimeInterval
    /// Input within this many seconds counts as "recently active" (60 s).
    public var foregroundWindow: TimeInterval
    /// No input for longer than this suspends polling entirely (120 s).
    /// Between `foregroundWindow` and this limit, the background interval
    /// applies: the user is still around, just in another app.
    public var suspendAfter: TimeInterval

    public init(
        foregroundInterval: TimeInterval = 5,
        backgroundInterval: TimeInterval = 20,
        foregroundWindow: TimeInterval = 60,
        suspendAfter: TimeInterval = 120
    ) {
        self.foregroundInterval = foregroundInterval
        self.backgroundInterval = backgroundInterval
        self.foregroundWindow = foregroundWindow
        self.suspendAfter = suspendAfter
    }

    public func mode(
        isAppActive: Bool,
        secondsSinceUserInput: TimeInterval,
        isDisplayAwake: Bool
    ) -> Mode {
        guard isDisplayAwake else { return .suspended }
        // An unavailable measurement must never keep a radio awake.
        guard secondsSinceUserInput.isFinite else { return .suspended }
        let idle = max(0, secondsSinceUserInput)
        guard idle <= suspendAfter else { return .suspended }
        if isAppActive, idle <= foregroundWindow {
            return .foregroundActive
        }
        return .backgroundActive
    }

    /// Poll interval for the current state; `nil` means "suspended — do not
    /// touch HID at all".
    public func interval(
        isAppActive: Bool,
        secondsSinceUserInput: TimeInterval,
        isDisplayAwake: Bool
    ) -> TimeInterval? {
        switch mode(
            isAppActive: isAppActive,
            secondsSinceUserInput: secondsSinceUserInput,
            isDisplayAwake: isDisplayAwake
        ) {
        case .foregroundActive:
            return foregroundInterval
        case .backgroundActive:
            return backgroundInterval
        case .suspended:
            return nil
        }
    }
}

/// Per-device battery read cache for the Bragi poll loop.
///
/// `batteryLevel` / `batteryStatus` are the two most expensive properties of
/// a poll: every GET wakes the wireless device's radio. A wireless keyboard's
/// charge changes by roughly one percent per hour, so re-reading it on every
/// tick is pure battery drain. Entries are keyed by device id and expire
/// after `ttl`; a device that is charging is re-read every `chargingTTL`
/// seconds so the UI still climbs promptly.
///
/// Pure value type so the TTL policy is testable without hardware.
public struct BatteryReadCache: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var percent: Int?
        public var status: BatteryStatus
        public var supportsBattery: Bool
        /// `CFAbsoluteTimeGetCurrent()` timestamp of the last real read.
        public var capturedAt: TimeInterval

        public init(percent: Int?, status: BatteryStatus, supportsBattery: Bool, capturedAt: TimeInterval) {
            self.percent = percent
            self.status = status
            self.supportsBattery = supportsBattery
            self.capturedAt = capturedAt
        }
    }

    /// TTL for a discharging/full device (300 s).
    public var ttl: TimeInterval
    /// TTL for a device that reports `.charging` (30 s).
    public var chargingTTL: TimeInterval
    private var entries: [String: Entry]

    public init(ttl: TimeInterval = 300, chargingTTL: TimeInterval = 30) {
        self.ttl = ttl
        self.chargingTTL = chargingTTL
        self.entries = [:]
    }

    public func entry(for deviceID: String) -> Entry? {
        entries[deviceID]
    }

    /// `true` while the stored read is recent enough to reuse. `chargingHint`
    /// lets the caller shorten the TTL from the previously known state even
    /// before the first cached entry exists.
    public func isFresh(_ entry: Entry, now: TimeInterval, chargingHint: Bool = false) -> Bool {
        let limit = (chargingHint || entry.status == .charging) ? chargingTTL : ttl
        return now - entry.capturedAt < limit
    }

    /// Cached battery values while the TTL is valid; `nil` = re-read.
    public func cachedEntry(for deviceID: String, now: TimeInterval, chargingHint: Bool = false) -> Entry? {
        guard let entry = entries[deviceID], isFresh(entry, now: now, chargingHint: chargingHint) else {
            return nil
        }
        return entry
    }

    public mutating func store(_ entry: Entry, for deviceID: String) {
        entries[deviceID] = entry
    }

    public mutating func removeEntry(for deviceID: String) {
        entries.removeValue(forKey: deviceID)
    }

    /// Drops entries for devices that are no longer attached.
    public mutating func retain(deviceIDs: Set<String>) {
        entries = entries.filter { deviceIDs.contains($0.key) }
    }

    public mutating func removeAll() {
        entries.removeAll()
    }
}

/// Coalesces probes that device notifications would otherwise trigger.
///
/// Bragi connection-status notifications are emitted whenever a wireless
/// device wakes or sleeps. Answering each one with a *full metadata* probe
/// (firmware, radio firmware, battery, brightness, mode, …) wakes the device
/// again, which can emit the next notification — a wake loop that keeps a
/// wireless keyboard from ever sleeping. The gate guarantees at most one
/// accepted full probe per group key per `fullProbeInterval`; the caller
/// schedules that one with a trailing delay so a burst collapses into a
/// single probe. DPI-only probes get the same treatment with a short window.
///
/// Pure value type: tests drive `now` explicitly, no hardware needed.
public struct NotificationProbeGate: Equatable, Sendable {
    /// Minimum spacing between accepted full-metadata probes per group (30 s).
    public var fullProbeInterval: TimeInterval
    /// Minimum spacing between accepted DPI-only probes per group (1 s).
    public var fastProbeInterval: TimeInterval

    private var lastFullProbe: [String: TimeInterval]
    private var lastFastProbe: [String: TimeInterval]

    public init(fullProbeInterval: TimeInterval = 30, fastProbeInterval: TimeInterval = 1) {
        self.fullProbeInterval = fullProbeInterval
        self.fastProbeInterval = fastProbeInterval
        self.lastFullProbe = [:]
        self.lastFastProbe = [:]
    }

    /// `true` at most once per `fullProbeInterval` for a group key.
    public mutating func shouldFullProbe(groupKey: String, now: TimeInterval) -> Bool {
        guard isAllowed(lastFullProbe[groupKey], now: now, interval: fullProbeInterval) else { return false }
        lastFullProbe[groupKey] = now
        return true
    }

    /// `true` at most once per `fastProbeInterval` for a group key.
    public mutating func shouldFastProbe(groupKey: String, now: TimeInterval) -> Bool {
        guard isAllowed(lastFastProbe[groupKey], now: now, interval: fastProbeInterval) else { return false }
        lastFastProbe[groupKey] = now
        return true
    }

    /// Drops the remembered windows for a disconnected group.
    public mutating func forget(groupKey: String) {
        lastFullProbe.removeValue(forKey: groupKey)
        lastFastProbe.removeValue(forKey: groupKey)
    }

    public mutating func removeAll() {
        lastFullProbe.removeAll()
        lastFastProbe.removeAll()
    }

    private func isAllowed(_ last: TimeInterval?, now: TimeInterval, interval: TimeInterval) -> Bool {
        guard let last else { return true }
        return now - last >= interval
    }
}
