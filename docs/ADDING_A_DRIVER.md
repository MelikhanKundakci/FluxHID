# Adding a Peripheral Driver to FluxHID

FluxHID supports new **devices** (by USB Product ID) and new **hardware
vendors** behind a driver seam. This document describes the seam *as it
actually works today* (Phase 5a). Read it before writing a driver —
several shortcuts that look plausible do not work.

---

## Architecture Overview

```
Sources/
├── FluxHIDCore/
│   ├── Driver/
│   │   ├── PeripheralDriver.swift   <-- Identification contract + DriverRegistry
│   │   ├── FluxHIDManager.swift     <-- IOHIDManager discovery (registry matching), timers, snapshots
│   │   ├── HIDTransport.swift       <-- HIDChannelProtocol + BragiDeviceChannel (IOKit endpoint + exchange)
│   │   ├── BragiSession.swift       <-- Bragi transactions (pattern for new vendors)
│   │   └── BragiProtocol.swift      <-- Pure-Swift packet builders & parsers
│   ├── Input/                       <-- Universal CGEventTap (Anti-Chatter, Navigation, Macros)
│   ├── Models/                      <-- DeviceModels (VIDPID catalog), ProfileModels, AppSettings
│   └── Localization/L10n.swift      <-- tables per submitted language (EN fallback)
└── FluxHID/                         <-- SwiftUI Menu Bar + Card Dashboard
```

Notice that **Input Engine** features (Anti-Chatter, universal Back/Forward
side-button navigation, mouse-only reverse scroll, linear tracking, key
remaps, macros) already work universally across **all brands** — they never
need a driver. Drivers add hardware telemetry & control (battery %, DPI,
polling rate, RGB) and are consulted for each device's capabilities.

## How the seam works (the honest version)

`PeripheralDriver` is **identification only**:

- `matchingCriteria` (VID + usage page [+ usage]) builds the IOKit matching
  dictionaries in `FluxHIDManager.registryMatchingDictionaries()`.
- `matches(vendorID:productID:)` / `matches(vendorID:productID:usagePage:)`
  decide naming/ownership; `driver(forVendorID:productID:usagePage:)` is
  what discovery asks.
- `claimsControlEndpoint(usagePage:usage:)` decides whether the endpoint is
  *opened* for control traffic. Until a vendor session exists this is
  Bragi-only (`0xFF42`); everything else is listed passively and **never
  opened**. Registering a driver alone therefore yields a *named* device
  with working input-engine features but no hardware telemetry — not a
  working vendor driver.
- `describeDevice` names devices via the `(vid, pid)` catalog
  (`KnownHIDDevice.lookup`); unknown devices fall back to name heuristics.

There are deliberately **no capability methods** (`battery()`, `setDPI()`, …)
on the protocol. They are derived only when a second real protocol exists
(Rule of Three, Phase 7) — until then, hardware commands dispatch by
capability flags (`supportsDPI`, `supportsRGB`, …) for identification, and
the Bragi session implements the Bragi wire protocol.

UI hardware sections are capability-gated (`supportsDPI` /
`supportsPollingRate` / `supportsAngleSnapping` / `supportsRGB` /
`supportsBrightness`), with two honest exceptions that stay Bragi-only
until a second session exists: `DeviceMode` hardware/software switching
and the RGB session paths in `FluxHIDManager` (see `BragiSession`).

---

## Option A: Adding a New Product ID (Same Vendor)

1. Connect your device and run:
   ```bash
   swift run fluxhid-probe
   ```
   Or open **FluxHID → Diagnostics & Settings → Copy Device Dump for GitHub**.
2. Add your device to `KnownHIDDevice.catalog` in
   `Sources/FluxHIDCore/Models/DeviceModels.swift` (keyed by `(vid, pid)`):
   ```swift
   KnownHIDDevice(vid: 0x1B1C, pid: 0x1234, name: "CORSAIR EXAMPLE MOUSE", kind: .mouse, supportsDPI: true, ledZoneCount: 4)
   ```
3. Add a unit test in `Tests/FluxHIDTests/BragiProtocolTests.swift`.

## Option B: Adding a New Vendor Driver (e.g. Logitech, Keychron, Razer)

This is a *multi-step* change. Registration alone is step 1 of 4:

**1. Identification driver.** Create e.g. `LogitechHIDPPDriver.swift`:

```swift
import Foundation

public final class LogitechHIDPPDriver: PeripheralDriver, @unchecked Sendable {
    public let driverID = "dev.fluxhid.driver.logitech-hidpp"
    public let displayName = "Logitech HID++ 2.0"
    public let supportedVendorIDs: Set<UInt16> = [0x046D]
    public let supportedUsagePages: Set<UInt32> = [0xFF00, 0xFF43]

    public init() {}

    public func matches(vendorID: UInt16, productID: UInt16) -> Bool {
        vendorID == 0x046D
    }

    public func matches(vendorID: UInt16, productID: UInt16, usagePage: UInt32) -> Bool {
        vendorID == 0x046D && supportedUsagePages.contains(usagePage)
    }

    public func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice {
        KnownHIDDevice(
            vid: vendorID,
            pid: productID,
            name: fallbackName ?? String(format: "Logitech Device (0x%04X)", productID),
            kind: .mouse,
            supportsDPI: true,
            supportsLighting: false
        )
    }
}
```

Register it (`DriverRegistry` default drivers or `FluxHIDManager(registry:)`).
At this point the device is *discovered and named*, input-engine features
work, and hardware controls stay capability-gated off.

**2. Codec + session.** Add a pure codec (`LogitechHIDPPProtocol`, like
`BragiProtocol`) and a session (`LogitechHIDPPSession`, like
`BragiSession`) implementing transactions against `HIDChannelProtocol`.
Note HID++ realities the Bragi channel cannot express as-is: feature-index
discovery, Bolt/Unifying `deviceIndex` multiplexing on one receiver
interface, and notification demux by `(deviceIndex, featureIndex)` — the
session/channel must grow a pending-map (tracked for Phase 7).

**3. Wire-up.** Extend `handleDeviceMatched` admission to your driver's
`claimsControlEndpoint` pages, add probing for the new protocol kind, and
route setters by capability to the new session. Add `HIDProtocolKind`
only with the real protocol.

**4. Tests + fixtures.** Pure-codec unit tests plus anonymized report
fixtures from real hardware (see Phase 6 Bluetooth matrix). Never open
unknown vendor pages blindly.

Keep all low-level packet encoders/decoders as **pure Swift functions**
(like `BragiProtocol`) so they can be verified with `swift test` without
physical hardware in CI.

---

## Contribution Guidelines & Licensing

- **Clean-room rule:** Please do **not** copy/paste GPL-licensed source code from third-party repositories. Use public HID specifications or clean-room packet observations so FluxHID remains cleanly MIT-licensed.
- **Pull Request checklist:**
  - `swift test` passes with zero failures.
  - `./scripts/build-app.sh` builds a valid Universal Binary (`arm64` + `x86_64`).
  - New UI strings are added to `L10n.swift` for *every* language in `L10n.tables` (EN is the automatic fallback; the parity test enforces completeness).
  - No `Co-authored-by` trailers; commits are authored by the contributor only.


## Reference: HID++ feature tables

The Logitech implementation (`LogitechSession` + `HIDPPProtocol`) reads the
`0x0001` feature table once per connection, gates every capability on it,
and keeps per-device state keyed by device identity. Use it as the reference
for a second vendor: discovery first, then pure codecs, then a serialized
session, then UI capabilities.
