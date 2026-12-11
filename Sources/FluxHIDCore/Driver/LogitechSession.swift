import Foundation

/// Logitech HID++ 2.0 discovery and telemetry (battery, device name).
/// Replaces the "named but dead" driver placeholder for Logitech devices
/// behind Bolt/Unifying receivers and directly connected devices.
final class LogitechSession {
    struct DeviceInfo: Equatable, Sendable {
        let index: UInt8
        let name: String?
        let kind: PeripheralKind
        let batteryPercent: Int?
        let batteryStatusCode: Int?
        let firmware: String?
    }

    private let channel: HIDPPChannel
    let descriptor: HIDDeviceDescriptor
    private var featureCache: [UInt32: UInt8] = [:]
    private var nameCache: [UInt8: String] = [:]
    private var presentIndexes: Set<UInt8> = []
    private var probeCount = 0

    init(channel: HIDPPChannel, descriptor: HIDDeviceDescriptor) {
        self.channel = channel
        self.descriptor = descriptor
    }

    /// Receivers multiplex paired devices on indexes 1…6; directly paired
    /// devices answer on 0xFF.
    var isReceiverLike: Bool {
        let name = descriptor.productName.lowercased()
        let knownReceiverPIDs: Set<UInt16> = [0xC548, 0xC52B, 0xC539, 0xC534, 0xC532, 0xC525, 0xC526, 0xC52F]
        return name.contains("receiver") || name.contains("unifying") || name.contains("bolt")
            || knownReceiverPIDs.contains(descriptor.productID)
    }

    private var candidateIndexes: [UInt8] {
        isReceiverLike ? HIDPPProtocol.receiverDeviceIndexes : [HIDPPProtocol.directDeviceIndex]
    }

    // MARK: - Probe

    func probe() -> [DeviceInfo] {
        probeCount += 1
        let fullScan = probeCount == 1 || probeCount % 8 == 0
        if fullScan {
            presentIndexes = []
        }
        for index in candidateIndexes {
            if fullScan || presentIndexes.contains(index) {
                if isDevicePresent(index) {
                    presentIndexes.insert(index)
                } else {
                    presentIndexes.remove(index)
                }
            }
        }
        return presentIndexes.sorted().compactMap { deviceInfo(index: $0) }
    }

    private func isDevicePresent(_ index: UInt8) -> Bool {
        // Root feature (index 0x00) getFeature(0x0000) answers when a device
        // sits behind this index. Sleeping receivers may miss the first
        // packet, so retry once.
        for attempt in 0..<2 {
            let response = channel.request(
                deviceIndex: index,
                featureIndex: 0x00,
                functionID: 0,
                parameters: [0x00, 0x00],
                timeout: attempt == 0 ? fullScanTimeout : fullScanTimeout + 0.2
            )
            if response != nil { return true }
        }
        return false
    }

    private var fullScanTimeout: TimeInterval { 0.3 }

    private func deviceInfo(index: UInt8) -> DeviceInfo? {
        let name = deviceName(index: index)
        let battery = battery(index: index)
        let kind: PeripheralKind
        let lowered = (name ?? "").lowercased()
        if lowered.contains("mouse") || lowered.contains("mx master") || lowered.contains("mx anywhere")
            || lowered.contains("mx vertical") || lowered.contains("lift") || lowered.contains("ergo") {
            kind = .mouse
        } else if lowered.contains("keyboard") || lowered.contains("mx keys") || lowered.contains("k380")
            || lowered.contains("craft") || lowered.contains("keys") {
            kind = .keyboard
        } else {
            kind = .unknown
        }
        return DeviceInfo(
            index: index,
            name: name,
            kind: kind,
            batteryPercent: battery?.percent,
            batteryStatusCode: battery?.statusCode,
            firmware: nil
        )
    }

    // MARK: - Features

    private func featureIndex(_ feature: HIDPPProtocol.Feature, deviceIndex: UInt8) -> UInt8? {
        let key = (UInt32(deviceIndex) << 16) | UInt32(feature.rawValue)
        if let cached = featureCache[key] { return cached }
        let response = channel.request(
            deviceIndex: deviceIndex,
            featureIndex: 0x00,
            functionID: 0,
            parameters: [UInt8(feature.rawValue & 0xFF), UInt8(feature.rawValue >> 8)],
            timeout: 0.2
        )
        guard let response, let index = HIDPPProtocol.featureIndex(fromRootResponse: response) else {
            return nil
        }
        featureCache[key] = index
        return index
    }

    private func deviceName(index: UInt8) -> String? {
        if let cached = nameCache[index] { return cached }
        guard let feature = featureIndex(.deviceName, deviceIndex: index) else { return nil }
        guard let countResponse = channel.request(
            deviceIndex: index,
            featureIndex: feature,
            functionID: 0,
            timeout: 0.2
        ), let count = countResponse.parameters.first, count > 0 else {
            return nil
        }
        var name = ""
        var offset: UInt8 = 0
        let limit = min(count, 64)
        while offset < limit {
            guard let chunk = channel.request(
                deviceIndex: index,
                featureIndex: feature,
                functionID: 1,
                parameters: [offset],
                timeout: 0.2
            ), let text = HIDPPProtocol.parseDeviceNameChunk(chunk) else {
                break
            }
            name += text
            offset += 16
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        nameCache[index] = trimmed
        return trimmed
    }

    private func battery(index: UInt8) -> HIDPPProtocol.BatteryReading? {
        if let feature = featureIndex(.batteryUnified, deviceIndex: index),
           let response = channel.request(deviceIndex: index, featureIndex: feature, functionID: 1, timeout: 0.25),
           let reading = HIDPPProtocol.parseUnifiedBattery(response) {
            return reading
        }
        if let feature = featureIndex(.batteryStatus, deviceIndex: index),
           let response = channel.request(deviceIndex: index, featureIndex: feature, functionID: 0, timeout: 0.25),
           let reading = HIDPPProtocol.parseLegacyBattery(response) {
            return reading
        }
        return nil
    }
}
