<p align="center">
  <img src="docs/assets/banner.png" alt="FluxHID Banner" width="100%" />
</p>

<h1 align="center">FluxHID</h1>

<p align="center">
  <strong>A lightweight, native macOS peripheral control center replacing bloated vendor suites.</strong><br/>
  Deep Corsair Bragi / Slipstream / K65 PLUS hardware control + universal macOS input tools for <em>any</em> mouse or keyboard.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-blue" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Arch-Universal%20(arm64%20%2B%20x86__64)-brightgreen" alt="Universal Binary" />
  <img src="https://img.shields.io/badge/Swift-6.0-orange" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/License-MIT-lightgrey" alt="MIT License" />
</p>

---

## Why FluxHID?

Vendor suites on macOS frequently suffer from memory leaks, background HID packet floods, wireless dropouts, and missing macOS ergonomics. **FluxHID** is built natively in SwiftUI + IOKit HID + CoreGraphics:

- **Zero background bloat:** Lightweight menu bar + card dashboard app, no Electron or Qt runtime.
- **Multi-Device Menu Bar Battery:** Display live battery percentages for all wireless devices (`M 49% · K 84%`), selected devices only, primary only, or icon only.
- **Universal Native Back/Forward Navigation:** Built-in layout-independent Back/Forward actions (`Navigate Back` / `Navigate Forward`) for mouse side buttons — works seamlessly across Safari, Chrome, Finder, and German/US/ISO keyboard layouts.
- **Anti-Chatter (Double-Typing Fix):** Global and per-key debounce filter (`0–120 ms`) via `CGEventTap` without breaking macOS key hold auto-repeat.
- **True macOS Mouse Fixes:** Disable pointer acceleration (linear tracking), reverse mouse wheel scroll **without** changing your MacBook Trackpad, and remap side/middle/vendor buttons to system actions, Sniper DPI, macros, **recorded keyboard shortcuts**, or **apps/URLs**.
- **Per-Device Bindings & DPI:** Button bindings, DPI stages and Sniper DPI are stored per mouse (with the profile as fallback). A HID-activity attribution layer picks the right device even though a CGEventTap cannot identify its source.
- **macOS Action Catalog:** Mission Control, App Exposé, Spaces, screenshots, Lock Screen, media/brightness keys, window/tab shortcuts, clipboard/undo, profile cycling with a short on-screen banner, and a searchable, categorized picker.
- **Full Bragi & K65 PLUS `0x6D60` RGB Engine:** Live RGB preview, Hardware/Onboard mode, Solid Color, Rainbow Wave, Breathing, Color Cycle, Battery Indicator, Off, Brightness, and Sync All Devices.
- **Extensible `PeripheralDriver` Architecture:** Built-in `CorsairBragiDriver` plus a clean `PeripheralDriver` protocol & `DriverRegistry` so contributors can add Logitech HID++, Keychron, or other vendors easily ([docs/ADDING_A_DRIVER.md](docs/ADDING_A_DRIVER.md)).
- **Multilingual UI:** Defaults to English (or auto-detects macOS system language for English & German) with an instant switcher.

---

## Feature Comparison

| Feature | FluxHID | Legacy Vendor Suites on macOS |
| --- | --- | --- |
| Native SwiftUI + Apple Silicon / Intel Universal | ✅ Yes | ❌ Heavy runtime / high RAM |
| Bragi Wireless & Wired HID (`0xFF42`, 64B & 1024B) | ✅ Yes | ⚠️ Frequent HID queue stalls |
| K65 PLUS Wireless `0x6D60` Hardware RGB | ✅ Yes | ⚠️ Limited / unstable |
| Multi-Device Menu Bar Battery (`M 49% · K 84%`) | ✅ Configurable | ❌ Single / unreliable |
| Universal Back/Forward Side Buttons | ✅ Layout-independent | ❌ Requires separate app |
| Software Anti-Chatter (Double-Typing Debounce) | ✅ Global + Per-Key | ❌ Not included |
| Mouse-Only Reverse Scroll (Trackpad Untouched) | ✅ Yes | ❌ Coupled to Trackpad |
| Disable macOS Mouse Acceleration (Linear Mode) | ✅ Yes | ❌ Not included |
| Per-Device Button Bindings, DPI Stages & Sniper DPI | ✅ Yes | ❌ Shared profile |
| Custom Shortcuts / Open App or URL on Mouse Buttons | ✅ Yes | ⚠️ Limited |
| 5 Editable DPI Stages + Sniper DPI + X/Y Split | ✅ Yes | ✅ Yes |
| Per-App Automatic Profile Switching + JSON Export | ✅ Yes | ✅ Yes |
| 2.4 GHz USB Hub Co-Location Diagnostics | ✅ Yes | ❌ Not included |

---

## Supported Hardware

FluxHID's **Input Engine** (Anti-Chatter, Universal Back/Forward navigation, linear mouse, mouse-only scroll, key remaps, macros) works universally with **any** mouse or keyboard on macOS.

Hardware telemetry, DPI, polling rate, sleep timer, and RGB control support **80+ Corsair (`0x1B1C`) devices** via `CorsairBragiDriver`:
- **Receivers:** Slipstream (`0x2B00`, `0x1BA6`), K65 PLUS Receiver (`0x2B07`), K57 / IRONCLAW / HARPOON / DARK CORE receivers
- **Mice:** IRONCLAW RGB WIRELESS SE (`0x2B32`), IRONCLAW (`0x1B5D`, `0x1B4C`), M65 family, SABRE family, SCIMITAR family, DARK CORE family, HARPOON family, NIGHTSABRE, KATAR, GLAIVE, M55, NIGHTSWORD
- **Keyboards:** K65 PLUS WIRELESS (`0x2B10`, `0x2B11`), K65 / K65 MINI, K70 / K70 PRO / K70 CORE / K70 TKL, K100, K95, K55, K57, K60, K63, K68, STRAFE
- **Accessories:** MM800 Polaris, MM700 RGB, ST100 RGB
- **Unknown `0x1B1C` Bragi devices:** Automatically probed dynamically at runtime.

### Logitech (HID++ 2.0)

Supported over **Bolt/Unifying receivers** (multiplexed device indexes) and
**Bluetooth** (direct HID++), with capabilities derived from the device's
own feature table (`0x0001`):
- **Telemetry:** device name (`0x0005`), unified/legacy battery (`0x1004`, `0x1000`)
- **Mice:** DPI read/write (`0x2201`) bounded by the device-reported DPI list,
  report rate (`0x8060`/`0x8061`) where the device advertises it, SmartShift
  mode/threshold/torque (`0x2111`, legacy `0x2110`), model ID and firmware
  via `0x0003`
- **Keyboards:** white backlight read/write (`0x1982`) including live updates
  when brightness is changed with the keyboard's Fn keys
- **Buttons:** the universal remapper covers standard mouse buttons and
  Logitech's vendor-reported extras, per device; DPI up/down/cycle and
  per-device Sniper DPI are available too
- **Live updates:** HID++ notifications refresh DPI/backlight/battery without
  polling; the feature table (`0x0001`) gates everything that is shown

Live-verified: **MX Master 3S** and **MX Keys S** over Bolt and Bluetooth.
The MX Master 3S exposes no adjustable report rate (fixed ~125 Hz) — the
control is hidden for such devices. Other HID++ devices are probed
generically; unsupported features are not shown.

### Support status

| Vendor | Verified live | Notes |
| --- | --- | --- |
| Corsair (`0x1B1C`) | ✅ IRONCLAW RGB WIRELESS SE, K65 PLUS WIRELESS, Slipstream receivers | DPI/RGB/polling/battery; Bluetooth: battery via macOS fallback, RGB/DPI gated |
| Logitech (`0x046D`) | ✅ MX Master 3S, MX Keys S over Bolt and Bluetooth | HID++ 2.0; MX Master 3S has no adjustable report rate (~125 Hz) |
| Razer | ❌ no hardware available | Input engine works; vendor protocol not claimed or live-tested |

**Known limits:** Corsair RGB/DPI generally require the vendor interface
(USB or Slipstream); Bluetooth exposes battery only where macOS does.
Logitech's feature set depends on the device's HID++ table. Community builds
are not notarized (see Gatekeeper note below).

---

## Installation

### Option 1: Homebrew (auto-updates with each GitHub release)
```bash
brew tap melikhankundakci/tap
brew install --cask melikhankundakci/tap/fluxhid
```
Update later with `brew upgrade --cask fluxhid`. The cask downloads the
universal ZIP from GitHub Releases and is bumped automatically on every
stable release (see `.github/workflows/release.yml`).

### Option 2: Download from GitHub Releases
1. Download `FluxHID-*-macOS-Universal.dmg` (or `.zip`) from Releases and drag **FluxHID.app** into `/Applications`.
2. **First-Time Launch (Gatekeeper):** Community builds without Apple Notarization trigger macOS Gatekeeper on first launch. Clear the quarantine flag once in Terminal:
   ```bash
   xattr -cr /Applications/FluxHID.app
   open /Applications/FluxHID.app
   ```

### Option 3: Build from Source
Requirements: macOS 14.0+ and Xcode 16+ / Swift 6.
```bash
git clone https://github.com/MelikhanKundakci/FluxHID.git
cd FluxHID
./scripts/build-app.sh
./scripts/build-dmg.sh   # optional DMG installer
open dist/FluxHID.app
```

### Stable Code Signing (keeps Accessibility across updates)

CI builds are ad-hoc signed, so macOS treats every update as a new app and
drops the Accessibility grant (it must be removed and re-added after each
update). To keep the grant permanently, sign release builds with your Apple
Development identity:

1. Keychain Access → My Certificates → right-click **Apple Development:
   …** → **Export** → save as `fluxhid-signing.p12` with a password.
2. Base64-encode it and copy the output:
   ```bash
   base64 -i fluxhid-signing.p12 | pbcopy
   ```
3. In **FluxHID → Settings → Secrets and variables → Actions**, add:
   - `SIGNING_CERT_P12_BASE64` — the copied base64 text
   - `SIGNING_CERT_PASSWORD` — the password chosen in step 1
   - `SIGNING_IDENTITY` — the identity name from
     `security find-identity -v -p codesigning` (e.g.
     `Apple Development: you@example.com (XXXXXXXXXX)`)
4. Delete the local `.p12` after uploading.

From the next release on, macOS keeps the Accessibility permission because
the app identity stays stable.

### Local Development Loop (fast iteration, stable signing)

Build, install and relaunch into `/Applications` in one step:

```bash
./scripts/install-local.sh          # build + install + launch
./scripts/install-local.sh --test   # run unit tests first
```

Local builds are signed with your **Apple Development** identity (auto-
detected), so macOS Accessibility grants survive rebuilds — no need to
remove/re-add FluxHID after every local update. Pushes and GitHub releases
stay reserved for tested milestones.

### Run CLI Probe & Unit Tests
```bash
swift run fluxhid-probe
swift test
```

---

## Permissions & Stability Tips

1. **Accessibility Permission:** Open **System Settings → Privacy & Security → Accessibility** and enable **FluxHID** for Anti-Chatter, Side-Button Navigation, Mouse-Only Scroll, Remaps, and Macros.
2. **Stopping / Removing iCUE:** FluxHID detects user apps, root background services (`iCUEUpdateService` via Admin prompt), and DriverKit extensions (`VirtualHIDDeviceDriver.dext`). To completely uninstall iCUE, run `./scripts/uninstall-icue.sh`.
3. **2.4 GHz Interference:** Never plug two 2.4 GHz receivers right next to each other on the same USB hub/dock. Use a short USB 2.0 extension cable to separate receivers spatially.

---

## Contributing & Extending

We welcome Pull Requests for new devices and new vendor drivers!
- Read [docs/ADDING_A_DRIVER.md](docs/ADDING_A_DRIVER.md) to add a PID or implement a new `PeripheralDriver`.
- Read [CONTRIBUTING.md](CONTRIBUTING.md) for our clean-room & MIT contribution terms.
- Found an unsupported device? Open **Diagnostics & Settings → Copy Device Dump for GitHub** and submit a Device Support issue.

---

## Credits, Trademark Disclaimer & License

- **Independent Project:** **FluxHID** is an independent, community-driven open-source project and is **not** affiliated with, endorsed by, or sponsored by Corsair Gaming, Inc. All product names and trademarks belong to their respective owners and are used strictly for hardware compatibility identification.
- **Protocol References:** Hardware protocol reverse-engineering references informed by [ckb-next](https://github.com/ckb-next/ckb-next) and [OpenLinkHub](https://github.com/jurkovic-nikola/OpenLinkHub) (clean-room Swift implementation, zero copied GPL source code).
- **License:** Released under the [MIT License](LICENSE).
