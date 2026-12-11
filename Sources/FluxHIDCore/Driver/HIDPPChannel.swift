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
    private var pendingKey: UInt32?
    private var pendingSemaphore: DispatchSemaphore?
    private var pendingResponse: [UInt8]?
    private var nextSoftwareID: UInt8 = 1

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
        let softwareID = nextSoftwareID
        nextSoftwareID = nextSoftwareID == 15 ? 1 : nextSoftwareID + 1
        let key = Self.pendingKey(deviceIndex: deviceIndex, featureIndex: featureIndex, functionID: functionID, softwareID: softwareID)
        pendingKey = key
        pendingResponse = nil
        let semaphore = DispatchSemaphore(value: 0)
        pendingSemaphore = semaphore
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
            clearPending()
            return nil
        }

        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        while true {
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            if remaining <= 0 {
                clearPending()
                return nil
            }
            let result = semaphore.wait(timeout: .now() + remaining)
            stateLock.lock()
            let response = pendingResponse
            pendingResponse = nil
            stateLock.unlock()
            guard result == .success, let response else {
                clearPending()
                return nil
            }
            if let message = HIDPPProtocol.parse(response),
               !message.isNotification,
               Self.pendingKey(
                   deviceIndex: message.deviceIndex,
                   featureIndex: message.featureIndex,
                   functionID: message.functionID,
                   softwareID: message.softwareID
               ) == key {
                clearPending()
                return message
            }
            // unrelated report — keep waiting until deadline
            stateLock.lock()
            pendingSemaphore = semaphore
            stateLock.unlock()
        }
    }

    private func clearPending() {
        stateLock.lock()
        pendingKey = nil
        pendingSemaphore = nil
        pendingResponse = nil
        stateLock.unlock()
    }

    private func wakePending() {
        stateLock.lock()
        let semaphore = pendingSemaphore
        pendingResponse = nil
        pendingSemaphore = nil
        pendingKey = nil
        stateLock.unlock()
        semaphore?.signal()
    }

    private func handleReport(_ report: [UInt8]) {
        guard let message = HIDPPProtocol.parse(report) else { return }
        if message.isNotification {
            // Only notifications schedule follow-up probes; triggering on
            // responses created a request→probe→request storm.
            onAnyReport?()
            onNotification?(message)
            return
        }
        stateLock.lock()
        let matches = pendingKey == Self.pendingKey(
            deviceIndex: message.deviceIndex,
            featureIndex: message.featureIndex,
            functionID: message.functionID,
            softwareID: message.softwareID
        )
        let semaphore = pendingSemaphore
        if matches {
            pendingResponse = report
            pendingSemaphore = nil
        }
        stateLock.unlock()
        if matches {
            semaphore?.signal()
        }
    }

    private static func pendingKey(deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, softwareID: UInt8) -> UInt32 {
        (UInt32(deviceIndex) << 24)
            | (UInt32(featureIndex) << 16)
            | (UInt32(functionID) << 8)
            | UInt32(softwareID)
    }
}
