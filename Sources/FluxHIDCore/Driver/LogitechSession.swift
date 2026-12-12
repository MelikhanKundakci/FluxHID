// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
        let dpi: Int?
        let dpiMin: Int?
        let dpiMax: Int?
        let brightnessPercent: Int?
        let pollingRate: Int?
        let modelID: String?
        let smartShiftMode: SmartShiftMode?
        let smartShiftThreshold: Int?
        let smartShiftTorque: Int?
        let supportsSmartShift: Bool
        let supportsTunableTorque: Bool
        let supportsThumbwheel: Bool
    }

    private let channel: HIDPPChannel
    let descriptor: HIDDeviceDescriptor
    private var featureCache: [UInt32: UInt8] = [:]
    /// Per-device feature IDs from the 0x0001 table. Immutable per connection.
    private var featureTable: [UInt8: [UInt16]] = [:]
    private var pendingFeatureLogs: [(UInt8, [UInt16])] = []
    private var nameCache: [UInt8: String] = [:]
    private var dpiCache: [UInt8: Int] = [:]
    private var dpiListCache: [UInt8: [Int]] = [:]
    private var backlightLevels: [UInt8: Int] = [:]
    private var brightnessCache: [UInt8: Int] = [:]
    private var identityCache: [UInt8: (modelID: String?, firmware: String?)] = [:]
    private var smartShiftFeatureByDevice: [UInt8: UInt16] = [:]
    private var torqueSupportByDevice: [UInt8: Bool] = [:]
    private var thumbwheelInfoCache: [UInt8: HIDPPProtocol.ThumbwheelInfo] = [:]
    private var thumbwheelOriginalStatus: [UInt8: HIDPPProtocol.ThumbwheelStatus] = [:]
    private var thumbwheelInverted: [UInt8: Bool] = [:]
    private var thumbwheelDiverted: Set<UInt8> = []
    private let thumbwheelLock = NSLock()
    private var presentIndexes: Set<UInt8> = []
    private var missCounts: [UInt8: Int] = [:]
    private var probeCount = 0
    /// Bolt/Unifying devices sleep aggressively; the first request wakes the
    /// paired device and can take several seconds. Once anything answered,
    /// follow-up requests are fast.
    private var isAwake = false

    /// User-initiated writes: the device is awake because a button was just
    /// pressed, so never block the serialized queue for the full wake-up
    /// timeout (that made rapid DPI cycling feel laggy).
    private func writeRequest(
        deviceIndex: UInt8,
        featureIndex: UInt8,
        functionID: UInt8,
        parameters: [UInt8] = []
    ) -> HIDPPProtocol.Message? {
        let response = channel.request(
            deviceIndex: deviceIndex,
            featureIndex: featureIndex,
            functionID: functionID,
            parameters: parameters,
            timeout: 1.5
        )
        if response != nil { isAwake = true }
        return response
    }

    private func request(
        deviceIndex: UInt8,
        featureIndex: UInt8,
        functionID: UInt8,
        parameters: [UInt8] = []
    ) -> HIDPPProtocol.Message? {
        let timeout: TimeInterval = isAwake ? 2.0 : 8.0
        let response = channel.request(
            deviceIndex: deviceIndex,
            featureIndex: featureIndex,
            functionID: functionID,
            parameters: parameters,
            timeout: timeout
        )
        if response != nil { isAwake = true }
        return response
    }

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
        let fullScan = probeCount == 1 || probeCount % 6 == 0
        let candidates = candidateIndexes

        if fullScan {
            let found = channel.scanPresence(candidates, timeout: 8.0)
            if !found.isEmpty { isAwake = true }
            if !found.isEmpty {
                for index in candidates {
                    if found.contains(index) {
                        presentIndexes.insert(index)
                        missCounts[index] = 0
                    } else if presentIndexes.contains(index) {
                        let misses = (missCounts[index] ?? 0) + 1
                        missCounts[index] = misses
                        if misses >= 3 {
                            presentIndexes.remove(index)
                            missCounts[index] = 0
                        }
                    }
                }
            }
        } else if !presentIndexes.isEmpty {
            // Cheap refresh of known devices (short window, burst).
            let known = Array(presentIndexes)
            let found = channel.scanPresence(known, timeout: isAwake ? 2.0 : 8.0)
            if !found.isEmpty { isAwake = true }
            for index in known where !found.contains(index) {
                let misses = (missCounts[index] ?? 0) + 1
                missCounts[index] = misses
                if misses >= 3 {
                    presentIndexes.remove(index)
                    missCounts[index] = 0
                }
            }
            for index in found { missCounts[index] = 0 }
        }

        if isAwake {
            for index in presentIndexes where featureTable[index] == nil {
                _ = ensureFeatureTable(index: index)
            }
        }

        let infos = presentIndexes.sorted().compactMap { deviceInfo(index: $0) }
        if infos.isEmpty && !isAwake { isAwake = false }
        return infos
    }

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
        let dpiValues = kind == .mouse ? deviceDPIValues(index: index) : nil
        let identity = deviceIdentity(index: index)
        let smartShift = kind == .mouse ? smartShiftStatus(index: index) : nil
        let thumbwheel = kind == .mouse ? thumbwheelInfo(index: index) : nil
        return DeviceInfo(
            index: index,
            name: name,
            kind: kind,
            batteryPercent: battery?.percent,
            batteryStatusCode: battery?.statusCode,
            firmware: identity.firmware,
            dpi: kind == .mouse ? deviceDPI(index: index) : nil,
            dpiMin: dpiValues?.first,
            dpiMax: dpiValues?.last,
            brightnessPercent: kind == .keyboard ? deviceBacklight(index: index) : nil,
            pollingRate: kind == .mouse ? deviceReportRate(index: index) : nil,
            modelID: identity.modelID,
            smartShiftMode: smartShift.flatMap { SmartShiftMode(rawValue: $0.mode) },
            smartShiftThreshold: smartShift?.threshold,
            smartShiftTorque: smartShift?.torque,
            supportsSmartShift: smartShift != nil,
            supportsTunableTorque: smartShift?.supportsTorque ?? false,
            supportsThumbwheel: thumbwheel != nil
        )
    }

    /// Adjustable DPI (0x2201). Reads sensor 0; cached until the device
    /// reports a new value on the next probe.
    private func deviceDPI(index: UInt8) -> Int? {
        guard let feature = featureIndex(.adjustableDpi, deviceIndex: index),
              let response = request(deviceIndex: index, featureIndex: feature, functionID: 2, parameters: [0x00, 0x00, 0x00]),
              let dpi = HIDPPProtocol.parseAdjustableDPI(response) else {
            return dpiCache[index]
        }
        dpiCache[index] = dpi
        return dpi
    }

    /// Writes sensor 0 DPI. Returns true when the device acknowledged.
    func setDPI(deviceIndex: UInt8, dpi: Int) -> Bool {
        guard let feature = featureIndex(.adjustableDpi, deviceIndex: deviceIndex) else { return false }
        let ok = writeRequest(
            deviceIndex: deviceIndex,
            featureIndex: feature,
            functionID: 3,
            parameters: HIDPPProtocol.adjustableDPIParameters(dpi: dpi)
        ) != nil
        if ok {
            dpiCache[deviceIndex] = min(30000, max(100, dpi))
        }
        return ok
    }

    /// White keyboard backlight (0x1982). Level count comes from the live
    /// info reply; the percentage is derived from it.
    private func deviceBacklight(index: UInt8) -> Int? {
        guard let info = backlightInfo(index: index) else { return nil }
        backlightLevels[index] = info.levelCount
        return info.percent
    }

    private func backlightInfo(index: UInt8) -> HIDPPProtocol.BacklightInfo? {
        guard let feature = featureIndex(.backlight, deviceIndex: index),
              let response = request(deviceIndex: index, featureIndex: feature, functionID: 2, parameters: [0x00, 0x00, 0x00]),
              let info = HIDPPProtocol.parseBacklightInfo(response) else {
            return nil
        }
        return info
    }

    func setBacklight(deviceIndex: UInt8, percent: Int) -> Bool {
        guard let feature = featureIndex(.backlight, deviceIndex: deviceIndex),
              let config = request(deviceIndex: deviceIndex, featureIndex: feature, functionID: 0, parameters: [0x00, 0x00, 0x00])
        else { return false }
        let info = backlightInfo(index: deviceIndex)
        let levels = info?.levelCount ?? backlightLevels[deviceIndex] ?? 2
        let level = (info ?? HIDPPProtocol.BacklightInfo(levelCount: levels, level: 0)).level(forPercent: percent)
        let params = HIDPPProtocol.backlightConfigParameters(config: config.parameters, level: level, levelCount: levels)
        let ok = request(deviceIndex: deviceIndex, featureIndex: feature, functionID: 1, parameters: params) != nil
        if ok {
            backlightLevels[deviceIndex] = levels
            brightnessCache[deviceIndex] = percent
        }
        return ok
    }

    /// Enumerates the HID++ feature table (0x0001) once per connection and
    /// fills `featureCache`, so capabilities derive from what the device
    /// actually advertises instead of probing blindly.
    @discardableResult
    private func ensureFeatureTable(index: UInt8) -> [UInt16]? {
        if let cached = featureTable[index] { return cached }
        guard let setIndex = rootFeatureIndex(.featureSet, deviceIndex: index),
              let countResponse = request(deviceIndex: index, featureIndex: setIndex, functionID: 0, parameters: [0x00, 0x00, 0x00]),
              let rawCount = HIDPPProtocol.parseFeatureSetCount(countResponse) else {
            return nil
        }
        let count = min(64, max(0, rawCount))
        guard count > 0 else {
            featureTable[index] = []
            return []
        }

        var ids: [UInt16] = []
        var entries: [(index: UInt8, id: UInt16)] = []
        for entryIndex in 1...count {
            var entry: (id: UInt16, version: UInt8)?
            for _ in 0..<2 where entry == nil {
                if let response = request(
                    deviceIndex: index,
                    featureIndex: setIndex,
                    functionID: 1,
                    parameters: [UInt8(entryIndex), 0x00, 0x00]
                ) {
                    entry = HIDPPProtocol.parseFeatureSetEntry(response)
                }
            }
            guard let entry else {
                // A partial table would hide capabilities that the device
                // actually has. Keep it uncached and retry on the next
                // awake probe.
                return nil
            }
            ids.append(entry.id)
            entries.append((UInt8(entryIndex), entry.id))
        }
        guard !ids.isEmpty else { return nil }
        for entry in entries {
            let key = (UInt32(index) << 16) | UInt32(entry.id)
            featureCache[key] = entry.index
        }
        featureTable[index] = ids
        pendingFeatureLogs.append((index, ids))
        return ids
    }

    /// `featureIndex` for the discovery feature itself (no table gating).
    private func rootFeatureIndex(_ feature: HIDPPProtocol.Feature, deviceIndex: UInt8) -> UInt8? {
        let key = (UInt32(deviceIndex) << 16) | UInt32(feature.rawValue)
        if let cached = featureCache[key] { return cached }
        guard let response = request(
            deviceIndex: deviceIndex,
            featureIndex: 0x00,
            functionID: 0,
            parameters: HIDPPProtocol.featureIDBytes(feature.rawValue)
        ), let index = HIDPPProtocol.featureIndex(fromRootResponse: response) else {
            return nil
        }
        featureCache[key] = index
        return index
    }

    /// Drains discovery results once so the manager can log them.
    func drainFeatureLogs() -> [(UInt8, [UInt16])] {
        let logs = pendingFeatureLogs
        pendingFeatureLogs = []
        return logs
    }

    /// Adjustable DPI list (0x2201, fn 1); cached because it is static.
    private func deviceDPIValues(index: UInt8) -> [Int]? {
        if let cached = dpiListCache[index] { return cached }
        guard let feature = featureIndex(.adjustableDpi, deviceIndex: index),
              let response = request(deviceIndex: index, featureIndex: feature, functionID: 1, parameters: [0x00, 0x00, 0x00]),
              let values = HIDPPProtocol.parseDPIList(response) else {
            return nil
        }
        dpiListCache[index] = values
        return values
    }

    private func thumbwheelInfo(index: UInt8) -> HIDPPProtocol.ThumbwheelInfo? {
        if let cached = thumbwheelInfoCache[index] { return cached }
        guard let feature = featureIndex(.thumbwheel, deviceIndex: index),
              let response = request(deviceIndex: index, featureIndex: feature, functionID: 0, parameters: [0x00, 0x00, 0x00]),
              let info = HIDPPProtocol.parseThumbwheelInfo(response) else {
            return nil
        }
        thumbwheelInfoCache[index] = info
        return info
    }

    func setThumbwheelDiverted(deviceIndex: UInt8, diverted: Bool) -> Bool {
        guard let feature = featureIndex(.thumbwheel, deviceIndex: deviceIndex) else { return false }
        var inverted = false
        if let statusResponse = request(deviceIndex: deviceIndex, featureIndex: feature, functionID: 1, parameters: [0x00, 0x00, 0x00]),
           let status = HIDPPProtocol.parseThumbwheelStatus(statusResponse) {
            if thumbwheelOriginalStatus[deviceIndex] == nil {
                thumbwheelOriginalStatus[deviceIndex] = status
            }
            inverted = status.inverted
        }
        guard writeRequest(
            deviceIndex: deviceIndex,
            featureIndex: feature,
            functionID: 2,
            parameters: HIDPPProtocol.thumbwheelReportingParameters(diverted: diverted, inverted: inverted)
        ) != nil else {
            return false
        }
        thumbwheelLock.lock()
        if diverted {
            thumbwheelDiverted.insert(deviceIndex)
        } else {
            thumbwheelDiverted.remove(deviceIndex)
        }
        thumbwheelInverted[deviceIndex] = inverted
        thumbwheelLock.unlock()
        return true
    }

    func restoreThumbwheel(deviceIndex: UInt8) {
        guard let feature = featureIndex(.thumbwheel, deviceIndex: deviceIndex),
              let original = thumbwheelOriginalStatus[deviceIndex] else { return }
        _ = writeRequest(
            deviceIndex: deviceIndex,
            featureIndex: feature,
            functionID: 2,
            parameters: HIDPPProtocol.thumbwheelReportingParameters(
                diverted: original.diverted,
                inverted: original.inverted
            )
        )
        thumbwheelLock.lock()
        thumbwheelDiverted.remove(deviceIndex)
        thumbwheelLock.unlock()
        thumbwheelOriginalStatus.removeValue(forKey: deviceIndex)
    }

    func thumbwheelUpdate(from message: HIDPPProtocol.Message) -> (deviceIndex: UInt8, event: HIDPPProtocol.ThumbwheelEvent)? {
        let featureKey = (UInt32(message.deviceIndex) << 16) | UInt32(HIDPPProtocol.Feature.thumbwheel.rawValue)
        guard message.isNotification,
              let feature = featureCache[featureKey],
              feature == message.featureIndex else {
            return nil
        }
        thumbwheelLock.lock()
        let isDiverted = thumbwheelDiverted.contains(message.deviceIndex)
        let isInverted = thumbwheelInverted[message.deviceIndex] ?? false
        thumbwheelLock.unlock()
        guard isDiverted,
              var event = HIDPPProtocol.parseThumbwheelEvent(message) else {
            return nil
        }
        if isInverted, event.rotation != 0 {
            event = HIDPPProtocol.ThumbwheelEvent(
                rotation: -event.rotation,
                singleTap: event.singleTap,
                touch: event.touch,
                rotationStatus: event.rotationStatus
            )
        }
        return (message.deviceIndex, event)
    }

    /// Static identity from 0x0003 (read once per connection).
    private func deviceIdentity(index: UInt8) -> (modelID: String?, firmware: String?) {
        if let cached = identityCache[index] { return cached }
        var modelID: String?
        var firmware: String?
        if let feature = featureIndex(.deviceInformation, deviceIndex: index) {
            if let infoResponse = request(deviceIndex: index, featureIndex: feature, functionID: 0, parameters: [0x00, 0x00, 0x00]),
               let identity = HIDPPProtocol.parseDeviceIdentity(infoResponse) {
                modelID = identity.modelID
                if identity.entityCount > 0,
                   let fwResponse = request(
                       deviceIndex: index,
                       featureIndex: feature,
                       functionID: 1,
                       parameters: [0x00, 0x00, 0x00]
                   ) {
                    firmware = HIDPPProtocol.parseFirmwareEntity(fwResponse)
                }
            }
        }
        let result = (modelID, firmware)
        identityCache[index] = result
        return result
    }

    /// SmartShift status (0x2111 preferred, 0x2110 fallback).
    private func smartShiftStatus(index: UInt8, timeout: TimeInterval? = nil) -> HIDPPProtocol.SmartShiftStatus? {
        guard let featureID = smartShiftFeatureID(index: index),
              let feature = featureIndex(
                featureID == HIDPPProtocol.Feature.smartShiftEnhanced.rawValue ? .smartShiftEnhanced : .smartShift,
                deviceIndex: index
              ) else {
            return nil
        }
        if featureID == HIDPPProtocol.Feature.smartShiftEnhanced.rawValue {
            if torqueSupportByDevice[index] == nil,
               let caps = request(deviceIndex: index, featureIndex: feature, functionID: 0, parameters: [0x00, 0x00, 0x00]) {
                torqueSupportByDevice[index] = HIDPPProtocol.parseSmartShiftEnhancedCapabilities(caps) ?? false
            }
            let statusResponse = timeout.map {
                channel.request(deviceIndex: index, featureIndex: feature, functionID: 1, timeout: $0)
            } ?? request(deviceIndex: index, featureIndex: feature, functionID: 1, parameters: [0x00, 0x00, 0x00])
            guard let status = statusResponse,
                  var parsed = HIDPPProtocol.parseSmartShiftEnhancedStatus(status) else {
                return nil
            }
            if timeout != nil { isAwake = true }
            parsed = HIDPPProtocol.SmartShiftStatus(
                mode: parsed.mode,
                threshold: parsed.threshold,
                torque: parsed.torque,
                supportsTorque: torqueSupportByDevice[index] ?? false
            )
            return parsed
        }
        let legacyResponse = timeout.map {
            channel.request(deviceIndex: index, featureIndex: feature, functionID: 0, timeout: $0)
        } ?? request(deviceIndex: index, featureIndex: feature, functionID: 0, parameters: [0x00, 0x00, 0x00])
        guard let status = legacyResponse else { return nil }
        if timeout != nil { isAwake = true }
        return HIDPPProtocol.parseSmartShiftStatus(status)
    }

    private func smartShiftFeatureID(index: UInt8) -> UInt16? {
        if let cached = smartShiftFeatureByDevice[index] { return cached }
        if featureIndex(.smartShiftEnhanced, deviceIndex: index) != nil {
            smartShiftFeatureByDevice[index] = HIDPPProtocol.Feature.smartShiftEnhanced.rawValue
            return HIDPPProtocol.Feature.smartShiftEnhanced.rawValue
        }
        if featureIndex(.smartShift, deviceIndex: index) != nil {
            smartShiftFeatureByDevice[index] = HIDPPProtocol.Feature.smartShift.rawValue
            return HIDPPProtocol.Feature.smartShift.rawValue
        }
        return nil
    }

    /// Fast poll for the periodic SmartShift sync (hardware wheel button).
    func pollSmartShift(deviceIndex: UInt8) -> HIDPPProtocol.SmartShiftStatus? {
        let status = smartShiftStatus(index: deviceIndex, timeout: 1.0)
        if status == nil { isAwake = false }
        return status
    }

    var isPollingAwake: Bool { isAwake }

    func setSmartShift(
        deviceIndex: UInt8,
        mode: SmartShiftMode?,
        threshold: Int?,
        torque: Int?
    ) -> HIDPPProtocol.SmartShiftStatus? {
        guard let featureID = smartShiftFeatureID(index: deviceIndex),
              let feature = featureIndex(
                featureID == HIDPPProtocol.Feature.smartShiftEnhanced.rawValue ? .smartShiftEnhanced : .smartShift,
                deviceIndex: deviceIndex
              ) else {
            return nil
        }
        let modeByte = UInt8(mode?.rawValue ?? 0)
        let thresholdByte = UInt8(min(254, max(1, threshold ?? 0)))
        if featureID == HIDPPProtocol.Feature.smartShiftEnhanced.rawValue {
            let torqueByte = torque.map { UInt8(min(100, max(1, $0))) } ?? 0
            guard let response = writeRequest(
                deviceIndex: deviceIndex,
                featureIndex: feature,
                functionID: 2,
                parameters: [modeByte, thresholdByte, torqueByte]
            ) else { return nil }
            return HIDPPProtocol.parseSmartShiftEnhancedStatus(response)
        }
        guard let response = writeRequest(
            deviceIndex: deviceIndex,
            featureIndex: feature,
            functionID: 1,
            parameters: [modeByte, thresholdByte, 0x00]
        ) else { return nil }
        return HIDPPProtocol.parseSmartShiftStatus(response)
    }

    /// Adjustable report rate (0x8060, fn 1). Returns hertz.
    private func deviceReportRate(index: UInt8) -> Int? {
        if let feature = featureIndex(.extendedReportRate, deviceIndex: index) {
            let connection: UInt8 = isReceiverLike ? 1 : 0
            if let response = request(
                deviceIndex: index,
                featureIndex: feature,
                functionID: 2,
                parameters: [connection, 0x00, 0x00]
            ), let hz = HIDPPProtocol.extendedReportRateHz(fromDiscriminant: response.parameters.first) {
                return hz
            }
        }
        guard let feature = featureIndex(.reportRate, deviceIndex: index),
              let response = request(deviceIndex: index, featureIndex: feature, functionID: 1, parameters: [0x00, 0x00, 0x00]),
              let hz = HIDPPProtocol.reportRateHz(fromMilliseconds: response.parameters.first) else {
            return nil
        }
        return hz
    }

    /// Live backlight event (0x1982 fn 0): `[levelCount, level, status, effect]`.
    /// Returns the affected device index and the new percentage.
    func backlightUpdate(from message: HIDPPProtocol.Message) -> (deviceIndex: UInt8, percent: Int)? {
        guard message.isNotification else { return nil }
        let key = (UInt32(message.deviceIndex) << 16) | UInt32(HIDPPProtocol.Feature.backlight.rawValue)
        guard featureCache[key] == message.featureIndex,
              let info = HIDPPProtocol.parseBacklightInfo(message) else {
            return nil
        }
        brightnessCache[message.deviceIndex] = info.percent
        return (message.deviceIndex, info.percent)
    }

    /// Records a DPI we just wrote so the next render uses it without an
    /// immediate (radio-heavy) probe.
    func noteDPIWritten(deviceIndex: UInt8, dpi: Int) {
        dpiCache[deviceIndex] = dpi
    }

    func setReportRate(deviceIndex: UInt8, hz: Int) -> Bool {
        if let feature = featureIndex(.extendedReportRate, deviceIndex: deviceIndex),
           let discriminant = HIDPPProtocol.extendedReportRateDiscriminant(forHz: hz) {
            let connection: UInt8 = isReceiverLike ? 1 : 0
            if let list = request(
                deviceIndex: deviceIndex,
                featureIndex: feature,
                functionID: 1,
                parameters: [0x00, 0x00, 0x00]
            ) {
                let mask = list.parameters.count > 1 ? list.parameters[1] : list.parameters.first
                if HIDPPProtocol.extendedReportRateHz(fromMaskByte: mask).contains(hz) {
                    return writeRequest(
                        deviceIndex: deviceIndex,
                        featureIndex: feature,
                        functionID: 3,
                        parameters: [discriminant, 0x00, 0x00]
                    ) != nil
                }
            }
        }
        guard let feature = featureIndex(.reportRate, deviceIndex: deviceIndex),
              let ms = HIDPPProtocol.reportRateMilliseconds(forHz: hz) else { return false }
        if let listResponse = request(deviceIndex: deviceIndex, featureIndex: feature, functionID: 0, parameters: [0x00, 0x00, 0x00]),
           !HIDPPProtocol.supportsReportRate(listResponse.parameters.first, milliseconds: ms) {
            return false
        }
        return writeRequest(
            deviceIndex: deviceIndex,
            featureIndex: feature,
            functionID: 2,
            parameters: [ms, 0x00, 0x00]
        ) != nil
    }

    // MARK: - Features

    private func featureIndex(_ feature: HIDPPProtocol.Feature, deviceIndex: UInt8) -> UInt8? {
        let key = (UInt32(deviceIndex) << 16) | UInt32(feature.rawValue)
        if let cached = featureCache[key] { return cached }
        // Root and featureSet are always available; everything else must be
        // advertised by the device table once discovery succeeded.
        if feature != .root, feature != .featureSet,
           let table = featureTable[deviceIndex], !table.contains(feature.rawValue) {
            return nil
        }
        let response = request(
            deviceIndex: deviceIndex,
            featureIndex: 0x00,
            functionID: 0,
            parameters: HIDPPProtocol.featureIDBytes(feature.rawValue)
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
        guard let countResponse = request(
            deviceIndex: index,
            featureIndex: feature,
            functionID: 0
        ), let count = countResponse.parameters.first, count > 0 else {
            return nil
        }
        var name = ""
        var offset: UInt8 = 0
        let limit = min(count, 64)
        while offset < limit {
            guard let chunk = request(
                deviceIndex: index,
                featureIndex: feature,
                functionID: 1,
                parameters: [offset]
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
           let response = request(deviceIndex: index, featureIndex: feature, functionID: 1),
           let reading = HIDPPProtocol.parseUnifiedBattery(response) {
            return reading
        }
        if let feature = featureIndex(.batteryStatus, deviceIndex: index),
           let response = request(deviceIndex: index, featureIndex: feature, functionID: 0),
           let reading = HIDPPProtocol.parseLegacyBattery(response) {
            return reading
        }
        return nil
    }
}
