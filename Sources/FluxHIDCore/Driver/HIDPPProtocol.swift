// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Pure-Swift encoder/decoder for Logitech HID++ 2.0 (short/long reports).
///
/// Report layout: `[reportID, deviceIndex, featureIndex, functionID<<4 | swID, params…]`
/// - `0x10` short report, 3 parameter bytes
/// - `0x11` long report, 16 parameter bytes
/// Requests use swID 1…15; notifications use swID 0.
public enum HIDPPProtocol {
    public static let shortReportID: UInt8 = 0x10
    public static let longReportID: UInt8 = 0x11
    public static let shortReportLength = 7
    public static let longReportLength = 20

    /// Directly connected device (Bluetooth / wired), not behind a receiver.
    public static let directDeviceIndex: UInt8 = 0xFF
    /// Receiver device indexes 1…6.
    public static let receiverDeviceIndexes: [UInt8] = [1, 2, 3, 4, 5, 6]

    public enum Feature: UInt16 {
        case root = 0x0000
        case featureSet = 0x0001
        case deviceName = 0x0005
        case batteryUnified = 0x1004
        case batteryStatus = 0x1000
        case adjustableDpi = 0x2201
        case backlight = 0x1982
        case smartShiftEnhanced = 0x2111
        case smartShift = 0x2110
        case reportRate = 0x8060
        case extendedReportRate = 0x8061
        case deviceInformation = 0x0003
        case thumbwheel = 0x2150
    }

    public struct Message: Equatable, Sendable {
        public let deviceIndex: UInt8
        public let featureIndex: UInt8
        public let functionID: UInt8
        public let softwareID: UInt8
        public let parameters: [UInt8]

        public init(deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, softwareID: UInt8, parameters: [UInt8]) {
            self.deviceIndex = deviceIndex
            self.featureIndex = featureIndex
            self.functionID = functionID
            self.softwareID = softwareID
            self.parameters = parameters
        }

        public var isNotification: Bool { softwareID == 0 }
    }

    // MARK: - Build

    public static func buildRequest(
        deviceIndex: UInt8,
        featureIndex: UInt8,
        functionID: UInt8,
        softwareID: UInt8,
        parameters: [UInt8] = []
    ) -> [UInt8] {
        let payload = Array(parameters.prefix(16))
        let useLong = payload.count > 3
        let reportID = useLong ? longReportID : shortReportID
        let capacity = useLong ? 16 : 3
        var bytes = [UInt8](repeating: 0, count: 4 + capacity)
        bytes[0] = reportID
        bytes[1] = deviceIndex
        bytes[2] = featureIndex
        // Byte 3: function ID in the high nibble, software ID in the low nibble.
        bytes[3] = ((functionID & 0x0F) << 4) | (softwareID & 0x0F)
        for (index, byte) in payload.enumerated() {
            bytes[4 + index] = byte
        }
        return bytes
    }

    // MARK: - Parse

    /// Parses a raw report (with or without its report-ID prefix).
    public static func parse(_ report: [UInt8]) -> Message? {
        guard report.count >= 4 else { return nil }
        var bytes = report
        if bytes[0] == shortReportID || bytes[0] == longReportID {
            bytes.removeFirst()
        }
        guard bytes.count >= 3 else { return nil }
        let deviceIndex = bytes[0]
        let featureIndex = bytes[1]
        let functionAndSw = bytes[2]
        let parameters = Array(bytes.dropFirst(3))
        return Message(
            deviceIndex: deviceIndex,
            featureIndex: featureIndex,
            functionID: (functionAndSw >> 4) & 0x0F,
            softwareID: functionAndSw & 0x0F,
            parameters: parameters
        )
    }

    /// Feature IDs travel big-endian in getFeature requests.
    public static func featureIDBytes(_ id: UInt16) -> [UInt8] {
        [UInt8(id >> 8), UInt8(id & 0xFF)]
    }

    // MARK: - Feature helpers

    /// Feature index for a feature ID, from a root `getFeature` response.
    public static func featureIndex(fromRootResponse message: Message) -> UInt8? {
        guard let first = message.parameters.first else { return nil }
        return first == 0 ? nil : first
    }

    // MARK: - Battery decode

    public struct BatteryReading: Equatable, Sendable {
        public let percent: Int
        /// 0 discharging, 1 charging, 2 full, 3 error (HID++ unified codes).
        public let statusCode: Int

        public init(percent: Int, statusCode: Int) {
            self.percent = percent
            self.statusCode = statusCode
        }
    }

    /// Unified Battery (0x1004, function 1 `getStatus`): level, status.
    public static func parseUnifiedBattery(_ message: Message) -> BatteryReading? {
        guard message.parameters.count >= 2 else { return nil }
        let level = Int(message.parameters[0])
        guard (0...100).contains(level) else { return nil }
        return BatteryReading(percent: level, statusCode: Int(message.parameters[1]))
    }

    /// Legacy Battery Status (0x1000, function 0): level, next, status, power.
    public static func parseLegacyBattery(_ message: Message) -> BatteryReading? {
        guard message.parameters.count >= 3 else { return nil }
        let level = Int(message.parameters[0])
        guard (0...100).contains(level) else { return nil }
        return BatteryReading(percent: level, statusCode: Int(message.parameters[2]))
    }

    // MARK: - Feature set (0x0001)

    /// featureSet fn 0: number of table entries (root at index 0 excluded).
    public static func parseFeatureSetCount(_ message: Message) -> Int? {
        guard let first = message.parameters.first else { return nil }
        return Int(first)
    }

    /// featureSet fn 1: `[idHi, idLo, type, version, …]`.
    public static func parseFeatureSetEntry(_ message: Message) -> (id: UInt16, version: UInt8)? {
        let params = message.parameters
        guard params.count >= 2 else { return nil }
        let id = UInt16(params[0]) << 8 | UInt16(params[1])
        let version = params.count >= 4 ? params[3] : 0
        return (id, version)
    }

    // MARK: - DPI decode

    /// Adjustable DPI (0x2201, function 2 `getSensorDpi`):
    /// `[sensorIndex, dpiHi, dpiLo, …]` — DPI is big-endian.
    public static func parseAdjustableDPI(_ message: Message) -> Int? {
        guard message.parameters.count >= 3 else { return nil }
        let dpi = Int(message.parameters[1]) << 8 | Int(message.parameters[2])
        guard (100...30000).contains(dpi) else { return nil }
        return dpi
    }

    /// Adjustable DPI (0x2201, function 1 `getSensorDpiList`).
    /// `[sensorEcho, word0Hi, word0Lo, …, 0x0000]` — big-endian words.
    /// A word whose top three bits are `0b111` is a range marker: the low
    /// 13 bits are the step between the preceding literal and the next one.
    public static func parseDPIList(_ message: Message) -> [Int]? {
        let params = message.parameters
        guard params.count >= 3 else { return nil }
        var words: [UInt16] = []
        var i = 1
        while i + 1 < params.count {
            let word = UInt16(params[i]) << 8 | UInt16(params[i + 1])
            i += 2
            if word == 0 { break }
            words.append(word)
        }
        guard !words.isEmpty else { return nil }

        var values: [Int] = []
        var lastLiteral: Int?
        var index = 0
        while index < words.count && values.count < 1000 {
            let word = words[index]
            if (word & 0xE000) == 0xE000 {
                let step = Int(word & 0x1FFF)
                if step > 0, let start = lastLiteral, index + 1 < words.count {
                    let endWord = words[index + 1]
                    if (endWord & 0xE000) != 0xE000 {
                        let end = Int(endWord)
                        if end >= start {
                            var value = start
                            while value <= end && values.count < 1000 {
                                values.append(value)
                                value += step
                            }
                            if let last = values.last, last != end {
                                values.append(end)
                            }
                            lastLiteral = end
                            index += 2
                            continue
                        }
                    }
                }
                index += 1
                continue
            }
            let value = Int(word)
            values.append(value)
            lastLiteral = value
            index += 1
        }
        guard !values.isEmpty else { return nil }
        return Array(Set(values)).sorted()
    }

    /// Adjustable DPI (0x2201, function 3 `setSensorDpi`): `[sensor, hi, lo]`.
    public static func adjustableDPIParameters(sensorIndex: UInt8 = 0, dpi: Int) -> [UInt8] {
        let clamped = min(30000, max(100, dpi))
        return [sensorIndex, UInt8((clamped >> 8) & 0xFF), UInt8(clamped & 0xFF)]
    }

    // MARK: - Backlight decode (0x1982)

    public struct BacklightInfo: Equatable, Sendable {
        public let levelCount: Int
        public let level: Int

        public init(levelCount: Int, level: Int) {
            self.levelCount = levelCount
            self.level = level
        }

        /// Maps the hardware level onto 0…100 (level 0 = off).
        public var percent: Int {
            guard levelCount > 1 else { return level > 0 ? 100 : 0 }
            return min(100, max(0, Int((Double(level) / Double(levelCount - 1) * 100).rounded())))
        }

        /// Hardware level for a requested percentage.
        public func level(forPercent percent: Int) -> Int {
            guard levelCount > 1 else { return percent > 0 ? 1 : 0 }
            let clamped = min(100, max(0, percent))
            return min(levelCount - 1, Int((Double(clamped) / 100.0 * Double(levelCount - 1)).rounded()))
        }
    }

    /// Backlight (0x1982, fn 2 `getBacklightInfo`):
    /// `[levelCount, currentLevel, status, effect, …]`.
    public static func parseBacklightInfo(_ message: Message) -> BacklightInfo? {
        guard message.parameters.count >= 2 else { return nil }
        let count = Int(message.parameters[0])
        let level = Int(message.parameters[1])
        guard count >= 1, level < count else { return nil }
        return BacklightInfo(levelCount: count, level: level)
    }

    /// Backlight (0x1982, fn 1 `setBacklightConfig`), read-modify-write.
    /// `config` is the 16-byte reply of fn 0; durations/options/effect are
    /// preserved, only enabled/mode/level change.
    public static func backlightConfigParameters(config: [UInt8], level: Int, levelCount: Int) -> [UInt8] {
        var params = [UInt8](repeating: 0, count: 16)
        let clampedCount = max(2, levelCount)
        let clampedLevel = min(clampedCount - 1, max(0, level))
        params[0] = clampedLevel > 0 ? 1 : 0
        let options = (config.count >= 2 ? config[1] : 0) & 0x07
        // Mode 3 = permanent manual (software holds the level).
        params[1] = options | (3 << 3)
        params[2] = 0xFF // keep current effect
        params[3] = UInt8(clampedLevel)
        if config.count >= 14 {
            params[4] = config[6]
            params[5] = config[7]
            params[6] = config[8]
            params[7] = config[9]
            params[8] = config[10]
            params[9] = config[11]
            params[10] = config[12]
            params[11] = config[13]
        }
        return params
    }

    // MARK: - Thumbwheel (0x2150)

    public struct ThumbwheelInfo: Equatable, Sendable {
        public let nativeResolution: Int
        public let divertedResolution: Int
        public let invertedDefault: Bool
        public let capabilities: Int
    }

    public struct ThumbwheelEvent: Equatable, Sendable {
        public let rotation: Int
        public let singleTap: Bool
        public let touch: Bool
        public let rotationStatus: Int
    }

    public struct ThumbwheelStatus: Equatable, Sendable {
        public let diverted: Bool
        public let inverted: Bool
    }

    /// 0x2150 fn 0: native/diverted resolution, direction flag, capabilities, time unit.
    public static func parseThumbwheelInfo(_ message: Message) -> ThumbwheelInfo? {
        let p = message.parameters
        guard p.count >= 8 else { return nil }
        let native = Int(p[0]) << 8 | Int(p[1])
        let diverted = Int(p[2]) << 8 | Int(p[3])
        let inverted = (p[4] & 0x01) == 0 // bit 0 = positive when right/front, 0 = left/back
        let capabilities = Int(p[5] & 0x0F)
        guard native > 0 || diverted > 0 else { return nil }
        return ThumbwheelInfo(
            nativeResolution: native,
            divertedResolution: diverted,
            invertedDefault: inverted,
            capabilities: capabilities
        )
    }

    /// 0x2150 fn 1: `[reportingMode, flags]`.
    public static func parseThumbwheelStatus(_ message: Message) -> ThumbwheelStatus? {
        let p = message.parameters
        guard p.count >= 2, p[0] <= 1 else { return nil }
        return ThumbwheelStatus(diverted: p[0] == 1, inverted: (p[1] & 0x01) != 0)
    }

    /// 0x2150 event fn 0: `[rotationHi, rotationLo, timeHi, timeLo, status, flags]`.
    public static func parseThumbwheelEvent(_ message: Message) -> ThumbwheelEvent? {
        let p = message.parameters
        guard p.count >= 6 else { return nil }
        let raw = UInt16(p[0]) << 8 | UInt16(p[1])
        let rotation = Int(Int16(bitPattern: raw))
        let flags = p[5]
        return ThumbwheelEvent(
            rotation: rotation,
            singleTap: (flags & 0x08) != 0,
            touch: (flags & 0x02) != 0,
            rotationStatus: Int(p[4])
        )
    }

    public static func thumbwheelReportingParameters(diverted: Bool, inverted: Bool) -> [UInt8] {
        [diverted ? 0x01 : 0x00, inverted ? 0x01 : 0x00, 0x00]
    }

    // MARK: - SmartShift (0x2111 / 0x2110)

    public struct SmartShiftStatus: Equatable, Sendable {
        public let mode: Int
        public let threshold: Int
        public let torque: Int?
        public let supportsTorque: Bool
    }

    /// smartShiftEnhanced fn 1: `[mode, autoDisengage, tunableTorque]`.
    public static func parseSmartShiftEnhancedStatus(_ message: Message) -> SmartShiftStatus? {
        let p = message.parameters
        guard p.count >= 2, (1...2).contains(Int(p[0])) else { return nil }
        let torque = p.count >= 3 ? Int(p[2]) : nil
        return SmartShiftStatus(mode: Int(p[0]), threshold: Int(p[1]), torque: torque, supportsTorque: torque != nil)
    }

    /// Legacy smartShift fn 0: `[mode, autoDisengage, autoDisengageDefault]`.
    public static func parseSmartShiftStatus(_ message: Message) -> SmartShiftStatus? {
        let p = message.parameters
        guard p.count >= 2, (1...2).contains(Int(p[0])) else { return nil }
        return SmartShiftStatus(mode: Int(p[0]), threshold: Int(p[1]), torque: nil, supportsTorque: false)
    }

    /// smartShiftEnhanced fn 0: `[capabilities, defaultThreshold, defaultTorque, maxForce]`.
    public static func parseSmartShiftEnhancedCapabilities(_ message: Message) -> Bool? {
        guard let first = message.parameters.first else { return nil }
        return (first & 0x01) != 0
    }

    // MARK: - Device information (0x0003)

    public struct DeviceIdentity: Equatable, Sendable {
        public let entityCount: Int
        public let modelID: String?
    }

    /// deviceInformation fn 0: entity count and application PIDs.
    public static func parseDeviceIdentity(_ message: Message) -> DeviceIdentity? {
        let p = message.parameters
        guard p.count >= 13 else { return nil }
        let pids = [
            UInt16(p[7]) << 8 | UInt16(p[8]),
            UInt16(p[9]) << 8 | UInt16(p[10]),
            UInt16(p[11]) << 8 | UInt16(p[12])
        ]
        let model = pids.first { $0 != 0 }.map { String(format: "0x%04X", $0) }
        return DeviceIdentity(entityCount: Int(p[0]), modelID: model)
    }

    /// deviceInformation fn 1: firmware entity `[type, prefix(3), version(2), build(2), …]`.
    public static func parseFirmwareEntity(_ message: Message) -> String? {
        let p = message.parameters
        guard p.count >= 8 else { return nil }
        let prefix = String(bytes: p[1...3], encoding: .utf8) ?? ""
        let version = decodeBCD(UInt16(p[4]) << 8 | UInt16(p[5]))
        let build = decodeBCD(UInt16(p[6]) << 8 | UInt16(p[7]))
        return "\(prefix)\(version / 100).\(version % 100).\(build)"
    }

    private static func decodeBCD(_ value: UInt16) -> Int {
        let v = Int(value)
        func nibble(_ raw: Int) -> Int { raw < 10 ? raw : 0 }
        let d1 = nibble((v >> 12) & 0xF)
        let d2 = nibble((v >> 8) & 0xF)
        let d3 = nibble((v >> 4) & 0xF)
        let d4 = nibble(v & 0xF)
        return d1 * 1000 + d2 * 100 + d3 * 10 + d4
    }

    // MARK: - Report rate (0x8060)

    /// The wire value is the report interval in milliseconds (1…8).
    /// Returns whole hertz only (1000, 500, 250, 125); fractional matches
    /// are not representable in `PollingRate`.
    public static func reportRateHz(fromMilliseconds ms: UInt8?) -> Int? {
        guard let ms, (1...8).contains(Int(ms)), 1000 % Int(ms) == 0 else { return nil }
        return 1000 / Int(ms)
    }

    public static func reportRateMilliseconds(forHz hz: Int) -> UInt8? {
        guard hz > 0, 1000 % hz == 0 else { return nil }
        let ms = 1000 / hz
        return (1...8).contains(ms) ? UInt8(ms) : nil
    }

    /// Bit `n` of the list names the interval `n + 1` ms.
    public static func supportsReportRate(_ list: UInt8?, milliseconds: UInt8) -> Bool {
        guard let list, (1...8).contains(Int(milliseconds)) else { return false }
        return (list & (1 << (milliseconds - 1))) != 0
    }

    // MARK: - Extended report rate (0x8061)

    /// Extended list/rate masks use bit 0 = 125 Hz … bit 6 = 8000 Hz; only
    /// whole values our `PollingRate` can represent are returned.
    public static func extendedReportRateHz(fromMaskByte mask: UInt8?) -> [Int] {
        guard let mask else { return [] }
        let rates = [125, 250, 500, 1000, 2000, 4000, 8000]
        return rates.enumerated().compactMap { index, hz in
            (mask & (1 << index)) != 0 ? hz : nil
        }
    }

    public static func extendedReportRateDiscriminant(forHz hz: Int) -> UInt8? {
        switch hz {
        case 125: return 0
        case 250: return 1
        case 500: return 2
        case 1000: return 3
        case 2000: return 4
        case 4000: return 5
        case 8000: return 6
        default: return nil
        }
    }

    public static func extendedReportRateHz(fromDiscriminant value: UInt8?) -> Int? {
        guard let value else { return nil }
        let rates = [125, 250, 500, 1000, 2000, 4000, 8000]
        guard Int(value) < rates.count else { return nil }
        return rates[Int(value)]
    }

    // MARK: - Device name decode

    /// Device Name (0x0005): function 1 returns up to 16 name bytes.
    public static func parseDeviceNameChunk(_ message: Message) -> String? {
        guard !message.parameters.isEmpty else { return nil }
        let bytes = message.parameters.prefix { $0 != 0 }
        guard !bytes.isEmpty else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }
}
