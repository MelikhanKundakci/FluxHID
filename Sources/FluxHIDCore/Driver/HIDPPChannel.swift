// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import IOKit.hid

/// Serialized HID++ 2.0 request/response channel for one Logitech receiver
/// or directly connected device. Mirrors `BragiDeviceChannel`'s job for the
/// Logitech protocol: one request in flight per physical interface,
/// notifications delivered out of band.
final class HIDPPChannel {
    let groupKey: String
    private(set) var endpoint: HIDInterfaceEndpoint?

    /// Notifications (swID 0), delivered on the report callback thread.
    var onNotification: ((HIDPPProtocol.Message) -> Void)?
    /// Any report received — used to schedule fast probes (like DPI/key events).
    var onAnyReport: (() -> Void)?

    private let ioLock = NSLock()
    private let stateLock = NSLock()
    private struct PendingRequest {
        let semaphore: DispatchSemaphore
        var response: [UInt8]?
    }

    /// One entry per in-flight request keyed by (device, feature, function,
    /// software ID). Serialized by `ioLock`, but the map keeps late responses
    /// addressable and lets their software IDs be marked stale.
    private var pendingRequests: [UInt32: PendingRequest] = [:]
    private var staleKeys: [UInt32: CFAbsoluteTime] = [:]
    private var nextSoftwareID: UInt8 = 1

    // Burst presence scan (Bolt/Unifying answer with variable latency;
    // sending all probes at once and collecting for a window is both
    // faster and more reliable than serial 0.3 s timeouts).
    private var isScanning = false
    private var scanResults: Set<UInt8> = []
    private var scanSemaphore: DispatchSemaphore?

    init(groupKey: String) {
        self.groupKey = groupKey
    }

    var hasEndpoint: Bool { endpoint != nil }
    var commandPacketSize: Int { endpoint?.descriptor.maxOutputReportSize ?? 20 }

    func attachEndpoint(_ endpoint: HIDInterfaceEndpoint) {
        self.endpoint = endpoint
        endpoint.onReport = { [weak self] report in
            self?.handleReport(report)
        }
    }

    @discardableResult
    func detachDevice(_ device: IOHIDDevice) -> Bool {
        guard let endpoint, endpoint.device === device else { return self.endpoint == nil }
        endpoint.close()
        self.endpoint = nil
        wakePending()
        return true
    }

    func detachAll() {
        endpoint?.close()
        endpoint = nil
        wakePending()
    }

    // MARK: - Request/response

    func request(
        deviceIndex: UInt8,
        featureIndex: UInt8,
        functionID: UInt8,
        parameters: [UInt8] = [],
        timeout: TimeInterval = 0.2
    ) -> HIDPPProtocol.Message? {
        ioLock.lock()
        defer { ioLock.unlock() }

        guard let endpoint else { return nil }

        stateLock.lock()
        pruneStaleKeysLocked()
        let (softwareID, key) = allocateKeyLocked(
            deviceIndex: deviceIndex,
            featureIndex: featureIndex,
            functionID: functionID
        )
        let semaphore = DispatchSemaphore(value: 0)
        pendingRequests[key] = PendingRequest(semaphore: semaphore, response: nil)
        stateLock.unlock()

        let packet = HIDPPProtocol.buildRequest(
            deviceIndex: deviceIndex,
            featureIndex: featureIndex,
            functionID: functionID,
            softwareID: softwareID,
            parameters: parameters
        )
        // Receivers require the report ID *inside* the data buffer (7/20 B).
        let status = endpoint.sendOutputReport(packet, reportID: CFIndex(packet[0]))
        guard status == kIOReturnSuccess else {
            removePending(key)
            return nil
        }

        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        while true {
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            if remaining <= 0 {
                removePending(key)
                markStale(key)
                return nil
            }
            let result = semaphore.wait(timeout: .now() + remaining)

            stateLock.lock()
            let response = pendingRequests[key]?.response
            let stillPending = pendingRequests[key] != nil
            if response != nil {
                pendingRequests.removeValue(forKey: key)
            }
            stateLock.unlock()

            if let response, let message = HIDPPProtocol.parse(response),
               !message.isNotification,
               Self.pendingKey(
                   deviceIndex: message.deviceIndex,
                   featureIndex: message.featureIndex,
                   functionID: message.functionID,
                   softwareID: message.softwareID
               ) == key {
                return message
            }
            if result == .timedOut || !stillPending {
                if result == .timedOut {
                    removePending(key)
                    markStale(key)
                }
                return nil
            }
            // Unrelated report — keep waiting until the deadline.
        }
    }

    private func pruneStaleKeysLocked() {
        let cutoff = CFAbsoluteTimeGetCurrent() - 8
        staleKeys = staleKeys.filter { $0.value > cutoff }
    }

    /// Rotates through software IDs 1…15 and skips keys whose previous
    /// request timed out recently, so a late reply cannot complete a fresh
    /// request that happens to reuse the same bytes.
    private func allocateKeyLocked(deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8) -> (UInt8, UInt32) {
        var fallback: (UInt8, UInt32)?
        for _ in 0..<15 {
            let softwareID = nextSoftwareID
            nextSoftwareID = nextSoftwareID == 15 ? 1 : nextSoftwareID + 1
            let key = Self.pendingKey(
                deviceIndex: deviceIndex,
                featureIndex: featureIndex,
                functionID: functionID,
                softwareID: softwareID
            )
            if fallback == nil { fallback = (softwareID, key) }
            if staleKeys[key] == nil {
                return (softwareID, key)
            }
        }
        let chosen = fallback!
        staleKeys.removeValue(forKey: chosen.1)
        return chosen
    }

    private func removePending(_ key: UInt32) {
        stateLock.lock()
        pendingRequests.removeValue(forKey: key)
        stateLock.unlock()
    }

    private func markStale(_ key: UInt32) {
        stateLock.lock()
        staleKeys[key] = CFAbsoluteTimeGetCurrent()
        stateLock.unlock()
    }

    private func wakePending() {
        stateLock.lock()
        let semaphores = pendingRequests.values.map(\.semaphore)
        pendingRequests.removeAll()
        stateLock.unlock()
        for semaphore in semaphores {
            semaphore.signal()
        }
    }

    /// Sends root `getFeature(0x0000)` to all given device indexes at once
    /// and collects which ones answer within `timeout`.
    func scanPresence(_ indexes: [UInt8], timeout: TimeInterval) -> Set<UInt8> {
        ioLock.lock()
        defer { ioLock.unlock() }
        guard let endpoint else { return [] }

        let semaphore = DispatchSemaphore(value: 0)
        stateLock.lock()
        isScanning = true
        scanResults = []
        scanSemaphore = semaphore
        stateLock.unlock()

        var softwareID: UInt8 = 1
        for index in indexes {
            let packet = HIDPPProtocol.buildRequest(
                deviceIndex: index,
                featureIndex: 0x00,
                functionID: 0,
                softwareID: softwareID,
                parameters: [0x00, 0x00]
            )
            softwareID = softwareID == 15 ? 1 : softwareID + 1
            _ = endpoint.sendOutputReport(packet, reportID: CFIndex(packet[0]))
        }

        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        var results: Set<UInt8> = []
        while true {
            stateLock.lock()
            results.formUnion(scanResults)
            scanResults = []
            stateLock.unlock()
            if results.count == indexes.count { break }
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            if remaining <= 0 { break }
            _ = semaphore.wait(timeout: .now() + remaining)
        }
        stateLock.lock()
        results.formUnion(scanResults)
        scanResults = []
        isScanning = false
        scanSemaphore = nil
        stateLock.unlock()
        return results
    }

    private func handleReport(_ report: [UInt8]) {
        guard let message = HIDPPProtocol.parse(report) else { return }
        stateLock.lock()
        let scanning = isScanning
        if scanning, !message.isNotification, message.functionID == 0, message.featureIndex == 0x00 {
            scanResults.insert(message.deviceIndex)
            let semaphore = scanSemaphore
            stateLock.unlock()
            semaphore?.signal()
            return
        }
        stateLock.unlock()
        if message.isNotification {
            // Only notifications schedule follow-up probes; triggering on
            // responses created a request→probe→request storm.
            onAnyReport?()
            onNotification?(message)
            return
        }
        let key = Self.pendingKey(
            deviceIndex: message.deviceIndex,
            featureIndex: message.featureIndex,
            functionID: message.functionID,
            softwareID: message.softwareID
        )
        stateLock.lock()
        var semaphore: DispatchSemaphore?
        if pendingRequests[key] != nil {
            pendingRequests[key]?.response = report
            semaphore = pendingRequests[key]?.semaphore
        }
        stateLock.unlock()
        semaphore?.signal()
    }

    private static func pendingKey(deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, softwareID: UInt8) -> UInt32 {
        (UInt32(deviceIndex) << 24)
            | (UInt32(featureIndex) << 16)
            | (UInt32(functionID) << 8)
            | UInt32(softwareID)
    }
}
