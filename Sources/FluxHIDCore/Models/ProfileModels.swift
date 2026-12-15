// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// RGB lighting effect mode.
public enum RGBEffectKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case hardware
    case solid
    case rainbowWave
    case breathing
    case colorCycle
    case batteryStatus
    case off

    public var id: String { rawValue }

    public var isAnimated: Bool {
        switch self {
        case .rainbowWave, .breathing, .colorCycle:
            return true
        case .hardware, .solid, .batteryStatus, .off:
            return false
        }
    }

    public func displayName(in language: AppLanguage = .english) -> String {
        switch self {
        case .hardware: return L10n.tr("rgb.hardware", lang: language)
        case .solid: return L10n.tr("rgb.solid", lang: language)
        case .rainbowWave: return L10n.tr("rgb.rainbowWave", lang: language)
        case .breathing: return L10n.tr("rgb.breathing", lang: language)
        case .colorCycle: return L10n.tr("rgb.colorCycle", lang: language)
        case .batteryStatus: return L10n.tr("rgb.batteryStatus", lang: language)
        case .off: return L10n.tr("rgb.off", lang: language)
        }
    }
}

/// Lighting configuration stored inside a profile.
public struct RGBConfig: Codable, Equatable, Sendable {
    public var effect: RGBEffectKind
    public var primaryColorHex: String
    public var secondaryColorHex: String
    public var brightnessPercent: Int
    public var speed: Double
    public var syncAllDevices: Bool

    public init(
        effect: RGBEffectKind = .hardware,
        primaryColorHex: String = "#00D4FF",
        secondaryColorHex: String = "#8B5CF6",
        brightnessPercent: Int = 80,
        speed: Double = 1.0,
        syncAllDevices: Bool = true
    ) {
        self.effect = effect
        self.primaryColorHex = primaryColorHex
        self.secondaryColorHex = secondaryColorHex
        self.brightnessPercent = brightnessPercent
        self.speed = speed
        self.syncAllDevices = syncAllDevices
    }
}

/// Editable mouse DPI stage (up to 5 stages + color indicator).
public struct DPIStageConfig: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var dpiX: Int
    public var dpiY: Int
    public var linkXY: Bool
    public var colorHex: String

    public init(
        id: UUID = UUID(),
        name: String,
        dpiX: Int,
        dpiY: Int? = nil,
        linkXY: Bool = true,
        colorHex: String = "#00D4FF"
    ) {
        self.id = id
        self.name = name
        self.dpiX = dpiX
        self.dpiY = dpiY ?? dpiX
        self.linkXY = linkXY
        self.colorHex = colorHex
    }

    public static func defaultStages() -> [DPIStageConfig] {
        [
            DPIStageConfig(name: "Precision", dpiX: 800, colorHex: "#38BDF8"),
            DPIStageConfig(name: "Balanced", dpiX: 1200, colorHex: "#22C55E"),
            DPIStageConfig(name: "Desktop", dpiX: 1600, colorHex: "#A855F7"),
            DPIStageConfig(name: "Fast", dpiX: 2400, colorHex: "#F59E0B"),
            DPIStageConfig(name: "Max", dpiX: 3200, colorHex: "#EF4444")
        ]
    }
}

/// Key-to-key remap rule for macOS virtual key codes.
public struct KeyRemapRule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var fromKeyCode: UInt16
    public var toKeyCode: UInt16
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        fromKeyCode: UInt16,
        toKeyCode: UInt16,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.fromKeyCode = fromKeyCode
        self.toKeyCode = toKeyCode
        self.isEnabled = isEnabled
    }
}

/// Runs a macro when a specific keyboard key is pressed.
public struct KeyMacroBinding: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var fromKeyCode: UInt16
    public var macroID: UUID
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        fromKeyCode: UInt16,
        macroID: UUID,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.fromKeyCode = fromKeyCode
        self.macroID = macroID
        self.isEnabled = isEnabled
    }
}

/// Single step in an executable macro sequence.
public enum MacroStepKind: String, Codable, Sendable, CaseIterable {
    case text
    case keyTap
    case mouseClick
    case mouseMove
    case delayMs

    public func displayName(in language: AppLanguage = .english) -> String {
        L10n.tr("macroStep.\(rawValue)", lang: language)
    }
}

public struct MacroStep: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var kind: MacroStepKind
    public var text: String
    public var keyCode: UInt16
    public var modifiersRaw: UInt64
    public var delayMs: Int

    public init(
        id: UUID = UUID(),
        kind: MacroStepKind,
        text: String = "",
        keyCode: UInt16 = 0,
        modifiersRaw: UInt64 = 0,
        delayMs: Int = 50
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.keyCode = keyCode
        self.modifiersRaw = modifiersRaw
        self.delayMs = delayMs
    }

    public static func text(_ value: String) -> MacroStep {
        MacroStep(kind: .text, text: value)
    }

    public static func keyTap(keyCode: UInt16, modifiers: UInt64 = 0) -> MacroStep {
        MacroStep(kind: .keyTap, keyCode: keyCode, modifiersRaw: modifiers)
    }

    public static func delayMs(_ ms: Int) -> MacroStep {
        MacroStep(kind: .delayMs, delayMs: max(1, ms))
    }

    /// `button`: 0 left, 1 right, 2 middle.
    public static func mouseClick(button: UInt16) -> MacroStep {
        MacroStep(kind: .mouseClick, keyCode: button)
    }

    /// Absolute global screen position, stored as `"x,y"` in `text`.
    public static func mouseMove(x: Int, y: Int) -> MacroStep {
        MacroStep(kind: .mouseMove, text: "\(x),\(y)")
    }
}

/// Named reusable macro.
public struct MacroDefinition: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var steps: [MacroStep]

    public init(id: UUID = UUID(), name: String, steps: [MacroStep] = []) {
        self.id = id
        self.name = name
        self.steps = steps
    }
}

/// Standard system actions mappable to mouse buttons.
public enum MouseButtonAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case passthrough
    case nativeSwipeBack
    case nativeSwipeForward
    case browserBack
    case browserForward
    case missionControl
    case appExpose
    case spaceLeft
    case spaceRight
    case copy
    case paste
    case playPause
    case mute
    case sniperDPI
    case dpiUp
    case dpiDown
    case dpiCycle
    case nextProfile
    case previousProfile
    case showDesktop
    case launchpad
    case spotlight
    case screenshotArea
    case screenshotFull
    case screenshotOptions
    case lockScreen
    case volumeUp
    case volumeDown
    case nextTrack
    case previousTrack
    case brightnessUp
    case brightnessDown
    case closeWindow
    case quitApp
    case fullscreen
    case switchWindow
    case newTab
    case reopenTab
    case cut
    case selectAll
    case undo
    case redo
    case customShortcut
    case openTarget

    public var id: String { rawValue }

    public func displayName(in language: AppLanguage = .english) -> String {
        L10n.tr("mouseAction.\(rawValue)", lang: language)
    }
}

/// Recorded key combination for the `.customShortcut` action.
public struct KeyShortcut: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt16
    /// `CGEventFlags` raw value (command/option/control/shift/function).
    public var modifiers: UInt64

    public init(keyCode: UInt16, modifiers: UInt64 = 0) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// Binding assigned to a mouse button: either a system action or a custom macro.
public struct MouseButtonBinding: Codable, Equatable, Sendable, Hashable {
    public var action: MouseButtonAction
    public var macroID: UUID?
    public var shortcut: KeyShortcut?
    /// Absolute app path, bundle identifier or URL for `.openTarget`.
    public var openTarget: String?

    public init(
        action: MouseButtonAction = .passthrough,
        macroID: UUID? = nil,
        shortcut: KeyShortcut? = nil,
        openTarget: String? = nil
    ) {
        self.action = action
        self.macroID = macroID
        self.shortcut = shortcut
        self.openTarget = openTarget
    }

    public var isMacro: Bool {
        macroID != nil
    }
}

/// Complete profile bundling mouse, keyboard, anti-chatter, remap, and RGB settings.
public struct DeviceProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var linkedAppBundleID: String?

    // Mouse
    public var dpiStages: [DPIStageConfig]
    /// Per-device stage overrides keyed by `PeripheralState.profileKey`.
    /// Empty = use the profile's shared stages.
    public var deviceDPIStages: [String: [DPIStageConfig]]
    public var sniperDPI: Int
    public var preferredPollingRate: PollingRate
    public var angleSnapping: Bool
    public var disableMouseAcceleration: Bool
    public var mouseSensitivity: Double
    public var mouseReverseScroll: Bool
    public var mouseScrollMultiplier: Double
    public var sideButtonBack: MouseButtonBinding
    public var sideButtonForward: MouseButtonBinding
    public var middleButton: MouseButtonBinding
    public var extraButton5: MouseButtonBinding
    public var extraMouseButtons: [Int: MouseButtonBinding]
    public var vendorButtonBindings: [String: MouseButtonBinding]
    /// Per-device sniper DPI override keyed by `PeripheralState.dongleKey`.
    public var deviceSniperDPI: [String: Int]
    /// Per-device button overrides keyed by `PeripheralState.dongleKey`.
    public var deviceMouseBindings: [String: [Int: MouseButtonBinding]]
    /// Explicitly added extra button numbers per device.
    public var deviceExtraButtons: [String: [Int]]
    /// Vendor button bindings per device.
    public var deviceVendorButtonBindings: [String: [String: MouseButtonBinding]]
    public var deviceThumbwheelEnabled: [String: Bool]
    public var deviceThumbwheelTapBindings: [String: MouseButtonBinding]
    /// Per-device firmware sleep timeout in minutes, keyed by
    /// `PeripheralState.profileKey` (`0` = never sleep). This is the only
    /// battery setting that lives in the device itself, so it has to survive
    /// restarts — otherwise the firmware default comes back on every launch.
    public var deviceSleepTimeoutMinutes: [String: Int]

    // Keyboard
    public var antiChatterEnabled: Bool
    public var debounceThresholdMs: Double
    public var perKeyDebounceMs: [UInt16: Double]
    public var swapCommandOption: Bool
    public var capsLockToEscape: Bool
    public var keyRemaps: [KeyRemapRule]
    public var keyMacroBindings: [KeyMacroBinding]

    // Lighting
    public var rgb: RGBConfig

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case linkedAppBundleID
        case dpiStages
        case deviceDPIStages
        case sniperDPI
        case deviceSniperDPI
        case preferredPollingRate
        case angleSnapping
        case disableMouseAcceleration
        case mouseSensitivity
        case mouseReverseScroll
        case mouseScrollMultiplier
        case sideButtonBack
        case sideButtonForward
        case middleButton
        case extraButton5
        case extraMouseButtons
        case vendorButtonBindings
        case deviceMouseBindings
        case deviceExtraButtons
        case deviceVendorButtonBindings
        case deviceThumbwheelEnabled
        case deviceThumbwheelTapBindings
        case deviceSleepTimeoutMinutes
        case antiChatterEnabled
        case debounceThresholdMs
        case perKeyDebounceMs
        case swapCommandOption
        case capsLockToEscape
        case keyRemaps
        case keyMacroBindings
        case rgb
    }

    public init(
        id: UUID = UUID(),
        name: String = "Default",
        linkedAppBundleID: String? = nil,
        dpiStages: [DPIStageConfig] = DPIStageConfig.defaultStages(),
        deviceDPIStages: [String: [DPIStageConfig]] = [:],
        sniperDPI: Int = 400,
        deviceSniperDPI: [String: Int] = [:],
        preferredPollingRate: PollingRate = .hz500,
        angleSnapping: Bool = false,
        disableMouseAcceleration: Bool = true,
        mouseSensitivity: Double = 1.0,
        mouseReverseScroll: Bool = false,
        mouseScrollMultiplier: Double = 1.0,
        sideButtonBack: MouseButtonBinding = MouseButtonBinding(action: .nativeSwipeBack),
        sideButtonForward: MouseButtonBinding = MouseButtonBinding(action: .nativeSwipeForward),
        middleButton: MouseButtonBinding = MouseButtonBinding(action: .passthrough),
        extraButton5: MouseButtonBinding = MouseButtonBinding(action: .passthrough),
        extraMouseButtons: [Int: MouseButtonBinding] = [:],
        vendorButtonBindings: [String: MouseButtonBinding] = [:],
        deviceMouseBindings: [String: [Int: MouseButtonBinding]] = [:],
        deviceExtraButtons: [String: [Int]] = [:],
        deviceVendorButtonBindings: [String: [String: MouseButtonBinding]] = [:],
        deviceThumbwheelEnabled: [String: Bool] = [:],
        deviceThumbwheelTapBindings: [String: MouseButtonBinding] = [:],
        deviceSleepTimeoutMinutes: [String: Int] = [:],
        antiChatterEnabled: Bool = true,
        debounceThresholdMs: Double = 40.0,
        perKeyDebounceMs: [UInt16: Double] = [:],
        swapCommandOption: Bool = false,
        capsLockToEscape: Bool = false,
        keyRemaps: [KeyRemapRule] = [],
        keyMacroBindings: [KeyMacroBinding] = [],
        rgb: RGBConfig = RGBConfig()
    ) {
        self.id = id
        self.name = name
        self.linkedAppBundleID = linkedAppBundleID
        self.dpiStages = dpiStages
        self.deviceDPIStages = deviceDPIStages
        self.sniperDPI = sniperDPI
        self.deviceSniperDPI = deviceSniperDPI
        self.preferredPollingRate = preferredPollingRate
        self.angleSnapping = angleSnapping
        self.disableMouseAcceleration = disableMouseAcceleration
        self.mouseSensitivity = mouseSensitivity
        self.mouseReverseScroll = mouseReverseScroll
        self.mouseScrollMultiplier = mouseScrollMultiplier
        self.sideButtonBack = sideButtonBack
        self.sideButtonForward = sideButtonForward
        self.middleButton = middleButton
        self.extraButton5 = extraButton5
        self.extraMouseButtons = extraMouseButtons
        self.vendorButtonBindings = vendorButtonBindings
        self.deviceMouseBindings = deviceMouseBindings
        self.deviceExtraButtons = deviceExtraButtons
        self.deviceVendorButtonBindings = deviceVendorButtonBindings
        self.deviceThumbwheelEnabled = deviceThumbwheelEnabled
        self.deviceThumbwheelTapBindings = deviceThumbwheelTapBindings
        self.deviceSleepTimeoutMinutes = deviceSleepTimeoutMinutes
        self.antiChatterEnabled = antiChatterEnabled
        self.debounceThresholdMs = debounceThresholdMs
        self.perKeyDebounceMs = perKeyDebounceMs
        self.swapCommandOption = swapCommandOption
        self.capsLockToEscape = capsLockToEscape
        self.keyRemaps = keyRemaps
        self.keyMacroBindings = keyMacroBindings
        self.rgb = rgb
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Default"
        self.linkedAppBundleID = try container.decodeIfPresent(String.self, forKey: .linkedAppBundleID)
        self.dpiStages = try container.decodeIfPresent([DPIStageConfig].self, forKey: .dpiStages) ?? DPIStageConfig.defaultStages()
        self.deviceDPIStages = try container.decodeIfPresent([String: [DPIStageConfig]].self, forKey: .deviceDPIStages) ?? [:]
        self.sniperDPI = try container.decodeIfPresent(Int.self, forKey: .sniperDPI) ?? 400
        self.deviceSniperDPI = try container.decodeIfPresent([String: Int].self, forKey: .deviceSniperDPI) ?? [:]
        self.preferredPollingRate = try container.decodeIfPresent(PollingRate.self, forKey: .preferredPollingRate) ?? .hz500
        self.angleSnapping = try container.decodeIfPresent(Bool.self, forKey: .angleSnapping) ?? false
        self.disableMouseAcceleration = try container.decodeIfPresent(Bool.self, forKey: .disableMouseAcceleration) ?? true
        self.mouseSensitivity = try container.decodeIfPresent(Double.self, forKey: .mouseSensitivity) ?? 1.0
        self.mouseReverseScroll = try container.decodeIfPresent(Bool.self, forKey: .mouseReverseScroll) ?? false
        self.mouseScrollMultiplier = try container.decodeIfPresent(Double.self, forKey: .mouseScrollMultiplier) ?? 1.0
        self.sideButtonBack = try container.decodeIfPresent(MouseButtonBinding.self, forKey: .sideButtonBack) ?? MouseButtonBinding(action: .nativeSwipeBack)
        self.sideButtonForward = try container.decodeIfPresent(MouseButtonBinding.self, forKey: .sideButtonForward) ?? MouseButtonBinding(action: .nativeSwipeForward)
        self.middleButton = try container.decodeIfPresent(MouseButtonBinding.self, forKey: .middleButton) ?? MouseButtonBinding(action: .passthrough)
        let decodedExtra5 = try container.decodeIfPresent(MouseButtonBinding.self, forKey: .extraButton5) ?? MouseButtonBinding(action: .passthrough)
        self.extraButton5 = decodedExtra5
        var decodedExtra = try container.decodeIfPresent([Int: MouseButtonBinding].self, forKey: .extraMouseButtons) ?? [:]
        if decodedExtra[5] == nil && (decodedExtra5.action != .passthrough || decodedExtra5.isMacro) {
            decodedExtra[5] = decodedExtra5
        }
        self.extraMouseButtons = decodedExtra
        self.vendorButtonBindings = try container.decodeIfPresent([String: MouseButtonBinding].self, forKey: .vendorButtonBindings) ?? [:]
        self.deviceMouseBindings = try container.decodeIfPresent([String: [Int: MouseButtonBinding]].self, forKey: .deviceMouseBindings) ?? [:]
        self.deviceExtraButtons = try container.decodeIfPresent([String: [Int]].self, forKey: .deviceExtraButtons) ?? [:]
        self.deviceVendorButtonBindings = try container.decodeIfPresent([String: [String: MouseButtonBinding]].self, forKey: .deviceVendorButtonBindings) ?? [:]
        self.deviceThumbwheelEnabled = try container.decodeIfPresent([String: Bool].self, forKey: .deviceThumbwheelEnabled) ?? [:]
        self.deviceThumbwheelTapBindings = try container.decodeIfPresent([String: MouseButtonBinding].self, forKey: .deviceThumbwheelTapBindings) ?? [:]
        self.deviceSleepTimeoutMinutes = try container.decodeIfPresent([String: Int].self, forKey: .deviceSleepTimeoutMinutes) ?? [:]
        self.antiChatterEnabled = try container.decodeIfPresent(Bool.self, forKey: .antiChatterEnabled) ?? true
        self.debounceThresholdMs = try container.decodeIfPresent(Double.self, forKey: .debounceThresholdMs) ?? 40.0
        self.perKeyDebounceMs = try container.decodeIfPresent([UInt16: Double].self, forKey: .perKeyDebounceMs) ?? [:]
        self.swapCommandOption = try container.decodeIfPresent(Bool.self, forKey: .swapCommandOption) ?? false
        self.capsLockToEscape = try container.decodeIfPresent(Bool.self, forKey: .capsLockToEscape) ?? false
        self.keyRemaps = try container.decodeIfPresent([KeyRemapRule].self, forKey: .keyRemaps) ?? []
        self.keyMacroBindings = try container.decodeIfPresent([KeyMacroBinding].self, forKey: .keyMacroBindings) ?? []
        self.rgb = try container.decodeIfPresent(RGBConfig.self, forKey: .rgb) ?? RGBConfig()
    }

    public func sniperDPI(forKey key: String?) -> Int {
        if let key, let value = deviceSniperDPI[key] { return value }
        return sniperDPI
    }

    public mutating func setSniperDPI(_ value: Int, forKey key: String) {
        deviceSniperDPI[key] = value
    }

    /// Stages shown for a device: its own override or the shared profile set.
    public func dpiStages(forKey key: String) -> [DPIStageConfig] {
        guard let custom = deviceDPIStages[key], !custom.isEmpty else { return dpiStages }
        return custom
    }

    public mutating func setDPIStages(_ stages: [DPIStageConfig], forKey key: String) {
        guard !stages.isEmpty else { return }
        deviceDPIStages[key] = stages
    }

    /// Persisted firmware sleep timeout for a device (`nil` = never set, so
    /// the firmware default stays untouched).
    public func sleepTimeoutMinutes(forKey key: String?) -> Int? {
        guard let key else { return nil }
        return deviceSleepTimeoutMinutes[key]
    }

    public mutating func setSleepTimeoutMinutes(_ minutes: Int?, forKey key: String) {
        if let minutes {
            deviceSleepTimeoutMinutes[key] = minutes
        } else {
            deviceSleepTimeoutMinutes.removeValue(forKey: key)
        }
    }

    public func binding(forMouseButton buttonNumber: Int) -> MouseButtonBinding {
        switch buttonNumber {
        case 2: return middleButton
        case 3: return sideButtonBack
        case 4: return sideButtonForward
        case 5:
            return extraMouseButtons[5] ?? extraButton5
        default:
            return extraMouseButtons[buttonNumber] ?? MouseButtonBinding(action: .passthrough)
        }
    }

    /// Binding for a specific device, falling back to the shared profile.
    public func binding(forMouseButton buttonNumber: Int, deviceKey: String?) -> MouseButtonBinding {
        if let key = deviceKey, let override = deviceMouseBindings[key]?[buttonNumber] {
            return override
        }
        return binding(forMouseButton: buttonNumber)
    }

    public mutating func setBinding(_ binding: MouseButtonBinding, forMouseButton buttonNumber: Int, deviceKey: String) {
        guard buttonNumber >= 2 && buttonNumber <= 31 else { return }
        var overrides = deviceMouseBindings[deviceKey] ?? [:]
        overrides[buttonNumber] = binding
        deviceMouseBindings[deviceKey] = overrides
    }

    public func configuredExtraButtonNumbers(forKey key: String?) -> [Int] {
        guard let key else {
            return configuredExtraButtonNumbers
        }
        var numbers = Set(deviceExtraButtons[key] ?? configuredExtraButtonNumbers)
        if let overrides = deviceMouseBindings[key] {
            numbers.formUnion(overrides.keys.filter { $0 >= 5 })
        }
        return numbers.sorted()
    }

    public mutating func addExtraMouseButton(_ buttonNumber: Int, deviceKey: String) {
        guard buttonNumber >= 5 && buttonNumber <= 31 else { return }
        var buttons = Set(deviceExtraButtons[deviceKey] ?? configuredExtraButtonNumbers)
        buttons.insert(buttonNumber)
        deviceExtraButtons[deviceKey] = buttons.sorted()
        if deviceMouseBindings[deviceKey]?[buttonNumber] == nil {
            var overrides = deviceMouseBindings[deviceKey] ?? [:]
            overrides[buttonNumber] = MouseButtonBinding(action: .passthrough)
            deviceMouseBindings[deviceKey] = overrides
        }
    }

    public mutating func removeExtraMouseButton(_ buttonNumber: Int, deviceKey: String?) {
        if let key = deviceKey {
            var buttons = Set(deviceExtraButtons[key] ?? configuredExtraButtonNumbers)
            buttons.remove(buttonNumber)
            deviceExtraButtons[key] = buttons.sorted()
            if var overrides = deviceMouseBindings[key] {
                overrides.removeValue(forKey: buttonNumber)
                deviceMouseBindings[key] = overrides.isEmpty ? nil : overrides
            }
            return
        }
        removeExtraMouseButton(buttonNumber)
    }

    // MARK: - Vendor buttons per device

    public func thumbwheelEnabled(forKey key: String?) -> Bool {
        guard let key else { return false }
        return deviceThumbwheelEnabled[key] ?? false
    }

    public mutating func setThumbwheelEnabled(_ enabled: Bool, forKey key: String) {
        deviceThumbwheelEnabled[key] = enabled
    }

    public func thumbwheelTapBinding(forKey key: String?) -> MouseButtonBinding {
        guard let key, let binding = deviceThumbwheelTapBindings[key] else {
            return MouseButtonBinding(action: .passthrough)
        }
        return binding
    }

    public mutating func setThumbwheelTapBinding(_ binding: MouseButtonBinding, forKey key: String) {
        deviceThumbwheelTapBindings[key] = binding
    }

    public func vendorBinding(for key: String, deviceKey: String?) -> MouseButtonBinding {
        if let deviceKey, let override = deviceVendorButtonBindings[deviceKey]?[key] {
            return override
        }
        return vendorButtonBindings[key] ?? MouseButtonBinding(action: .passthrough)
    }

    public mutating func setVendorBinding(_ binding: MouseButtonBinding, for key: String, deviceKey: String) {
        var overrides = deviceVendorButtonBindings[deviceKey] ?? [:]
        overrides[key] = binding
        deviceVendorButtonBindings[deviceKey] = overrides
    }

    public mutating func removeVendorBinding(for key: String, deviceKey: String?) {
        guard let deviceKey else {
            vendorButtonBindings.removeValue(forKey: key)
            return
        }
        var overrides = deviceVendorButtonBindings[deviceKey] ?? [:]
        overrides.removeValue(forKey: key)
        deviceVendorButtonBindings[deviceKey] = overrides.isEmpty ? nil : overrides
    }

    public mutating func setBinding(_ binding: MouseButtonBinding, forMouseButton buttonNumber: Int) {
        switch buttonNumber {
        case 2: middleButton = binding
        case 3: sideButtonBack = binding
        case 4: sideButtonForward = binding
        case 5:
            extraButton5 = binding
            extraMouseButtons[5] = binding
        default:
            if buttonNumber >= 5 && buttonNumber <= 31 {
                extraMouseButtons[buttonNumber] = binding
            }
        }
    }

    public mutating func removeExtraMouseButton(_ buttonNumber: Int) {
        guard buttonNumber >= 5 else { return }
        extraMouseButtons.removeValue(forKey: buttonNumber)
        if buttonNumber == 5 {
            extraButton5 = MouseButtonBinding(action: .passthrough)
        }
    }

    public var configuredExtraButtonNumbers: [Int] {
        extraMouseButtons.keys.filter { $0 >= 5 && $0 <= 31 }.sorted()
    }

    public mutating func sanitize() {
        debounceThresholdMs = min(120.0, max(0.0, debounceThresholdMs))
        mouseSensitivity = min(3.0, max(0.2, mouseSensitivity))
        mouseScrollMultiplier = min(5.0, max(0.5, mouseScrollMultiplier))
        sniperDPI = min(18000, max(200, sniperDPI))
        rgb.brightnessPercent = min(100, max(0, rgb.brightnessPercent))
        rgb.speed = min(2.0, max(0.1, rgb.speed))
        if dpiStages.isEmpty {
            dpiStages = DPIStageConfig.defaultStages()
        } else {
            dpiStages = dpiStages.map { stage in
                var s = stage
                s.dpiX = min(18000, max(200, s.dpiX))
                s.dpiY = s.linkXY ? s.dpiX : min(18000, max(200, s.dpiY))
                return s
            }
        }
        for key in deviceSniperDPI.keys {
            if let value = deviceSniperDPI[key] {
                deviceSniperDPI[key] = min(18000, max(200, value))
            }
        }
        for key in deviceDPIStages.keys {
            guard var stages = deviceDPIStages[key], !stages.isEmpty else { continue }
            stages = stages.map { stage in
                var s = stage
                s.dpiX = min(18000, max(200, s.dpiX))
                s.dpiY = s.linkXY ? s.dpiX : min(18000, max(200, s.dpiY))
                return s
            }
            deviceDPIStages[key] = stages
        }
        for key in deviceSleepTimeoutMinutes.keys {
            if let value = deviceSleepTimeoutMinutes[key] {
                deviceSleepTimeoutMinutes[key] = min(120, max(0, value))
            }
        }
    }

    public static func defaultStarterProfiles() -> [DeviceProfile] {
        let def = DeviceProfile(name: "Default")
        let gaming = DeviceProfile(
            name: "Gaming",
            dpiStages: [
                DPIStageConfig(name: "Sniper", dpiX: 400, colorHex: "#38BDF8"),
                DPIStageConfig(name: "Low", dpiX: 800, colorHex: "#22C55E"),
                DPIStageConfig(name: "Mid", dpiX: 1600, colorHex: "#A855F7"),
                DPIStageConfig(name: "Flick", dpiX: 2400, colorHex: "#F59E0B"),
                DPIStageConfig(name: "High", dpiX: 3200, colorHex: "#EF4444")
            ],
            sniperDPI: 400,
            preferredPollingRate: .hz500,
            disableMouseAcceleration: true,
            antiChatterEnabled: true,
            debounceThresholdMs: 35.0,
            rgb: RGBConfig(effect: .rainbowWave, primaryColorHex: "#00D4FF", secondaryColorHex: "#8B5CF6", brightnessPercent: 90, speed: 1.0)
        )
        let work = DeviceProfile(
            name: "Work",
            preferredPollingRate: .hz250,
            disableMouseAcceleration: false,
            antiChatterEnabled: true,
            debounceThresholdMs: 45.0,
            rgb: RGBConfig(effect: .solid, primaryColorHex: "#FFE4B5", secondaryColorHex: "#00D4FF", brightnessPercent: 45, speed: 1.0)
        )
        return [def, gaming, work]
    }
}

/// Pure decisions for keeping the active profile and the attached hardware
/// in sync after a cold start.
///
/// Device-side settings (DPI, polling rate) live in the device, while the
/// profile is what the UI shows. When they diverge the UI lies — but blindly
/// re-writing the profile value on every launch is worse: it would reset a
/// deliberate device-side choice. So the manager only writes when there is a
/// real mismatch, and the polling-rate case is surfaced instead of forced
/// (1000 Hz on a wireless mouse is a battery decision, not a bug).
public enum DeviceProfileSync {
    /// Stage index whose profile DPI should be re-applied, or `nil` when the
    /// device already reports the expected values (no write, no mode switch).
    public static func dpiStageToReassert(
        device: PeripheralState,
        stages: [DPIStageConfig]
    ) -> Int? {
        guard device.capabilities.supportsDPI, !stages.isEmpty, let currentX = device.dpiX else {
            return nil
        }
        let index = min(max(0, device.activeDpiStage ?? 0), stages.count - 1)
        let stage = stages[index]
        let expectedY = stage.linkXY ? stage.dpiX : stage.dpiY
        let currentY = device.dpiY ?? currentX
        guard currentX != stage.dpiX || currentY != expectedY else { return nil }
        return index
    }

    /// `true` when the hardware reports a polling rate other than the one the
    /// profile asks for. Input latency is directly tied to this (125 Hz =
    /// 8 ms, 1000 Hz = 1 ms), so it is worth showing — but not worth forcing.
    public static func pollingRateMismatch(
        deviceRate: PollingRate?,
        preferred: PollingRate
    ) -> Bool {
        guard let deviceRate else { return false }
        return deviceRate != preferred
    }
}
