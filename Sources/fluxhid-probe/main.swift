// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import Foundation

print("=== FluxHID Hardware Probe ===")
print("Scanning IOHIDManager for 0x1B1C peripherals (Bragi + Legacy NXP + Standard HID)...")

let result = FluxHIDManager.runOneShotProbe()

if !result.iCUEStatus.activeHIDConflicts.isEmpty {
    print("\n[!] Active user-level iCUE processes detected:")
    for proc in result.iCUEStatus.activeHIDConflicts {
        print("    - \(proc.displayLabel)")
    }
} else {
    print("\n[OK] No active user-level iCUE app detected.")
}

if !result.iCUEStatus.rootBackgroundServices.isEmpty {
    print("\n[!] Root-owned iCUE background service(s) detected:")
    for proc in result.iCUEStatus.rootBackgroundServices {
        print("    - \(proc.displayLabel)")
    }
    print("    (Stoppable inside FluxHID via Admin authorization)")
}

if !result.iCUEStatus.systemExtensions.isEmpty {
    print("\n[i] Registered DriverKit system extension(s):")
    for ext in result.iCUEStatus.systemExtensions {
        print("    - \(ext)")
    }
    print("    (Removed when uninstalling iCUE via scripts/uninstall-icue.sh)")
}

if !result.hubWarnings.isEmpty {
    print("\n[!] 2.4 GHz USB Hub Co-Location Warning:")
    for warning in result.hubWarnings {
        print("    Hub Group \(warning.hubGroupHex): \(warning.receivers.joined(separator: " + "))")
        print("    Locations: \(warning.locationIDs.joined(separator: ", "))")
    }
}

print("\nDetected Peripherals (\(result.devices.count)):")
if result.devices.isEmpty {
    print("  (none found)")
} else {
    for dev in result.devices {
        print("  • \(dev.name)")
        print("    Kind: \(dev.kind.rawValue) | Protocol: \(dev.protocolKind.rawValue) | VID: 0x\(String(format: "%04X", dev.vid)) | PID: \(dev.pidHex) | ChildID: \(dev.childId) | Location: \(dev.locationHex)")
        if let serial = dev.serialNumber {
            print("    Serial: \(serial)")
        }
        if let fw = dev.firmwareVersion {
            print("    Firmware: \(fw)")
        }
        if let bat = dev.batteryPercent {
            print("    Battery: \(bat)% (\(dev.batteryStatus.displayName(in: .english)))")
        }
        if let rate = dev.pollingRate {
            let suffix = dev.capabilities.pollingRateReadOnly ? " (Fixed by wireless firmware)" : ""
            print("    Polling Rate: \(rate.shortLabel)\(suffix)")
        }
        if let dpi = dev.dpiX {
            print("    DPI: \(dpi) | Zones: \(dev.capabilities.ledZoneCount)")
        } else if dev.capabilities.ledZoneCount > 0 {
            print("    RGB Zones: \(dev.capabilities.ledZoneCount)")
        }
        if let lat = dev.lastLatencyMs {
            print(String(format: "    HID Latency: %.2f ms", lat))
        }
        if dev.packetErrors > 0 {
            print("    Packet Errors: \(dev.packetErrors)")
        }
    }
}

if CommandLine.arguments.contains("--restore-lighting") {
    print("\nRestoring K65 PLUS Wireless Hardware Mode + RGB...")
    let manager = FluxHIDManager()
    let sem = DispatchSemaphore(value: 0)
    var found: [PeripheralState] = []
    manager.onDevicesChanged = { devs in
        found = devs
        sem.signal()
    }
    manager.start(pollIntervalSeconds: 60)
    _ = sem.wait(timeout: .now() + 2.5)
    Thread.sleep(forTimeInterval: 0.4)
    let k65List = (manager.snapshotDevices().isEmpty ? found : manager.snapshotDevices())
        .filter { KnownHIDDevice.isK65PlusWireless(pid: $0.pid) }
    if k65List.isEmpty {
        print("  No K65 PLUS Wireless found.")
    } else {
        let cfg = RGBConfig(effect: .rainbowWave, primaryColorHex: "#00D4FF", brightnessPercent: 85, speed: 1.0)
        for dev in k65List {
            let trace = manager.applyK65PlusWirelessLightingBlocking(config: cfg, to: dev)
            print("  K65 PLUS trace: \(trace.joined(separator: " | "))")
        }
        print("  Sent K65 PLUS Wireless 0x6D60 hardware rainbow + 85% brightness.")
    }
    manager.stop()
}

print("\nDone.")
