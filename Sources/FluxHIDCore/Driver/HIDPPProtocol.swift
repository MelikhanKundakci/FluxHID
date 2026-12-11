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
        case deviceName = 0x0005
        case batteryUnified = 0x1004
        case batteryStatus = 0x1000
        case adjustableDpi = 0x2201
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

    // MARK: - DPI decode

    /// Adjustable DPI (0x2201, function 2 `getSensorDpi`):
    /// `[sensorIndex, dpiHi, dpiLo, …]` — DPI is big-endian.
    public static func parseAdjustableDPI(_ message: Message) -> Int? {
        guard message.parameters.count >= 3 else { return nil }
        let dpi = Int(message.parameters[1]) << 8 | Int(message.parameters[2])
        guard (100...30000).contains(dpi) else { return nil }
        return dpi
    }

    /// Adjustable DPI (0x2201, function 3 `setSensorDpi`): `[sensor, hi, lo]`.
    public static func adjustableDPIParameters(sensorIndex: UInt8 = 0, dpi: Int) -> [UInt8] {
        let clamped = min(30000, max(100, dpi))
        return [sensorIndex, UInt8((clamped >> 8) & 0xFF), UInt8(clamped & 0xFF)]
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
