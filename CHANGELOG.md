# Changelog

## [1.1.0] - 2026-12-15

Gaming-session bugfix release. Fixes the three symptoms reported on a
K65 PLUS Wireless + Ironclaw WL SE setup: keyboard ghost/missing
keystrokes, side-button latency and missed presses, and a wireless
keyboard draining faster than it should.

The input and battery work below also supersedes the earlier
idle-stability tuning with an adaptive, display-aware implementation.

### Input path: latency, ghost keystrokes, lost keystrokes
- The `CGEventTap` now runs on its own high-priority thread instead of
  the main run loop. Every keystroke and side-button press previously
  waited behind SwiftUI rendering, HID callbacks and other main-thread
  work — and a tap whose callback is slow gets disabled by macOS, which
  is exactly when input seems to "stop".
- Anti-chatter now catches the most common ghost pattern: a duplicate
  key-down that arrives *after* the release (`down → up → down`) within
  30 ms. The filter only compared key-downs with each other, so a bounce
  slipped through whenever the first down was older than the threshold.
  Key releases are never blocked.
- Side buttons are no longer dropped during the transition guard
  (launch, device re-enumeration, mode switch). Inside the window a
  press is verified against the physical HID button state and executes
  if it is real; the window is capped at 2 s instead of stacking 2.5–3 s
  windows that silently ate every click.
- No synchronous IOKit query remains on the steady-state tap path (it
  was paid on every side-button press and could block on the HID stack).
- Bound actions that only post a synthetic event (Back/Forward, system
  shortcuts, recorded shortcuts) run inline in the callback instead of
  behind an extra queue hop.
- Back/Forward resolution (frontmost app + active layout key codes) is
  cached and refreshed on app/layout changes instead of being recomputed
  per click, including a `DispatchQueue.main.sync` hop.
- A button whose press reached the system always gets its release
  delivered, so no more stuck middle/side button after a guard window.

### Battery: fewer radio wake-ups for wireless devices
- Device notifications no longer trigger a *full metadata* probe each.
  Bragi status notifications are emitted when a wireless device
  wakes/sleeps; answering each one with a firmware/battery/mode probe
  woke the device again — a wake loop that kept the keyboard awake.
  Full probes are now gated to one per group per 30 s (trailing,
  coalesced) and DPI probes to one per group per second.
- Battery properties (`batteryLevel`/`batteryStatus`) are cached for
  300 s (30 s while charging) instead of being read on every poll; the
  last known value keeps being reported.
- The DPI sync poll dropped from a fixed 2 s to an adaptive cadence:
  5 s while FluxHID is frontmost and the user is active, 20 s in the
  background, suspended when the display is off or the user has been
  idle for 120 s.
- Display sleep (screen lock/saver, not just system sleep) now stops all
  periodic HID timers, suspends the software-mode keep-alive and puts
  Bragi devices back into hardware mode so their firmware can sleep.
  Wake restores timers, thumbwheel diversion and lighting with a single
  coalesced refresh instead of two mode switches.
- Keep-alive also stops after 5 minutes of idleness and re-asserts
  software mode/lighting when input resumes (wireless extras can take up
  to 15 s to come back afterwards).
- K65 detection also accepts the 2.4 GHz receiver (`0x2B07`) and the
  Bluetooth identity (`0x1BEE`) so a child reporting its receiver's PID
  still gets the hardware-lighting path.
- The iCUE process scan (`/bin/ps` over the full process table) runs at
  most once a minute instead of every 5 s.

### Pointer settings are no longer left mutated
- Mouse acceleration/sensitivity are written to the **global** macOS
  preference domain (`com.apple.mouse.linear`, `com.apple.mouse.scaling`),
  so they outlive the app and also affect the trackpad. FluxHID now
  snapshots the values it replaces, puts them back on quit, and never
  overwrites a change the user made in System Settings meanwhile.
- Diagnostics gained a "Pointer Acceleration & Speed" card with the
  current values, the recorded originals and two escape hatches
  ("Restore Pointer Settings", "Use macOS Defaults" for systems whose
  originals were already overwritten by an older build).

### Firmware sleep timeout now persists
- The per-device sleep timer (`sleepMode`) was sent to the device but
  never saved, so every restart reverted to the firmware default. It is
  now stored per device in the profile and re-applied on connect and on
  profile switch — the strongest battery lever of all, because the
  device finally sleeps on its own.

### Diagnostics: make input latency measurable
- The Diagnostics tab shows tap callback timing (average / p99 / max),
  events per second and — most useful for "my side button did nothing" —
  *why* events were dropped (anti-chatter / transition guard / bound
  action).

### Active profile is re-applied on connect
- Until now the profile reached the hardware only when it was switched or
  edited, so after a restart the UI showed "solid, 100 %" while the
  keyboard still ran its firmware effect. Lighting and (only on a real
  mismatch) the DPI stage are re-asserted on the first attach, once per
  device. Polling rate is deliberately *not* forced — see below.

### Polling rate is surfaced, not forced
- The mouse card now flags a mismatch between the rate the hardware
  reports and the profile rate, with a one-click "Apply Profile Rate".
  125 Hz means ~8 ms of input latency versus ~1 ms at 1000 Hz — the most
  common "my mouse feels laggy" cause that has nothing to do with this
  app. On a wireless mouse the high rate is a battery trade-off, so it is
  never applied silently (read-only firmware hides the button).

### Side buttons in games
- New one-click action in the mouse button card: "Side Buttons for
  Games" stores a per-device passthrough binding for mouse4/mouse5, so a
  game can bind them instead of FluxHID replacing them with Back/Forward.

### Input attribution window
- Per-device button bindings no longer expire 350 ms after the last
  mouse movement; the window is 1 s and falls back to the only attached
  mouse when there is just one.

### Menu-bar-only mode
- New "Menu Bar Only" switch: the app runs as a background agent without
  a Dock icon or app menu (`.accessory`), while the menu bar item and the
  dashboard keep working. Meant for a driver that should feel like a
  system service. Applied live, and read before the app registers with
  the Dock so the icon does not flash on launch.

### Login item tells the truth
- The "Launch at Login" toggle only reflected the stored preference. macOS
  can require approval (or the user disables the login item in System
  Settings) — then the driver silently does not start after a reboot and
  the side buttons are Back/Forward again. The UI now reads
  `SMAppService.status`, warns when approval is missing, offers a button
  to the login items pane, and logs the problem once at launch.

### Input self-test
- Diagnostics can verify the whole input path on demand: press a key or a
  side button within 10 s and the app reports whether the event reached
  the tap, after how long, and at which average handling cost. Also
  distinguishes "tap not active" from "no event arrived".

### Profile switches no longer reset DPI to stage 1
- Activating a profile (including the automatic app-linked switch)
  force-applied the profile's *first* DPI stage. It now re-asserts the
  stage the mouse is actually on, so switching apps no longer changes
  sensitivity mid-session.

### Battery: drain rate and remaining time
- The overview shows "≈ 4.2 %/h · ~12 h left" per device from a short
  in-memory history (samples every 10 min, kept for 48 h). Charging and
  flat segments are reported as unknown instead of as a wrong estimate.

### Less radio traffic per poll
- The periodic metadata poll no longer re-reads the four DPI properties
  of Bragi mice (the DPI sync timer and the notification-triggered fast
  probe already do), and the Logitech SmartShift sync is skipped while
  the user is idle — it woke the mouse's radio every 2 s for a setting
  nobody changes while away.

### Emergency hardware-mode restore
- Diagnostics has a "Restore Hardware Mode" button that hands lighting
  and vendor buttons back to the device firmware, for the case where a
  force-quit left a device host-driven.

### Bug-report dump
- The GitHub dump now includes input-path telemetry (latency, swallow
  reasons) and the pointer-settings state.

### Verification
- `swift test`: 208 tests, 0 failures (73 new regression tests covering
  the chatter bounce patterns, the side-button guard/pairing behaviour,
  the polling cadence, the battery cache, the notification gate, pointer
  settings snapshot/restore, the telemetry accounting, the profile↔hardware
  sync decisions, the mouse attribution fallback, the battery trend maths,
  the menu-bar setting and the diagnostics report).

### 1-click updater (excluded from App Store builds)
- The GitHub release updater is upgraded to a proper self-updater: version and
  release notes, mandatory SHA256 verification, download progress, a 24 h
  ETag-aware auto-check, and a native update sheet with Update Now / Later.
- Safe environments only: App Translocation, a non-`.app` bundle (`swift run`)
  and unwritable locations fall back to the release page/DMG with a one-line
  hint; Homebrew Caskroom installs hand off to
  `brew upgrade --cask melikhankundakci/tap/fluxhid`.
- The whole updater (checker, service, UI, tests) is compiled behind
  `#if !APP_STORE`. Build with `APP_STORE=1 ./scripts/build-app.sh` (or
  `-Xswiftc -DAPP_STORE`) to ship with zero updater code or UI.

### License & branding
- Standardized on MPL-2.0 and added an explicit branding notice to `NOTICE`
  and the README: the application name, icon and branding assets remain the
  property of the author and may not be used to redistribute modified or
  unmodified builds on app stores.

### Release pipeline
- Unified the Homebrew tap sync on the `HOMEBREW_TAP_TOKEN` Fine-Grained PAT in
  a dedicated `update-homebrew-tap` job, with a `workflow_dispatch` `tag`
  input to re-sync an already-published release. The cask is updated
  surgically (comments, `livecheck`, `caveats`, `zap` preserved) after
  cross-checking the ZIP against its published SHA256.

### Idle stability (superseded by the adaptive work above)
- Reduce background HID traffic and pause it while the Mac is idle:
  DPI sync is now 10 s (was 2 s), SmartShift 5 s (was 2 s), keep-alive
  20 s (was 15 s), Bragi/Logitech probes 120 s (was 60 s). While idle,
  all these timers stop and resume on user activity. This prevents the
  repeated keyboard reconnects / RGB re-initialisation seen after a
  keyboard had been idle, especially with co-located 2.4 GHz receivers.
- Fix manager log formatting: the variadic arguments were forwarded as one
  array to `String(format:)`, producing Cocoa format errors in the unified
  log for localized log lines.

## v1.0.10 (2026-12-12)

License and attribution release. FluxHID is now licensed under the
Mozilla Public License 2.0 (MPL-2.0), with a NOTICE file, SPDX headers
on all first-party Swift sources, tests, Package.swift and shell
scripts, and license/notice links in the About tab. No functional
changes.

## v1.0.9 (2026-12-12)

Thumbwheel diversion for the MX Master 3S, a real macro step editor with
keyboard-key triggers, and Razer test readiness (capture tooling + issue
template; Razer itself remains unverified).


### Macros, keyboard triggers and thumbwheel
- Macro Studio is a real step editor: text, recorded key taps,
  left/right/middle clicks, absolute mouse moves and delays; steps can be
  reordered, deleted and macros duplicated.
- Macros can run from mouse buttons, from unused keyboard keys
  (Home/End/F13/…, original key swallowed) or Test Run (2 s banner).
  "From Key" is capture-only.
- HID++ `0x2150` thumbwheel diversion for MX Master 3S: rotation keeps
  horizontal scrolling, tap runs a per-device binding/macro; native mode
  is restored on quit.

### Razer test readiness
- Add docs/RAZER.md, a read-only `razer-capture.sh` collector and a Razer
  Testing issue template. Razer remains explicitly unverified until real
  hardware is tested; no vendor support is claimed.

## v1.0.8 (2026-12-12)

A large feature release: native Logitech HID++ 2.0 support, per-device
bindings and DPI, a real macro editor with keyboard-key triggers, a
searchable macOS action catalog, and stability fixes for startup, phantom
button reports and quit behavior.


### Multi-device UX
- Menu-bar DPI quick select has a device picker when several DPI-capable
  mice are connected (selection keyed by stable device identity).
- Button bindings can be overridden per mouse. Standard mouse button
  events are attributed through the device's HID input stream, so the
  override applies to the mouse that actually sent the click; the shared
  profile binding remains the fallback.
- Vendor buttons (Corsair extras) and dynamically added buttons are also
  stored per device now; they no longer appear on the other mouse.
- DPI stages are stored per device (keyed by serial/child index) with the
  profile stages as fallback; stage highlighting follows the live DPI.
- Lighting hides the RGB controls when no RGB-capable device is active and
  explains that many devices offer no RGB over Bluetooth (Corsair gate).

### Macros: step editor and key triggers
- Macro Studio now edits real step sequences: text, recorded key taps,
  left/right/middle mouse clicks and delays, with reordering and deletion.
- Macros can be triggered by mouse buttons **and by unused keyboard keys**
  (Hardware & Remaps → Key → Macro); the original key is swallowed while
  FluxHID runs. Test Run waits 2 s with a banner so you can switch apps.

### Input: phantom-click guard and macOS action catalog
- Start the event tap before opening any HID interface and keep it alive
  (guarded) until the hardware-mode restore finishes on quit. Phantom
  button reports from mode switches no longer reach the frontmost app.
- Suppress mouse buttons around Bragi mode switches (software/hardware)
  and migrate legacy profile-wide extra buttons to the first mouse only.
- Phantom reports are validated against the physical HID button state of
  each mouse. A side/middle button event that no device reports as
  pressed is swallowed; real clicks (including several fast back clicks)
  always pass. No rate limit is applied anymore.

- Ignore side/middle mouse button events for 2 s after the tap starts and
  1.5 s after a device is re-added, so re-enumerating devices cannot
  navigate the frontmost app during startup.
- New assignable actions: Show Desktop, Launchpad, Spotlight, screenshots
  (area/screen/options), Lock Screen, volume up/down, next/previous
  track, brightness up/down, close window, quit app, fullscreen, window
  switcher, new/reopen tab, cut, select all, undo, redo.
- The Mouse tab shows which device a detected button press was
  attributed to, making per-device binding verification explicit.

### Corsair extras, DPI writes and profile switching
- Open the Bragi **Usage 2 notification interface** that was previously
  treated as passive: the extra mouse buttons now arrive as vendor
  button events and can be detected/assigned like any other button.
- Corsair mice are put into **software mode on startup** (with the 15 s
  keep-alive). Hardware mode keeps the extra buttons firmware-local, so
  they produced no events after a restart.
- Corsair applies DPI writes only in software mode. DPI changes now
  switch the device to software mode, send a 15 s keep-alive, and are
  restored to hardware mode on quit (before, writes were acknowledged
  but the firmware kept the onboard value).
- New mouse-button actions **Next/Previous Profile**; every profile
  change shows a short non-activating banner under the menu bar.

### Logitech: SmartShift, extended report rate, device info
- SmartShift mode (free spin/ratchet), release threshold and tunable
  ratchet force via `0x2111` (legacy `0x2110` fallback), shown in the
  Mouse tab. Writes apply the device's echoed status immediately, and a
  2 s SmartShift-only poll reflects wheel-button changes without a full
  probe.
- Prefer `0x8061` extended report rate (125–2000 Hz represented) over
  the legacy `0x8060` interval interface.
- Read `0x0003` device information: model ID and main firmware entity,
  shown in the dump and mouse hardware card.

### Logitech HID++ support (Bolt, Unifying, Bluetooth)
- Device discovery with names and battery; DPI read/write with
  device-reported limits; DPI up/down/cycle button actions and Sniper DPI;
  keyboard backlight read/write with live Fn-key updates; report rate where
  the device advertises it (`0x8060`); feature-table discovery (`0x0001`).
- Fixed HID++ framing (function/software-ID nibble order and big-endian
  feature IDs), receiver interface churn, and 8 s wake-up timeouts. Writes
  are optimistic and debounced so DPI cycling no longer stalls the mouse.
- Menu bar: real keyboard-backlight slider, dynamic panel sizing, reliable
  first click after launch. Arrow-based system shortcuts now include the
  Fn flag, so Mission Control, App Exposé and Spaces work from mouse
  buttons; the first vendor-button report no longer fires spurious actions.

- **Live-UI regression fix (DPI/menu-bar battery):** device and input
  updates landed in the new projection stores without forwarding their
  `objectWillChange`, so views froze (DPI readout, menu-bar battery stayed
  after powering a device off until a setting was toggled). Forwarded to
  the view model.
- **Accessibility/tap latency:** snapshot is seeded at startup, the tap is
  retried at 0.5 s/2 s, every 5 s, and immediately when the app becomes
  active again; the diagnostics event log now says when Accessibility is
  missing (navigation/anti-chatter/remaps inactive).
- **System battery fallback:** devices macOS shows a battery for
  (Bluetooth HID) but that don't answer the vendor protocol now report
  battery read-only from the I/O Registry (`SystemBatteryReader`).
- **Capability honesty:** devices that never answer the Bragi protocol no
  longer offer DPI/RGB controls that cannot work (Bluetooth keyboards).

- **Central version source:** `scripts/build-app.sh` now derives `CFBundleShortVersionString`/`CFBundleVersion` centrally (`FLUXHID_VERSION` env → git tag → commit count); release scripts read the version from the built bundle instead of hardcoded fallbacks, and diagnostics dumps report the real bundle version instead of `1.0.0`.
- **Localization consistency:** `MouseButtonAction` and `ConnectionEvent.Kind` labels now live in `L10n.swift` (EN+DE) with a parity test; manager/app log strings are localized keys (diagnostics export format unchanged). The locale system is now generic (`L10n.tables` registry + `AppLanguage.supportedLanguages`): adding a language is one new table + one enum case, with system auto-detection and key parity enforced for every supported language.
- **Release pipeline & Homebrew:** Tag-driven `release.yml` publishes GitHub Releases (ZIP/DMG + SHA256) and auto-bumps the cask in `MelikhanKundakci/homebrew-tap` on stable releases (`brew install --cask melikhankundakci/tap/fluxhid`); pre-release tags (`-rc`/`-beta`/`-alpha`/`-dev`) never touch the cask.

## v1.0.2 (2026-12-11)

- **Side-Button Navigation & Modifier Compatibility Fix:** Tagged all FluxHID synthetic `CGEvent`s (`0x464C5558`) so `swapCommandOption`, Anti-Chatter, and key remaps no longer rewrite FluxHID's own synthetic shortcuts or macros, and switched Back/Forward navigation to instant tagged layout-aware dispatch (`⌘Ö`/`⌘Ä` on German QWERTZ, `⌘[`/`⌘]` on US/EN, `⌘←`/`⌘→` on Chromium/Firefox).
- **Live Hardware DPI Sync:** Added event-driven + 2-second lightweight mouse DPI polling (`dpiX`, `dpiY`, `dpiIndex`) so changing DPI on the mouse hardware immediately updates the live DPI readout and highlighted stage pill in FluxHID without manual refresh.
- **CI Universal Build Fix:** Fixed `Package.swift` package-level `swiftLanguageModes` and split universal builds into clean per-architecture `swift build` + `lipo` steps for GitHub Actions `macos-15`.

## v1.0.1 (2026-12-11)

- **Crash Fix (Side-Button Navigation):** Fixed an `EXC_BREAKPOINT` (`_dispatch_assert_queue_fail`) crash triggered when `SmartNavigationDispatcher` queried `HIToolbox` (`TISCopyCurrentKeyboardLayoutInputSource` / `TISGetInputSourceProperty`) from a background queue. Keyboard layout lookup now dispatches safely on the main thread, and navigation skips self-targeting when FluxHID itself is the frontmost window.
- **Universal Multi-Button Mouse & Vendor Button Support:** Added dynamic configuration for macOS HID mouse buttons 3–32 across all brands (live **Detect Button** capture + manual **Add Button** selector), plus asynchronous Corsair Bragi `0xFF42` Usage 2 vendor hardware button detection.
- **UI & Remapper Improvements:** Renamed universal Back/Forward actions cleanly, added live button detection feedback, and expanded keyboard remapping options (F13–F19, Numpad).

## v1.0.0 (2026-12-11)

- Rebranded from early prototype to **FluxHID** (`dev.fluxhid.app`), trademark-clean and ready for public release.
- **Universal macOS Binary:** Native `arm64` (Apple Silicon) + `x86_64` (Intel) with generated `AppIcon.icns`.
- **Stable Code Signing:** Auto-detects Apple Development signing identity so macOS Accessibility permissions persist across rebuilds.
- **Full Bragi RGB Lighting Engine:** Planar (`0x01`) and Alternate Interleaved (`0x22`) RGB with Hardware/Onboard mode, Solid Color, Rainbow Wave, Breathing, Color Cycle, Battery Indicator, Off, Brightness, Speed, and Sync All Devices.
- **5 Editable DPI Stages & Sniper DPI:** Independent X/Y DPI sliders, stage color tags, polling rate (`125–2000 Hz`), angle snapping, linear mouse tracking, mouse-only reverse scroll, and button remapping.
- **Keyboard Anti-Chatter, Remapper & Macro Studio:** Debounce filter (`0–120 ms` + per-key overrides), arbitrary key-to-key remapping, `Cmd ↔ Opt` swap, `Caps Lock → Esc`, and async macro playback.
- **Profiles & Auto-Switching:** Named profiles (*Default*, *Gaming*, *Work*), per-app bundle auto-switching, JSON import/export.
- **3-Tier iCUE Conflict & Root Service Handling:** Safely stops user processes and root-owned services via admin prompt without touching FluxHID itself, plus 2.4 GHz USB hub co-location diagnostics.
- **Multilingual UI:** English default with automatic system language detection (English & German) and instant manual switcher.
