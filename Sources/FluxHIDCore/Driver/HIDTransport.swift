// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import IOKit.hid

/// Metadata extracted from an attached IOKit HID device.
public struct HIDDeviceDescriptor: Sendable {
    public let vendorID: UInt16
    public let productID: UInt16
    public let productName: String
    public let serialNumber: String?
    public let locationID: UInt32
    public let primaryUsagePage: UInt32
    public let primaryUsage: UInt32
    public let maxInputReportSize: Int
    public let maxOutputReportSize: Int

    public var groupKey: String {
        String(format: "%04X:%08X", productID, locationID)
    }
}

/// Manages a single `IOHIDDevice` endpoint (`Usage 1` command or `Usage 2` notification) with a heap-allocated report buffer.
final class HIDInterfaceEndpoint {
    let device: IOHIDDevice
    let descriptor: HIDDeviceDescriptor
    let inputBuffer: UnsafeMutablePointer<UInt8>
    let inputBufferCapacity: Int
    var onReport: (([UInt8]) -> Void)?
    private(set) var isOpen = false

    init(device: IOHIDDevice, descriptor: HIDDeviceDescriptor) {
        self.device = device
        self.descriptor = descriptor
        self.inputBufferCapacity = max(64, descriptor.maxInputReportSize)
        self.inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: self.inputBufferCapacity)
        self.inputBuffer.initialize(repeating: 0, count: self.inputBufferCapacity)
    }

    deinit {
        close()
        inputBuffer.deinitialize(count: inputBufferCapacity)
        inputBuffer.deallocate()
    }

    func open() -> IOReturn {
        if isOpen { return kIOReturnSuccess }
        let status = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        if status == kIOReturnSuccess {
            isOpen = true
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(
                device,
                inputBuffer,
                CFIndex(inputBufferCapacity),
                HIDInterfaceEndpoint.inputReportCallback,
                context
            )
        }
        return status
    }

    func close() {
        guard isOpen else { return }
        IOHIDDeviceRegisterInputReportCallback(
            device,
            inputBuffer,
            CFIndex(inputBufferCapacity),
            nil,
            nil
        )
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        isOpen = false
    }

    func sendOutputReport(_ bytes: [UInt8]) -> IOReturn {
        sendOutputReport(bytes, reportID: 0)
    }

    func sendOutputReport(_ bytes: [UInt8], reportID: CFIndex) -> IOReturn {
        guard isOpen else { return kIOReturnNotOpen }
        return bytes.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(
                device,
                kIOHIDReportTypeOutput,
                reportID,
                baseAddress,
                CFIndex(bytes.count)
            )
        }
    }

    private static let inputReportCallback: IOHIDReportCallback = { context, result, _, _, reportID, report, reportLength in
        guard result == kIOReturnSuccess,
              let context,
              reportLength > 0 else { return }
        let endpoint = Unmanaged<HIDInterfaceEndpoint>.fromOpaque(context).takeUnretainedValue()
        let count = Int(reportLength)
        var bytes = [UInt8](unsafeUninitializedCapacity: count) { dest, initializedCount in
            memcpy(dest.baseAddress!, report, count)
            initializedCount = count
        }
        if reportID != 0 && bytes.first != UInt8(reportID & 0xFF) && count < 64 {
            bytes.insert(UInt8(reportID & 0xFF), at: 0)
        }
        endpoint.onReport?(bytes)
    }

    static func readDescriptor(from device: IOHIDDevice) -> HIDDeviceDescriptor {
        let vid = UInt16(intProperty(device, kIOHIDVendorIDKey) ?? 0)
        let pid = UInt16(intProperty(device, kIOHIDProductIDKey) ?? 0)
        let product = stringProperty(device, kIOHIDProductKey) ?? KnownHIDDevice.lookup(vid: vid, pid: pid).name
        let serial = stringProperty(device, kIOHIDSerialNumberKey)
        let location = UInt32(truncatingIfNeeded: intProperty(device, kIOHIDLocationIDKey) ?? 0)
        let usagePage = UInt32(truncatingIfNeeded: intProperty(device, kIOHIDPrimaryUsagePageKey) ?? 0)
        let usage = UInt32(truncatingIfNeeded: intProperty(device, kIOHIDPrimaryUsageKey) ?? 0)
        let maxIn = intProperty(device, kIOHIDMaxInputReportSizeKey) ?? 64
        let maxOut = intProperty(device, kIOHIDMaxOutputReportSizeKey) ?? 64

        return HIDDeviceDescriptor(
            vendorID: vid,
            productID: pid,
            productName: product,
            serialNumber: serial,
            locationID: location,
            primaryUsagePage: usagePage,
            primaryUsage: usage,
            maxInputReportSize: maxIn,
            maxOutputReportSize: maxOut
        )
    }

    private static func intProperty(_ device: IOHIDDevice, _ key: String) -> Int? {
        guard let raw = IOHIDDeviceGetProperty(device, key as CFString) else { return nil }
        if let number = raw as? NSNumber {
            return number.intValue
        }
        return nil
    }

    private static func stringProperty(_ device: IOHIDDevice, _ key: String) -> String? {
        IOHIDDeviceGetProperty(device, key as CFString) as? String
    }
}

/// Serialized request/response channel for one physical dongle or wired
/// device. Protocol extracted in Phase 3 so probing/transport logic can be
/// exercised against `FakeHIDChannel` in tests without IOKit hardware.
///
/// The concrete `BragiDeviceChannel` implements it; callers (manager,
/// sessions) depend only on this protocol. State accessors mirror the
/// channel's single-writer fields (framing/layout/zones) — see
/// docs/ARCHITECTURE.md §1: the channel object *is* the lock, so consumers
/// must share the one instance per physical device.
protocol HIDChannelProtocol: AnyObject {
    var groupKey: String { get }
    var primaryDescriptor: HIDDeviceDescriptor? { get }
    var hasCommandEndpoint: Bool { get }
    var commandPacketSize: Int { get }
    var detectedFraming: BragiFraming? { get set }
    func lightingLayout(forChild childId: UInt8) -> BragiLightingLayout?
    func setLightingLayout(_ layout: BragiLightingLayout, forChild childId: UInt8)
    func probedZoneCount(forChild childId: UInt8) -> Int?
    func setProbedZoneCount(_ count: Int, forChild childId: UInt8)

    var onAsyncConnectionChange: ((String) -> Void)? { get set }
    var onVendorButtonMask: ((String, UInt8, UInt32) -> Void)? { get set }
    var onAnyNotifyReport: ((String) -> Void)? { get set }

    func attachEndpoint(_ endpoint: HIDInterfaceEndpoint)
    @discardableResult
    func detachDevice(_ device: IOHIDDevice) -> Bool
    func detachAll() -> Bool

    func exchange(packet: [UInt8], expectedCommand: UInt8?, offset: Int, timeout: TimeInterval) -> Result<([UInt8], TimeInterval), BragiError>
    @discardableResult
    func sendFireAndForget(packet: [UInt8]) -> IOReturn
}

/// Serialized Bragi request/response channel for one physical dongle or wired device.
final class BragiDeviceChannel: HIDChannelProtocol {
    let groupKey: String
    var commandEndpoint: HIDInterfaceEndpoint?
    var notifyEndpoint: HIDInterfaceEndpoint?
    var detectedFraming: BragiFraming?
    var lightingLayoutByChild: [UInt8: BragiLightingLayout] = [:]
    var probedZoneCountByChild: [UInt8: Int] = [:]

    var onAsyncConnectionChange: ((String) -> Void)?
    var onVendorButtonMask: ((String, UInt8, UInt32) -> Void)?
    var onAnyNotifyReport: ((String) -> Void)?

    private let ioLock = NSLock()
    private let stateLock = NSLock()
    private var pendingSemaphore: DispatchSemaphore?
    private var pendingResponse: [UInt8]?
    /// Set when the device detaches mid-exchange (Phase 4a).
    private var pendingDetached = false

    init(groupKey: String) {
        self.groupKey = groupKey
    }

    var primaryDescriptor: HIDDeviceDescriptor? {
        commandEndpoint?.descriptor ?? notifyEndpoint?.descriptor
    }

    var commandPacketSize: Int {
        max(64, commandEndpoint?.descriptor.maxOutputReportSize ?? 64)
    }

    var hasCommandEndpoint: Bool { commandEndpoint != nil }

    func lightingLayout(forChild childId: UInt8) -> BragiLightingLayout? {
        lightingLayoutByChild[childId]
    }

    func setLightingLayout(_ layout: BragiLightingLayout, forChild childId: UInt8) {
        lightingLayoutByChild[childId] = layout
    }

    func probedZoneCount(forChild childId: UInt8) -> Int? {
        probedZoneCountByChild[childId]
    }

    func setProbedZoneCount(_ count: Int, forChild childId: UInt8) {
        probedZoneCountByChild[childId] = count
    }

    @discardableResult
    func detachAll() -> Bool {
        commandEndpoint?.close()
        commandEndpoint = nil
        notifyEndpoint?.close()
        notifyEndpoint = nil
        wakePendingExchangeAsDetached()
        return true
    }

    /// Wakes a waiting `exchange()` immediately so it fails instead of
    /// running into its timeout (Phase 4a behaviour improvement).
    private func wakePendingExchangeAsDetached() {
        stateLock.lock()
        let sem = pendingSemaphore
        if sem != nil {
            pendingDetached = true
            pendingResponse = nil
            pendingSemaphore = nil
        }
        stateLock.unlock()
        sem?.signal()
    }

    func attachEndpoint(_ endpoint: HIDInterfaceEndpoint) {
        let usage = endpoint.descriptor.primaryUsage
        if usage == 1 || (commandEndpoint == nil && endpoint.descriptor.maxOutputReportSize >= 64) {
            endpoint.onReport = { [weak self] report in
                self?.handleCommandInputReport(report)
            }
            commandEndpoint = endpoint
        } else if usage == 2 {
            endpoint.onReport = { [weak self] report in
                self?.handleNotifyInputReport(report)
            }
            notifyEndpoint = endpoint
        }
    }

    func detachDevice(_ device: IOHIDDevice) -> Bool {
        var detachedCommand = false
        if let cmd = commandEndpoint, cmd.device === device {
            cmd.close()
            commandEndpoint = nil
            detachedCommand = true
        }
        if let notify = notifyEndpoint, notify.device === device {
            notify.close()
            notifyEndpoint = nil
        }
        if detachedCommand {
            wakePendingExchangeAsDetached()
        }
        return commandEndpoint == nil && notifyEndpoint == nil
    }

    func exchange(packet: [UInt8], expectedCommand: UInt8? = nil, offset: Int = 0, timeout: TimeInterval = 0.5) -> Result<([UInt8], TimeInterval), BragiError> {
        ioLock.lock()
        defer { ioLock.unlock() }

        guard let cmd = commandEndpoint else {
            return .failure(.transportError("No 0xFF42 command endpoint available"))
        }

        let start = CFAbsoluteTimeGetCurrent()
        let deadline = start + timeout

        let sem = DispatchSemaphore(value: 0)
        stateLock.lock()
        pendingResponse = nil
        pendingDetached = false
        pendingSemaphore = sem
        stateLock.unlock()

        let sendStatus = cmd.sendOutputReport(packet)
        if sendStatus != kIOReturnSuccess {
            stateLock.lock()
            pendingSemaphore = nil
            pendingDetached = false
            stateLock.unlock()
            return .failure(.transportError(String(format: "IOHIDDeviceSetReport failed (0x%08X)", sendStatus)))
        }

        while true {
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            if remaining <= 0 {
                stateLock.lock()
                pendingResponse = nil
                pendingSemaphore = nil
                pendingDetached = false
                stateLock.unlock()
                return .failure(.timeout)
            }

            let waitResult = sem.wait(timeout: .now() + remaining)
            stateLock.lock()
            let wasDetached = pendingDetached
            let response = pendingResponse
            pendingResponse = nil
            if wasDetached {
                pendingSemaphore = nil
                pendingDetached = false
                stateLock.unlock()
                return .failure(.transportError("Device detached during exchange"))
            }
            if waitResult == .timedOut || response == nil {
                pendingSemaphore = nil
                pendingDetached = false
                stateLock.unlock()
                return .failure(.timeout)
            }

            // Skip unrelated async reports (e.g. 0x01 notifications) if command echo doesn't match
            if let expectedCommand, let resp = response, resp.count > offset + 1 {
                if resp[offset + 1] != expectedCommand && resp[0] == BragiProtocol.notificationInputPrefix {
                    pendingSemaphore = sem
                    stateLock.unlock()
                    continue
                }
            }

            pendingSemaphore = nil
            stateLock.unlock()
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .success((response!, elapsedMs))
        }
    }

    func sendFireAndForget(packet: [UInt8]) -> IOReturn {
        ioLock.lock()
        defer { ioLock.unlock() }
        guard let cmd = commandEndpoint else { return kIOReturnNotOpen }
        return cmd.sendOutputReport(packet)
    }

    private func handleCommandInputReport(_ report: [UInt8]) {
        stateLock.lock()
        let sem = pendingSemaphore
        if sem != nil {
            pendingResponse = report
            pendingSemaphore = nil
        }
        stateLock.unlock()
        sem?.signal()
    }

    private func handleNotifyInputReport(_ report: [UInt8]) {
        if BragiProtocol.isConnectionStatusNotification(report) {
            onAsyncConnectionChange?(groupKey)
            return
        }
        onAnyNotifyReport?(groupKey)
        if let parsed = BragiProtocol.parseButtonEventNotification(report) {
            onVendorButtonMask?(groupKey, parsed.childId, parsed.bitmask)
        }
    }
}
