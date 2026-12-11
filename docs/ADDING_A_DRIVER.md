# Adding a Peripheral Driver to FluxHID

FluxHID is structured so contributors can easily add support for new **devices** (by USB Product ID) or **entirely new hardware vendors** (Logitech HID++, Razer, Keychron, etc.) without touching the macOS input engine or UI.

---

## Architecture Overview

```
Sources/
├── FluxHIDCore/
│   ├── Driver/
│   │   ├── PeripheralDriver.swift   <-- Driver contract + DriverRegistry
│   │   ├── FluxHIDManager.swift     <-- IOHIDManager multi-vendor discovery
│   │   ├── HIDTransport.swift       <-- Thread-safe IOKit HID endpoint transport
│   │   └── BragiProtocol.swift      <-- Pure-Swift packet builders & parsers
│   ├── Input/                       <-- Universal CGEventTap (Anti-Chatter, Swipes, Macros)
│   ├── Models/                      <-- DeviceModels, ProfileModels, AppSettings
│   └── Localization/L10n.swift      <-- EN / DE strings
└── FluxHID/                         <-- SwiftUI Menu Bar + Card Dashboard
```

Notice that **Input Engine** features (Anti-Chatter, universal Back/Forward side-button navigation, mouse-only reverse scroll, linear tracking, key remaps, macros) already work universally across **all brands**. Hardware drivers add deep telemetry & device control (battery %, DPI stages, polling rate, RGB lighting).

---

## Option A: Adding a New Product ID (Same Vendor)

1. Connect your device and run:
   ```bash
   swift run fluxhid-probe
   ```
   Or open **FluxHID → Diagnostics & Settings → Copy Device Dump for GitHub**.
2. Add your device's PID to `KnownHIDDevice.catalog` in `Sources/FluxHIDCore/Models/DeviceModels.swift`:
   ```swift
   KnownHIDDevice(pid: 0x1234, name: "CORSAIR EXAMPLE MOUSE", kind: .mouse, supportsDPI: true, ledZoneCount: 4)
   ```
3. Add a unit test in `Tests/FluxHIDTests/BragiProtocolTests.swift`.

---

## Option B: Adding a New Vendor Driver (e.g. Logitech, Keychron, Razer)

1. Create a new file under `Sources/FluxHIDCore/Driver/`, e.g. `LogitechHIDPPDriver.swift`:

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

2. Register it in `DriverRegistry.init` inside `Sources/FluxHIDCore/Driver/PeripheralDriver.swift`:
   ```swift
   public init(drivers: [PeripheralDriver] = [CorsairBragiDriver(), LogitechHIDPPDriver()])
   ```
3. Keep all low-level packet encoders/decoders as **pure Swift functions** (like `BragiProtocol`) so they can be verified with `swift test` without requiring physical hardware in CI.

---

## Contribution Guidelines & Licensing

- **Clean-room rule:** Please do **not** copy/paste GPL-licensed source code from third-party repositories. Use public HID specifications or clean-room packet observations so FluxHID remains cleanly MIT-licensed.
- **Pull Request checklist:**
  - `swift test` passes with zero failures.
  - `./scripts/build-app.sh` builds a valid Universal Binary (`arm64` + `x86_64`).
  - New UI strings are added to `L10n.swift` (English + German).
