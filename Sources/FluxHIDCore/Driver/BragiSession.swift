// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Bragi transaction layer (Phase 4a extraction from `FluxHIDManager`).
///
/// Owns every Bragi-specific sequence — framing detection, property
/// get/set, software-lighting handle open/probe, K65 PLUS `0x6D60`
/// lighting, and RGB frame rendering — against `HIDChannelProtocol`.
/// The manager stays a coordinator (discovery, timers, snapshots,
/// callbacks); the session is the single writer of channel state
/// (framing/layout/zones), per docs/ARCHITECTURE.md §1.
///
/// All methods assume the caller already serialized execution (today:
/// the manager's `workQueue`). They perform no queueing of their own.
final class BragiSession {
    private let channel: any HIDChannelProtocol

    init(channel: any HIDChannelProtocol) {
        self.channel = channel
    }

    var framing: BragiFraming {
        channel.detectedFraming ?? .standard
    }

    // MARK: - Framing & properties

    func ensureFraming() -> BragiFraming {
        if let existing = channel.detectedFraming {
            return existing
        }
        let pktSize = channel.commandPacketSize
        for candidate in [BragiFraming.standard, BragiFraming.prefixedZero] {
            let pkt = BragiProtocol.buildGetProperty(childId: 0, property: BragiProtocol.Property.vid, framing: candidate, packetSize: pktSize)
            if case .success((let report, _)) = channel.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: candidate.offset, timeout: 0.7),
               case .success(let vidVal) = BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.get, framing: candidate),
               vidVal == UInt32(corsairVendorID) {
                channel.detectedFraming = candidate
                return candidate
            }
        }
        channel.detectedFraming = .standard
        return .standard
    }

    func getProperty(childId: UInt8, property: UInt8, framing: BragiFraming) -> (value: UInt32, latencyMs: Double)? {
        let pkt = BragiProtocol.buildGetProperty(
            childId: childId,
            property: property,
            framing: framing,
            packetSize: channel.commandPacketSize
        )
        switch channel.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: framing.offset, timeout: 0.45) {
        case .success((let report, let latency)):
            switch BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.get, framing: framing) {
            case .success(let val):
                return (val, latency)
            case .failure:
                return nil
            }
        case .failure:
            return nil
        }
    }

    @discardableResult
    func setProperty(childId: UInt8, property: UInt8, value: UInt16, framing: BragiFraming) -> Bool {
        let pkt = BragiProtocol.buildSetProperty(
            childId: childId,
            property: property,
            value: value,
            framing: framing,
            packetSize: channel.commandPacketSize
        )
        switch channel.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.4) {
        case .success((let report, _)):
            if case .success = BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.set, framing: framing) {
                return true
            }
            return false
        case .failure:
            return false
        }
    }

    func readFirmware(childId: UInt8, framing: BragiFraming) -> String? {
        guard let res = getProperty(childId: childId, property: BragiProtocol.Property.appVersion, framing: framing) else {
            return nil
        }
        return BragiProtocol.formatFirmwareVersion(res.value)
    }

    func readRadioFirmware(childId: UInt8, framing: BragiFraming) -> String? {
        guard let res = getProperty(childId: childId, property: BragiProtocol.Property.radioAppVersion, framing: framing) else {
            return nil
        }
        return BragiProtocol.formatFirmwareVersion(res.value)
    }

    // MARK: - K65 PLUS Wireless lighting (0x6D60)

    /// Sends K65 PLUS Wireless lighting over handle `0x01` while keeping
    /// the keyboard in Hardware Mode. Returns a diagnostic trace.
    func applyK65PlusWirelessLighting(config: RGBConfig, to device: PeripheralState) -> [String] {
        let framing = self.framing
        let pktSize = channel.commandPacketSize
        let child = device.childId
        var trace: [String] = []

        // 1. Always keep Hardware Mode active on K65 PLUS Wireless
        let modeOK = setProperty(childId: child, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
        trace.append("setHardwareMode=\(modeOK)")

        // 2. Close handle 0x01 cleanly in case a previous transfer left it open
        let closePkt = BragiProtocol.buildCloseHandle(childId: child, handle: BragiProtocol.Handle.generic, framing: framing, packetSize: pktSize)
        _ = channel.exchange(packet: closePkt, expectedCommand: nil, offset: 0, timeout: 0.25)

        // 3. Open handle 0x01 with resource 0x6D60
        let openPkt = BragiProtocol.buildOpenHandle(
            childId: child,
            handle: BragiProtocol.Handle.generic,
            resource: BragiProtocol.Resource.k65PlusLighting,
            framing: framing,
            packetSize: pktSize
        )
        let openRes = channel.exchange(packet: openPkt, expectedCommand: BragiProtocol.Command.openHandle, offset: framing.offset, timeout: 0.4)
        if case .success((let resp, _)) = openRes {
            trace.append(String(format: "open(0x6D60)=[cmd:0x%02X,st:0x%02X]", resp[1], resp[2]))
        } else {
            trace.append("open(0x6D60)=err")
        }
        Thread.sleep(forTimeInterval: 0.05)

        // 4. Probe handle 0x01
        let probePkt = BragiProtocol.buildProbeHandle(childId: child, handle: BragiProtocol.Handle.generic, framing: framing, packetSize: pktSize)
        let probeRes = channel.exchange(packet: probePkt, expectedCommand: BragiProtocol.Command.probeHandle, offset: framing.offset, timeout: 0.4)
        if case .success((let resp, _)) = probeRes {
            trace.append(String(format: "probe=[cmd:0x%02X,st:0x%02X]", resp[1], resp[2]))
        }

        // 5. Write chunked color/effect packets with ACK per packet
        let chunks = BragiProtocol.buildK65PlusWirelessLightingPackets(
            childId: child,
            config: config,
            batteryPercent: device.batteryPercent,
            framing: framing,
            packetSize: pktSize
        )
        for (i, pkt) in chunks.enumerated() {
            let res = channel.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.4)
            if case .success((let resp, _)) = res {
                trace.append(String(format: "chunk%d=[cmd:0x%02X,st:0x%02X]", i, resp[1], resp[2]))
            } else {
                trace.append("chunk\(i)=err")
            }
        }

        // 6. Close handle 0x01 and apply brightness + Hardware Mode
        _ = channel.exchange(packet: closePkt, expectedCommand: nil, offset: 0, timeout: 0.25)
        _ = setProperty(childId: child, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
        let bright = config.effect == .off ? 0 : UInt16(min(1000, max(0, config.brightnessPercent * 10)))
        let brightOK = setProperty(childId: child, property: BragiProtocol.Property.brightness, value: bright, framing: framing)
        trace.append("brightness(\(bright))=\(brightOK)")
        return trace
    }

    // MARK: - Software lighting

    /// Keep-alive (`0x12`) while a device is in software mode; otherwise the
    /// firmware drops back to hardware mode after a timeout.
    func keepAlive(childId: UInt8, framing: BragiFraming) {
        let packet = BragiProtocol.buildPing(
            childId: childId,
            framing: framing,
            packetSize: channel.commandPacketSize
        )
        _ = channel.sendFireAndForget(packet: packet)
    }

    func ensureSoftwareLightingOpen(for device: PeripheralState) {
        let framing = self.framing
        let pktSize = channel.commandPacketSize

        _ = setProperty(childId: device.childId, property: BragiProtocol.Property.mode, value: DeviceMode.software.rawValue, framing: framing)

        if channel.lightingLayout(forChild: device.childId) == nil {
            let openPlanar = BragiProtocol.buildOpenHandle(
                childId: device.childId,
                handle: BragiProtocol.Handle.lighting,
                resource: BragiProtocol.Resource.lighting,
                framing: framing,
                packetSize: pktSize
            )
            var planarOK = false
            if case .success((let resp, _)) = channel.exchange(packet: openPlanar, expectedCommand: nil, offset: 0, timeout: 0.35) {
                switch BragiProtocol.parsePropertyResponse(resp, expectedCommand: BragiProtocol.Command.openHandle, framing: framing) {
                case .success:
                    planarOK = true
                case .failure(.deviceError(0x03)):
                    let closePkt = BragiProtocol.buildCloseHandle(childId: device.childId, handle: BragiProtocol.Handle.lighting, framing: framing, packetSize: pktSize)
                    _ = channel.exchange(packet: closePkt, expectedCommand: nil, offset: 0, timeout: 0.25)
                    if case .success((let retryResp, _)) = channel.exchange(packet: openPlanar, expectedCommand: nil, offset: 0, timeout: 0.35),
                       case .success = BragiProtocol.parsePropertyResponse(retryResp, expectedCommand: BragiProtocol.Command.openHandle, framing: framing) {
                        planarOK = true
                    }
                default:
                    break
                }
            }

            if planarOK {
                channel.setLightingLayout(.planarRGB, forChild: device.childId)
            } else {
                let openAlt = BragiProtocol.buildOpenHandle(
                    childId: device.childId,
                    handle: BragiProtocol.Handle.lighting,
                    resource: BragiProtocol.Resource.altLighting,
                    framing: framing,
                    packetSize: pktSize
                )
                _ = channel.exchange(packet: openAlt, expectedCommand: nil, offset: 0, timeout: 0.35)
                channel.setLightingLayout(.altInterleavedRGB, forChild: device.childId)
            }

            // Probe actual handle size so zone count matches real hardware
            let probePkt = BragiProtocol.buildProbeHandle(childId: device.childId, handle: BragiProtocol.Handle.lighting, framing: framing, packetSize: pktSize)
            if case .success((let probeResp, _)) = channel.exchange(packet: probePkt, expectedCommand: nil, offset: 0, timeout: 0.35),
               case .success(let byteLen) = BragiProtocol.parseProbeHandleSize(probeResp, framing: framing),
               byteLen >= 3 {
                let inferredZones = Int(byteLen) / 3
                if inferredZones > 0 && inferredZones <= 300 {
                    channel.setProbedZoneCount(inferredZones, forChild: device.childId)
                }
            }
        }
    }

    func renderRGBFrame(config: RGBConfig, phase: Double, device: PeripheralState) {
        let framing = self.framing
        let layout = channel.lightingLayout(forChild: device.childId) ?? .planarRGB
        let zones = channel.probedZoneCount(forChild: device.childId) ?? device.capabilities.ledZoneCount
        let colors = RGBEffectEngine.generateFrame(
            config: config,
            zoneCount: zones,
            phase: phase,
            batteryPercent: device.batteryPercent
        )
        let packets = BragiProtocol.buildLightingPackets(
            childId: device.childId,
            handle: BragiProtocol.Handle.lighting,
            colors: colors,
            layout: layout,
            framing: framing,
            packetSize: channel.commandPacketSize
        )
        if packets.count == 1 {
            _ = channel.sendFireAndForget(packet: packets[0])
        } else {
            for pkt in packets {
                _ = channel.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.15)
            }
        }
    }

    func restoreHardwareMode(device: PeripheralState) {
        let framing = self.framing
        let pkt = BragiProtocol.buildSetProperty(
            childId: device.childId,
            property: BragiProtocol.Property.mode,
            value: DeviceMode.hardware.rawValue,
            framing: framing,
            packetSize: channel.commandPacketSize
        )
        _ = channel.sendFireAndForget(packet: pkt)
    }
}
