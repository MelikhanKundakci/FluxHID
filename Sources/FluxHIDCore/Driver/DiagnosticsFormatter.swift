// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Generates anonymized Markdown diagnostic reports for GitHub device-support and bug issues.
public enum DiagnosticsFormatter {
    /// Marketing version from the app bundle (`CFBundleShortVersionString`), or
    /// `"unknown"` when running outside a bundle (tests, `swift run`).
    public static var bundleAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    public static func markdownReport(
        devices: [PeripheralState],
        hubWarnings: [USBHubWarning],
        icueStatus: ICUEStatus,
        appVersion: String? = nil,
        /// Optional input-path telemetry (tap latency + swallow reasons).
        inputTelemetry: TapTelemetry? = nil,
        /// Optional pointer-settings state (acceleration override).
        pointerStatus: PointerSettingsStatus? = nil
    ) -> String {
        let appVersion = appVersion ?? bundleAppVersion
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64 (Apple Silicon)"
        #elseif arch(x86_64)
        let arch = "x86_64 (Intel)"
        #else
        let arch = "unknown"
        #endif

        var lines: [String] = []
        lines.append("### FluxHID Device Dump")
        lines.append("- **App Version:** `\(appVersion)`")
        lines.append("- **macOS:** `\(osVersion)`")
        lines.append("- **Architecture:** `\(arch)`")
        lines.append("- **Registered Drivers:** \(DriverRegistry.shared.registeredDrivers().map { "`\($0.driverID)`" }.joined(separator: ", "))")
        lines.append("")

        if devices.isEmpty {
            lines.append("#### Connected Peripherals (0)")
            lines.append("_None detected._")
        } else {
            lines.append("#### Connected Peripherals (\(devices.count))")
            for dev in devices {
                let fw = dev.firmwareVersion ?? "n/a"
                let rate = dev.pollingRate?.shortLabel ?? "n/a"
                let dpi = dev.dpiX.map { "\($0)" } ?? "n/a"
                let bat = dev.batteryPercent.map { "\($0)%" } ?? "n/a"
                lines.append(
                    "- **\(dev.name)** | Kind: `\(dev.kind.rawValue)` | Protocol: `\(dev.protocolKind.rawValue)` | " +
                    "VID: `0x\(String(format: "%04X", dev.vid))` | PID: `\(dev.pidHex)` | ChildID: `\(dev.childId)` | " +
                    "FW: `\(fw)` | Poll: `\(rate)` | DPI: `\(dpi)` | Battery: `\(bat)` | Zones: `\(dev.capabilities.ledZoneCount)` | Loc: `\(dev.locationHex)`"
                )
            }
        }

        if !hubWarnings.isEmpty {
            lines.append("")
            lines.append("#### 2.4 GHz USB Hub Warnings")
            for w in hubWarnings {
                lines.append("- Hub Group `\(w.hubGroupHex)`: \(w.receivers.joined(separator: " + ")) (`\(w.locationIDs.joined(separator: ", "))`)")
            }
        }

        if icueStatus.hasKillableConflicts || !icueStatus.systemExtensions.isEmpty {
            lines.append("")
            lines.append("#### Vendor Background Software")
            if !icueStatus.activeHIDConflicts.isEmpty {
                lines.append("- User processes: \(icueStatus.activeHIDConflicts.map(\.name).joined(separator: ", "))")
            }
            if !icueStatus.rootBackgroundServices.isEmpty {
                lines.append("- Root services: \(icueStatus.rootBackgroundServices.map(\.name).joined(separator: ", "))")
            }
            if !icueStatus.systemExtensions.isEmpty {
                lines.append("- DriverKit extensions: \(icueStatus.systemExtensions.count) active")
            }
        }

        if let inputTelemetry {
            lines.append("")
            lines.append("#### Input Path")
            lines.append(
                String(
                    format: "- Tap callback: avg %.0f µs | p99 %.0f µs | max %.0f µs | %.0f events/s",
                    inputTelemetry.averageMicros,
                    inputTelemetry.p99Micros,
                    inputTelemetry.maxMicros,
                    inputTelemetry.eventsPerSecond
                )
            )
            let chatter = inputTelemetry.swallowedByReason[.chatter] ?? 0
            let guardWindow = inputTelemetry.swallowedByReason[.guardWindow] ?? 0
            let binding = inputTelemetry.swallowedByReason[.binding] ?? 0
            lines.append(
                "- Events: \(inputTelemetry.eventCount) | passed: \(inputTelemetry.passedCount) | " +
                "swallowed — chatter: \(chatter), guard/phantom: \(guardWindow), binding: \(binding)"
            )
        }

        if let pointerStatus {
            lines.append("")
            lines.append("#### Pointer Settings")
            lines.append(
                "- Current: acceleration \(pointerStatus.current.linear == true ? "off (linear)" : "on") | " +
                "scaling \(pointerStatus.current.scaling.map { String(format: "%.2f", $0) } ?? "n/a")"
            )
            if let originals = pointerStatus.originals {
                lines.append(
                    "- Recorded originals: acceleration \(originals.linear == true ? "off (linear)" : "on") | " +
                    "scaling \(originals.scaling.map { String(format: "%.2f", $0) } ?? "n/a")"
                )
            }
            lines.append("- Written by FluxHID: \(pointerStatus.isOwnedByFluxHID ? "yes" : "no")")
        }

        return lines.joined(separator: "\n")
    }
}
