// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import Foundation
import XCTest

// MARK: - Fake

/// Scriptable `HIDChannelProtocol` double for Phase 3 adversarial tests.
///
/// Responses are queued per `expectedCommand` (or FIFO when nil). Injected
/// "notifications" are delivered through the same pending-slot path the real
/// channel uses (`injectCommandReport`), so the exchange skip-rule,
/// disconnect, timeout and reentrancy behaviour is exercised for real —
/// not mocked around. `exchange` blocks like the real channel (semaphore +
/// deadline), so concurrent probes/DPI-sync really do contend on `ioLock`.
final class FakeHIDChannel: HIDChannelProtocol, @unchecked Sendable {
    let groupKey: String
    var primaryDescriptor: HIDDeviceDescriptor?
    var hasCommandEndpoint = true
    var commandPacketSize = 64
    var detectedFraming: BragiFraming?

    var onAsyncConnectionChange: ((String) -> Void)?
    var onVendorButtonMask: ((String, UInt8, UInt32) -> Void)?
    var onAnyNotifyReport: ((String) -> Void)?

    private let ioLock = NSLock()
    private let stateLock = NSLock()
    private var pendingSemaphore: DispatchSemaphore?
    private var pendingResponse: [UInt8]?
    private var pendingDetached = false
    private var layouts: [UInt8: BragiLightingLayout] = [:]
    private var zones: [UInt8: Int] = [:]

    // Scripting (guarded by stateLock via `scriptLock` for simplicity).
    private let scriptLock = NSLock()
    private var responsesByCommand: [UInt8: [[UInt8]]] = [:]
    private var fifoResponses: [[UInt8]] = []
    private var injectedBeforeResponse: [[UInt8]] = []
    var sendFailureStatus: Int32? // non-nil => sendOutputReport fails with this
    private(set) var sentPackets: [[UInt8]] = []
    private(set) var exchangeCallCount = 0

    init(groupKey: String = "2B00:00000001") {
        self.groupKey = groupKey
    }

    // MARK: Scripting API

    /// Queue a response returned for the next matching `expectedCommand`
    /// exchange (FIFO within the command). With `expectedCommand == nil`
    /// answers any exchange in FIFO order.
    func scriptResponse(_ bytes: [UInt8], forCommand expectedCommand: UInt8? = nil) {
        scriptLock.lock()
        defer { scriptLock.unlock() }
        if let expectedCommand {
            responsesByCommand[expectedCommand, default: []].append(bytes)
        } else {
            fifoResponses.append(bytes)
        }
    }

    /// Convenience: script a successful Bragi GET property response.
    func scriptGetPropertyResponse(property: UInt8, value: UInt32, framing: BragiFraming = .standard) {
        var pkt = [UInt8](repeating: 0, count: 64)
        let off = framing.offset
        pkt[off + 0] = BragiProtocol.magic
        pkt[off + 1] = BragiProtocol.Command.get
        pkt[off + 2] = 0 // status OK
        pkt[off + 3] = UInt8(value & 0xFF)
        pkt[off + 4] = UInt8((value >> 8) & 0xFF)
        pkt[off + 5] = UInt8((value >> 16) & 0xFF)
        _ = property
        scriptResponse(pkt, forCommand: BragiProtocol.Command.get)
    }

    /// Reports delivered on the command endpoint just before the scripted
    /// response (e.g. a `0x01` async notification mid-exchange).
    func scriptInjectedReports(_ reports: [[UInt8]]) {
        scriptLock.lock()
        defer { scriptLock.unlock() }
        injectedBeforeResponse.append(contentsOf: reports)
    }

    func resetRecordings() {
        scriptLock.lock()
        defer { scriptLock.unlock() }
        sentPackets = []
        exchangeCallCount = 0
    }

    // MARK: HIDChannelProtocol

    func lightingLayout(forChild childId: UInt8) -> BragiLightingLayout? { layouts[childId] }
    func setLightingLayout(_ layout: BragiLightingLayout, forChild childId: UInt8) { layouts[childId] = layout }
    func probedZoneCount(forChild childId: UInt8) -> Int? { zones[childId] }
    func setProbedZoneCount(_ count: Int, forChild childId: UInt8) { zones[childId] = count }

    func attachEndpoint(_ endpoint: HIDInterfaceEndpoint) {
        hasCommandEndpoint = true
        primaryDescriptor = endpoint.descriptor
    }

    // Tests never construct a real IOHIDDevice; this satisfies the protocol
    // and simply detaches everything.
    @discardableResult
    func detachDevice(_ device: IOHIDDevice) -> Bool { detachAll() }

    @discardableResult
    func detachAll() -> Bool {
        hasCommandEndpoint = false
        // Phase 4a: mirror the real channel — wake a waiting exchange
        // immediately with a detach error instead of its timeout.
        stateLock.lock()
        let sem = pendingSemaphore
        if sem != nil {
            pendingDetached = true
            pendingResponse = nil
            pendingSemaphore = nil
        }
        stateLock.unlock()
        sem?.signal()
        return true
    }

    func exchange(packet: [UInt8], expectedCommand: UInt8?, offset: Int, timeout: TimeInterval) -> Result<([UInt8], TimeInterval), BragiError> {
        ioLock.lock()
        defer { ioLock.unlock() }

        scriptLock.lock()
        exchangeCallCount += 1
        sentPackets.append(packet)
        let sendFailed = sendFailureStatus
        scriptLock.unlock()

        if let sendFailed {
            return .failure(.transportError(String(format: "IOHIDDeviceSetReport failed (0x%08X)", sendFailed)))
        }
        guard hasCommandEndpoint else {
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

        // Deliver scripted pre-response reports (notifications) first.
        scriptLock.lock()
        let preReports = injectedBeforeResponse
        injectedBeforeResponse = []
        scriptLock.unlock()
        for report in preReports {
            injectCommandReport(report)
        }

        // Deliver the scripted response asynchronously, like firmware would.
        let response = popScriptedResponse(forCommand: expectedCommand)
        if let response {
            DispatchQueue.global().async { [weak self] in
                self?.injectCommandReport(response)
            }
        }

        while true {
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            if remaining <= 0 {
                stateLock.lock()
                pendingResponse = nil
                pendingSemaphore = nil
                stateLock.unlock()
                return .failure(.timeout)
            }
            let waitResult = sem.wait(timeout: .now() + remaining)
            stateLock.lock()
            let wasDetached = pendingDetached
            let resp = pendingResponse
            pendingResponse = nil
            if wasDetached {
                pendingSemaphore = nil
                pendingDetached = false
                stateLock.unlock()
                return .failure(.transportError("Device detached during exchange"))
            }
            if waitResult == .timedOut || resp == nil {
                pendingSemaphore = nil
                pendingDetached = false
                stateLock.unlock()
                return .failure(.timeout)
            }
            // Same skip rule as BragiDeviceChannel (incl. the resp[0] quirk).
            if let expectedCommand, let r = resp, r.count > offset + 1 {
                if r[offset + 1] != expectedCommand && r[0] == BragiProtocol.notificationInputPrefix {
                    pendingSemaphore = sem
                    stateLock.unlock()
                    continue
                }
            }
            pendingSemaphore = nil
            stateLock.unlock()
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .success((resp!, elapsedMs))
        }
    }

    func sendFireAndForget(packet: [UInt8]) -> IOReturn {
        ioLock.lock()
        defer { ioLock.unlock() }
        scriptLock.lock()
        sentPackets.append(packet)
        let failed = sendFailureStatus
        scriptLock.unlock()
        if let failed { return failed }
        guard hasCommandEndpoint else { return -536870198 /* kIOReturnNotOpen-ish */ }
        return 0 // kIOReturnSuccess
    }

    // MARK: Injection (mirrors BragiDeviceChannel report handling)

    /// Deliver a report on the command endpoint (consumes pending slot).
    func injectCommandReport(_ report: [UInt8]) {
        stateLock.lock()
        let sem = pendingSemaphore
        if sem != nil {
            pendingResponse = report
            pendingSemaphore = nil
        }
        stateLock.unlock()
        sem?.signal()
    }

    /// Deliver a report on the notify endpoint (never touches pending slot).
    func injectNotifyReport(_ report: [UInt8]) {
        if BragiProtocol.isConnectionStatusNotification(report) {
            onAsyncConnectionChange?(groupKey)
            return
        }
        onAnyNotifyReport?(groupKey)
        if let parsed = BragiProtocol.parseButtonEventNotification(report) {
            onVendorButtonMask?(groupKey, parsed.childId, parsed.bitmask)
        }
    }

    private func popScriptedResponse(forCommand expectedCommand: UInt8?) -> [UInt8]? {
        scriptLock.lock()
        defer { scriptLock.unlock() }
        if let expectedCommand, var queue = responsesByCommand[expectedCommand], !queue.isEmpty {
            let first = queue.removeFirst()
            responsesByCommand[expectedCommand] = queue
            return first
        }
        if !fifoResponses.isEmpty {
            return fifoResponses.removeFirst()
        }
        return nil
    }
}

// MARK: - Tests

final class FakeHIDChannelTests: XCTestCase {
    private func notificationReport(commandEcho: UInt8 = 0x7F) -> [UInt8] {
        var pkt = [UInt8](repeating: 0, count: 64)
        pkt[0] = BragiProtocol.notificationInputPrefix
        pkt[1] = commandEcho
        return pkt
    }

    func testExchangeSkipsInjectedNotificationThenReturnsResponse() {
        let fake = FakeHIDChannel()
        fake.scriptInjectedReports([notificationReport()])
        fake.scriptGetPropertyResponse(property: BragiProtocol.Property.vid, value: UInt32(corsairVendorID))

        let pkt = BragiProtocol.buildGetProperty(property: BragiProtocol.Property.vid)
        let result = fake.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: 0, timeout: 1.0)
        switch result {
        case .success((let report, _)):
            switch BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.get) {
            case .success(let value):
                XCTAssertEqual(value, UInt32(corsairVendorID))
            case .failure(let error):
                XCTFail("Unexpected parse failure: \(error)")
            }
        case .failure(let error):
            XCTFail("Expected success after skipping notification, got \(error)")
        }
    }

    func testPrefixedZeroFramingSkipRuleQuirkIsCharacterized() {
        // Known quirk (ARCHITECTURE §1): the skip test reads resp[0], so a
        // prefixedZero notification ([0x00, 0x01, ...]) is NOT skipped —
        // it is returned as if it were the response. This test pins that
        // behaviour; a fix must be its own PR and update this test.
        let fake = FakeHIDChannel()
        var prefixedNotification = [UInt8](repeating: 0, count: 64)
        prefixedNotification[0] = 0x00
        prefixedNotification[1] = BragiProtocol.notificationInputPrefix
        prefixedNotification[2] = 0x7F
        fake.scriptInjectedReports([prefixedNotification])
        fake.scriptGetPropertyResponse(property: BragiProtocol.Property.vid, value: UInt32(corsairVendorID), framing: .prefixedZero)

        let pkt = BragiProtocol.buildGetProperty(property: BragiProtocol.Property.vid, framing: .prefixedZero)
        let result = fake.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: 1, timeout: 1.0)
        switch result {
        case .success((let report, _)):
            // Quirk: the notification won the pending slot.
            XCTAssertEqual(report[1], BragiProtocol.notificationInputPrefix)
            XCTAssertEqual(report[2], 0x7F)
        case .failure(let error):
            XCTFail("Characterization expects the notification to be returned, got \(error)")
        }
    }

    func testExchangeTimesOutWithoutScriptedResponse() {
        let fake = FakeHIDChannel()
        let pkt = BragiProtocol.buildPing()
        let start = CFAbsoluteTimeGetCurrent()
        let result = fake.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.15)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        if case .failure(.timeout) = result {
            XCTAssertGreaterThan(elapsed, 0.1)
            XCTAssertLessThan(elapsed, 1.0)
        } else {
            XCTFail("Expected timeout, got \(result)")
        }
    }

    func testDisconnectDuringExchangeAbortsImmediately() {
        // Phase 4a behaviour change (ARCHITECTURE §3): detach wakes the
        // waiting exchange immediately instead of letting it run into its
        // timeout. The fake mirrors the real channel's wake-up.
        let fake = FakeHIDChannel()
        let pkt = BragiProtocol.buildPing()
        let start = CFAbsoluteTimeGetCurrent()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            _ = fake.detachAll()
        }
        let result = fake.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 5.0)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        if case .failure(.transportError(let message)) = result {
            XCTAssertTrue(message.contains("detached"), "Expected detach error, got: \(message)")
            XCTAssertLessThan(elapsed, 1.0, "Exchange must abort immediately on detach, not after its 5s timeout")
        } else {
            XCTFail("Expected immediate detach failure, got \(result)")
        }
    }

    func testParallelExchangesSerializeWithoutCrossTalk() {
        let fake = FakeHIDChannel()
        // Distinct values; each exchange must get its own response in order.
        for value in [UInt32(0x1111), UInt32(0x2222), UInt32(0x3333), UInt32(0x4444)] {
            fake.scriptGetPropertyResponse(property: BragiProtocol.Property.vid, value: value)
        }
        let pkt = BragiProtocol.buildGetProperty(property: BragiProtocol.Property.vid)
        var results: [UInt32] = []
        let resultsLock = NSLock()
        let group = DispatchGroup()
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                if case .success((let report, _)) = fake.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: 0, timeout: 2.0),
                   case .success(let value) = BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.get) {
                    resultsLock.lock()
                    results.append(value)
                    resultsLock.unlock()
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(Set(results), Set([UInt32(0x1111), UInt32(0x2222), UInt32(0x3333), UInt32(0x4444)]))
        XCTAssertEqual(results.count, 4)
    }

    func testNotifyReportsDoNotConsumePendingExchange() {
        let fake = FakeHIDChannel()
        var vendorMaskReceived: (String, UInt8, UInt32)?
        let maskLock = NSLock()
        fake.onVendorButtonMask = { key, child, mask in
            maskLock.lock()
            vendorMaskReceived = (key, child, mask)
            maskLock.unlock()
        }
        fake.scriptGetPropertyResponse(property: BragiProtocol.Property.vid, value: 42)

        // In-flight exchange + notify report with a button event.
        let pkt = BragiProtocol.buildGetProperty(property: BragiProtocol.Property.vid)
        let exchangeGroup = DispatchGroup()
        exchangeGroup.enter()
        var exchangeResult: Result<([UInt8], TimeInterval), BragiError>?
        DispatchQueue.global().async {
            defer { exchangeGroup.leave() }
            exchangeResult = fake.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: 0, timeout: 2.0)
        }
        // Notify (Usage 2): [prefix, 0x02 button-event, mask LE...] child 0.
        fake.injectNotifyReport([0x01, BragiProtocol.notificationButtonEvent, 0x05, 0, 0, 0])
        XCTAssertEqual(exchangeGroup.wait(timeout: .now() + 3), .success)
        maskLock.lock()
        let mask = vendorMaskReceived
        maskLock.unlock()
        XCTAssertEqual(mask?.0, fake.groupKey)
        XCTAssertEqual(mask?.1, 0)
        XCTAssertEqual(mask?.2, 0x05)
        if case .success((let report, _)) = exchangeResult,
           case .success(let value) = BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.get) {
            XCTAssertEqual(value, 42)
        } else {
            XCTFail("Notify report disturbed the pending exchange: \(String(describing: exchangeResult))")
        }
    }

    func testSendFailureIsReportedAsTransportError() {
        let fake = FakeHIDChannel()
        fake.sendFailureStatus = -536870164 // kIOReturnNoDevice-ish
        let pkt = BragiProtocol.buildPing()
        let result = fake.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.5)
        if case .failure(.transportError) = result {
            // expected
        } else {
            XCTFail("Expected transportError on send failure, got \(result)")
        }
    }

    func testNoCommandEndpointFailsFast() {
        let fake = FakeHIDChannel()
        fake.hasCommandEndpoint = false
        fake.scriptGetPropertyResponse(property: BragiProtocol.Property.vid, value: 1)
        let pkt = BragiProtocol.buildPing()
        let start = CFAbsoluteTimeGetCurrent()
        let result = fake.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 2.0)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        if case .failure(.transportError) = result {
            XCTAssertLessThan(elapsed, 0.5, "Missing endpoint must fail fast, not wait for timeout")
        } else {
            XCTFail("Expected fast transportError, got \(result)")
        }
    }
}
