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
        case reportRate = 0x8060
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

    // MARK: - Device name decode

    /// Device Name (0x0005): function 1 returns up to 16 name bytes.
    public static func parseDeviceNameChunk(_ message: Message) -> String? {
        guard !message.parameters.isEmpty else { return nil }
        let bytes = message.parameters.prefix { $0 != 0 }
        guard !bytes.isEmpty else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }
}
