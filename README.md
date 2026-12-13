<p align="center">
  <img src="docs/assets/banner.png" alt="FluxHID Banner" width="100%" />
</p>

<h1 align="center">FluxHID</h1>

<p align="center">
  <strong>Native macOS control center for Corsair and Logitech peripherals — an iCUE / Logi Options+ alternative without the vendor bloat.</strong><br/>
  RGB, DPI, SmartShift, per-device button bindings, battery in the menu bar and a universal macOS input engine.
</p>

<p align="center">
  <a href="https://github.com/MelikhanKundakci/FluxHID/actions/workflows/ci.yml"><img src="https://github.com/MelikhanKundakci/FluxHID/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-blue" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Arch-Universal%20(arm64%20%2B%20x86__64)-brightgreen" alt="Universal Binary" />
  <img src="https://img.shields.io/badge/Swift-6.0-orange" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/License-MPL--2.0-blue" alt="MPL-2.0 License" />
</p>

<p align="center">
  <img src="docs/screenshots/overview.png" alt="FluxHID dashboard overview" width="860" />
</p>

---

## Why FluxHID exists

Vendor suites on macOS are often heavy, leak memory, flood the HID queue, lose wireless devices after sleep, and ignore macOS conventions. FluxHID is a small native SwiftUI + IOKit app that talks to the hardware directly:

- **No Electron/Qt runtime, no background bloat.** A menu-bar panel and a card dashboard.
- **Hardware control instead of skin-deep tools.** Corsair Bragi/Slipstream and Logitech HID++ 2.0 are implemented at the protocol level.
- **Works with what you own.** The input engine (anti-chatter, macros, remaps, scroll fixes, navigation) works with *any* mouse or keyboard; vendor features are added per device.
- **Honest about limits.** Unsupported or unverified features are hidden or documented, not faked.

## Feature highlights

- **Per-device setup:** button bindings, DPI stages, Sniper DPI and vendor buttons are stored per physical device, with the profile as fallback. A HID-level check attributes clicks to the mouse that actually sent them.
- **Thumbwheel support (MX Master 3S):** HID++ `0x2150` diversion keeps horizontal scrolling while the thumbwheel **tap** can run any binding, macro, shortcut or app/URL; native mode is restored on quit.
- **Macro studio with real steps:** type text, press recorded key combinations, left/right/middle mouse clicks and delays (e.g. 120 ms) in any order. Run macros from a mouse button, an unused keyboard key (Home/End/F13/…), or Test Run. The original key is swallowed while FluxHID runs.
- **Searchable macOS action catalog:** Mission Control, App Exposé, Spaces, screenshots, Lock Screen, volume/brightness/media keys, window/tab shortcuts, copy/paste/cut/undo, DPI/profile cycling, **custom keyboard shortcuts** and **open app / URL** — all assignable to any mouse button.
- **Corsair:** DPI stages, polling rate, angle snapping, sleep timer, white/RGB lighting (including K65 PLUS hardware mode), battery, firmware, vendor buttons, and Bluetooth battery via the macOS fallback.
- **Logitech HID++ 2.0:** battery and device names, DPI with device-reported limits, keyboard backlight with live Fn-key updates, SmartShift (mode/threshold/torque), report rate where supported, firmware/model ID, and vendor extras. Works over Bolt, Unifying and Bluetooth.
- **Menu bar:** configurable multi-device battery, DPI quick select with a device picker, keyboard backlight, RGB brightness, anti-chatter shortcut and profile switcher.
- **Input engine:** layout-independent back/forward, per-key anti-chatter, key remaps, Cmd/Opt swap, Caps Lock→Esc, macros, linear pointer, mouse-only reverse scroll, and a short profile-switch banner.
- **Native lifecycle:** standard app menu with ⌘Q, Accessibility-friendly signing for local builds, update checker with one-click install, and Homebrew distribution.

## Screenshots

| Dashboard overview | Mouse, DPI & per-device bindings |
| --- | --- |
| ![Overview](docs/screenshots/overview.png) | ![Mouse](docs/screenshots/mouse.png) |

| Keyboard — Anti-Chatter | Keyboard — Hardware & Remaps |
| --- | --- |
| ![Anti-chatter](docs/screenshots/keyboard-anti-chatter.png) | ![Hardware & remaps](docs/screenshots/keyboard-hardware.png) |

| Keyboard — Macro Studio | Lighting (RGB) |
| --- | --- |
| ![Macro studio](docs/screenshots/keyboard-macros.png) | ![Lighting](docs/screenshots/lighting.png) |

| Menu bar panel | Profiles |
| --- | --- |
| ![Menu bar](docs/screenshots/menubar.png) | ![Profiles](docs/screenshots/profiles.png) |

More: [Diagnostics](docs/screenshots/diagnostics.png) · [About](docs/screenshots/about.png)

## Supported hardware

### Corsair (`0x1B1C`, Bragi)

Telemetry, DPI, polling rate, sleep timer, lighting and vendor buttons for **80+ Corsair devices**:

- **Receivers:** Slipstream (`0x2B00`, `0x1BA6`), K65 PLUS (`0x2B07`), K57 / IRONCLAW / HARPOON / DARK CORE receivers
- **Mice:** IRONCLAW RGB WIRELESS SE (`0x2B32`), IRONCLAW, M65 family, SABRE, SCIMITAR, DARK CORE, HARPOON, NIGHTSABRE, KATAR, GLAIVE, M55, NIGHTSWORD
- **Keyboards:** K65 PLUS WIRELESS, K65/K65 MINI, K70/K70 PRO/K70 CORE/K70 TKL, K100, K95, K55, K57, K60, K63, K68, STRAFE
- **Accessories:** MM800 Polaris, MM700 RGB, ST100 RGB
- Unknown `0x1B1C` Bragi devices are probed dynamically.

### Logitech (`0x046D`, HID++ 2.0)

Feature-gated through the device's own feature table (`0x0001`):

- Name (`0x0005`), unified/legacy battery (`0x1004`, `0x1000`)
- DPI (`0x2201`) bounded by the device's DPI list; SmartShift (`0x2111`/`0x2110`); report rate (`0x8061`/`0x8060`) where supported
- Device information (`0x0003`): model ID and firmware
- Keyboard backlight (`0x1982`) with live Fn-key updates
- Bolt/Unifying receivers and direct Bluetooth

### Support status

| Vendor | Live verification | Notes |
| --- | --- | --- |
| Corsair | ✅ IRONCLAW RGB WIRELESS SE, K65 PLUS WIRELESS, Slipstream receivers | DPI/RGB/polling/battery over USB & Slipstream; the mouse's onboard DPI buttons still change firmware stages in hardware mode; Bluetooth: battery via macOS fallback, app-level DPI/RGB gated |
| Logitech | ✅ MX Master 3S, MX Keys S over Bolt and Bluetooth | HID++ 2.0; MX Master 3S has no adjustable report rate (~125 Hz) |
| Razer | ❌ not verified | No Razer hardware available for testing; input engine works, vendor protocol support is not claimed. [Help test Razer →](docs/RAZER.md) |

## Help test Razer (and other vendors)

No Razer hardware is available to the maintainer, so Razer remains unverified.
If you own a Razer device, run `./scripts/razer-capture.sh` and open a
[Razer Testing issue](https://github.com/MelikhanKundakci/FluxHID/issues/new?template=razer_testing.yml).
The full plan and capture instructions are in [docs/RAZER.md](docs/RAZER.md).

## What FluxHID does **not** do (yet)

- **Razer vendor control.** The universal input features work with Razer mice, but lighting/DPI profiles are **not implemented or verified** — there was no hardware to test against. Fixtures and protocol work are welcome.
- **Corsair over Bluetooth is limited.** Many devices expose no vendor interface over Bluetooth: battery is read through macOS where available, while app-level RGB/DPI/polling controls are hidden instead of pretending to work. The mouse's own DPI buttons can still switch its onboard stages in hardware mode; FluxHID's DPI actions work over USB or Slipstream.
- **Logitech features depend on the model.** Only features advertised by the device are shown. The MX Master 3S, for example, has a fixed ~125 Hz report rate.
- **No Apple notarization.** Releases are unsigned/not notarized (no Apple Developer account yet). Gatekeeper requires a one-time `xattr -cr` and brew updates may require re-granting Accessibility.
- **Only the thumbwheel *tap* is remappable.** FluxHID diverts the MX Master 3S thumbwheel (`0x2150`) so its press can run a binding, macro, shortcut or app/URL; rotation is passed back as normal horizontal scrolling. Rotation itself cannot be mapped to arbitrary actions yet.
- **macOS 14+ only.** Uses modern SwiftUI/IOKit APIs and a universal arm64/x86_64 build.

## Installation

### Homebrew (recommended, auto-updated by releases)

```bash
brew tap melikhankundakci/tap
brew trust --cask melikhankundakci/tap/fluxhid   # third-party tap trust (once)
brew install --cask melikhankundakci/tap/fluxhid
```

Homebrew asks you to trust non-official taps before installing. Update with
`brew upgrade --cask fluxhid`. The cask downloads the universal ZIP from GitHub Releases and is bumped automatically for every stable release.

### GitHub Releases

1. Download `FluxHID-*-macOS-Universal.zip` (or `.dmg`) from **Releases** and move **FluxHID.app** to `/Applications`.
2. First launch (Gatekeeper workaround, because builds are not notarized):

```bash
xattr -cr /Applications/FluxHID.app
open /Applications/FluxHID.app
```

### Build from source

Requirements: macOS 14.0+, Xcode 16+/Swift 6.

```bash
git clone https://github.com/MelikhanKundakci/FluxHID.git
cd FluxHID
./scripts/build-app.sh
./scripts/build-dmg.sh   # optional
open dist/FluxHID.app
```

For fast local iteration with stable Apple Development signing (Accessibility survives rebuilds):

```bash
./scripts/install-local.sh          # build + install + launch
./scripts/install-local.sh --test   # tests first
swift test --no-parallel            # CI uses serial tests (main-run-loop tests)
swift run fluxhid-probe             # one-shot device dump
```

The GitHub self-updater can be compiled out for an App Store variant (no
updater code or UI in the binary):

```bash
APP_STORE=1 ./scripts/build-app.sh
APP_STORE=1 swift build -c release -Xswiftc -DAPP_STORE
```

## First run

1. Grant **Accessibility** (System Settings → Privacy & Security → Accessibility) for anti-chatter, navigation, remaps, macros and scroll fixes.
2. Open the dashboard from the menu-bar icon or by clicking the Dock icon.
3. Wireless devices appear automatically. Use **Diagnostics & Settings → Copy Device Dump** if a device is missing.
4. Pick a profile, then configure per-device buttons, DPI, lighting and SmartShift in the respective tabs.
5. Stop legacy vendor suites (iCUE etc.) if they fight over the same device; FluxHID detects and can stop common iCUE services.

## Privacy & safety

- **Local only.** No telemetry, analytics, accounts or cloud. Devices are controlled through local HID APIs.
- **Network is used only for the update check** against the GitHub Releases API (and downloading an update you explicitly install).
- **No root by default.** Admin authorization is requested only for stopping/removing iCUE root services.
- **Reversible device state.** Corsair devices are restored to hardware mode on quit; software mode is kept alive only while FluxHID runs.

## Architecture & contributing

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — serialization boundaries, driver seams, HID++/Bragi details, input engine and phantom-click validation.
- [docs/ADDING_A_DRIVER.md](docs/ADDING_A_DRIVER.md) — add a vendor/device; feature-table-first HID++ reference.
- [CONTRIBUTING.md](CONTRIBUTING.md) — clean-room and MPL-2.0 contribution terms.
- Found an unsupported device? Open a **Device Support** issue with the diagnostics dump.

## Roadmap

- Razer vendor support (needs testers/hardware; fixtures first)
- Thumbwheel rotation remapping (tap actions are already supported)
- More languages (localization is registry-based and ready for new tables)
- Notarized builds once there is a real user base
- More device-specific quirks and Onboard profile editing

## License & Attribution

**FluxHID** is licensed under the **Mozilla Public License 2.0 (MPL-2.0)** — see the [LICENSE](LICENSE) and [NOTICE](NOTICE) files for details.

Source code is licensed under [MPL-2.0](LICENSE). The application name, icon, and branding assets remain the property of the author and may not be used to redistribute modified or unmodified builds on app stores.

- **Free to use & integrate:** You may use FluxHID in private, open-source, or commercial projects.
- **File-level copyleft:** If you distribute modified FluxHID source files, those files must remain available under the MPL-2.0 with the original copyright notices intact. A larger work that combines FluxHID with other code does not have to be MPL-licensed.
- **Attribution:** If you build a project or product based on FluxHID, please credit the original work in your documentation, release notes, or *About* section:

> Powered by **FluxHID** — created by [Melikhan Kundakci](https://github.com/MelikhanKundakci) (licensed under MPL-2.0).

Releases published before the license change remain under their original MIT license.

## Credits & trademarks

- **Independent project.** FluxHID is not affiliated with, endorsed by, or sponsored by Corsair, Logitech or Razer. Product names are trademarks of their owners and are used only for compatibility identification.
- **Protocol references.** Behavior was cross-checked against public sources: ckb-next, OpenLinkHub, OpenRGB, Solaar, libratbag, Logitech's public HID++ material and OpenLogi's independent documentation. The Swift implementation is clean-room; no GPL vendor code was copied.
