# FluxHID Architecture

Binding design decisions for the multi-vendor refactor. This document is the
contract that Phase 3+ work is measured against; if code and this file ever
disagree, fix one of them in the same PR.

## 1. Serialization boundary (do not split lightly)

Today there is **one global serial queue**, `dev.fluxhid.hid.work`
(QoS `.utility`), and it runs *every* hardware transaction for *every*
device: discovery probes, DPI/background sync, polling-rate and sleep
timers, and the 80 ms RGB animation ticks.

Per-channel locks (`BragiDeviceChannel.ioLock` / `stateLock`) only protect a
single `exchange()` round-trip. Transaction atomicity — "set DPI X, then Y,
then re-probe" or the K65 PLUS open→probe→chunks→close sequence — comes
from the queue, not from locks. Splitting RGB, DPI-sync, and probing onto
separate queues *without* a shared per-channel claim would let their
exchanges interleave at `exchange()` boundaries and corrupt sequences.

Rules:

- RGB, DPI-sync, and probing stay on the single `workQueue` until a
  per-device queue with a transaction claim (`claim → exchanges → release`)
  exists. Head-of-line blocking behind a slow probe (timeout-bound, ~seconds
  worst case) is accepted for now; revisit only after Phase 4a with measured
  evidence.
- The channel/session (`BragiDeviceChannel`, later `BragiSession`) is the
  only writer of channel state (`detectedFraming`, lighting layout, probed
  zone counts, endpoint slots). No unlocked reads/writes from outside; new
  fields get a lock or confinement proof in the PR description.
- Channel *identity* is the lock: services must share the one channel object
  per physical device. Never construct a second channel/endpoint for the
  same `groupKey` — separate `ioLock`s and pending-response slots would
  cross-deliver responses.

## 2. Ownership matrix

| Context | Owns | May do | Must never do |
|---|---|---|---|
| `@MainActor` (`FluxHIDStore`, AppViewModel today) | `AppSettings` (single writable truth), UI mirrors | Settings mutation, engine pushes, permission/status UI | Block on IOKit; read HID state without snapshot |
| HID RunLoop thread (`dev.fluxhid.iohid`) | `IOHIDManager` matching, device match/remove, report callbacks | Cheap bookkeeping, enqueue to `workQueue` | Synchronous HID exchanges; blocking consumer callbacks |
| `workQueue` (`dev.fluxhid.hid.work`) | All HID transactions, timers (poll, DPI-sync, RGB), probing, `currentDevices` write-back | Sequential `exchange()` sequences, timer handlers | — |
| CGEventTap callback (own `dev.fluxhid.eventtap` thread) | Nothing persistent; reads lock-guarded snapshot copies | Synchronous decision only: snapshot → evaluate → mutate/return, plus `CGEvent`-only posts (shortcuts, Back/Forward) | AppKit/TIS lookups, `await`, `@MainActor` hops, `main.sync`, queue hops, synchronous IOKit per event — macOS disables the tap (`tapDisabledByTimeout`) |
| `actionQueue` / Macro queue | Side effects that need AppKit, another process, or waiting (media keys via `NSEvent`, macros, launching apps/URLs) | `CGEvent` posting, HIToolbox lookup (cached, see §4c) | Touch tap state directly |

Engine snapshots are derived read-models, pushed by the store/coordinator
(`InputInterceptor` profile+macros copy, manager `activeRGBConfig` /
`currentPollInterval` / `currentDevices`). Engines never pull from stores in
timers or callbacks.

## 3. Bypass APIs and detach semantics (implementation: Phase 4a)

Two synchronous APIs currently bypass the serial queue and can interleave
inside a running transaction at `exchange()` boundaries:

- `FluxHIDManager.restoreHardwareModeAllSync()`
- `FluxHIDManager.applyK65PlusWirelessLighting(...)` (safe from inside a
  `workQueue` block; the `fluxhid-probe` caller is the exposed path)

Phase 4a routes both through the serial queue (with a clearly marked
synchronous variant only if a caller proves it needs one). `detachDevice`
will signal/wake a waiting `exchange()` immediately instead of letting it
run into its timeout — a small, deliberate behaviour improvement, noted in
the 4a PR, with the Phase 3 disconnect test then tightened from "no hang"
to "immediate abort". Channel state access follows section 1 (single
writer, locked or confined).

## 4. Swift 6 strategy

Package-wide `swiftLanguageModes: [.v5]` stays for the app/probe targets.
`FluxHIDCore` is on Swift 6 per-target (`swiftSettings: [.swiftLanguageMode(.v6)]`,
Phase 5b). Measured baseline before the flip (2026-12-11,
`-strict-concurrency=complete`, distinct diagnostics): **5 warnings**,
burned down in 5b:

| # | Location | Warning | Resolution |
|---|---|---|---|
| 2 | `MouseAccelerationController.swift:7-8` | `static let … CFString` not concurrency-safe | `nonisolated(unsafe)` (immutable keys) + `@preconcurrency import` |
| 1 | `MouseAccelerationController.swift:1` | `@preconcurrency` suggestion | applied |
| 1+2 | `FluxHIDManager.swift` (async K65 trace + `onAsyncConnectionChange`) | captured `var`s / `self` | lock-guarded `TraceBox`; nested `[weak self]` |
| 1 | `MouseAccelerationController.swift` | `IOHIDSetParameter` deprecated since 10.12 | **kept deliberately** (only live path), commented at the call site |

Legitimate C bridges — IOKit RunLoop, CGEventTap callback, `Unmanaged`
contexts, heap HID buffers — may keep narrow, commented
`@unchecked Sendable` / `nonisolated(unsafe)` in small adapter types. The
goal is *isolated and justified*, not zero. Phase 5b burns the list down
and flips `FluxHIDCore` to `.v6` via `swiftSettings`; the app target stays
on `.v5` until needed.

## 4b. Logitech HID++ specifics (Phase 7)

- **Framing:** HID++ 2.0 byte 3 is `functionID << 4 | softwareID`; feature
  IDs travel big-endian. A reversed nibble order silently turns
  `getFeature` into a root ping — the Bolt receiver then never returns
  feature indexes (no name/battery).
- **Channel:** one serialized request in flight per interface
  (`HIDPPChannel`, `ioLock`). Pending requests live in a map keyed by
  `(deviceIndex, featureIndex, functionID, softwareID)`; timed-out keys
  are marked stale so a late reply cannot complete a request that reuses
  the same bytes. `detachDevice` wakes waiters immediately.
- **Wake-up latency:** paired devices sleep. The first request uses the
  adaptive wake timeout (8 s), follow-ups 2 s, and user-initiated writes
  1.5 s so rapid DPI cycling never queues multi-second requests.
- **Discovery:** the `0x0001` feature table is read once per connection and
  fills the feature-index cache. Capabilities and queries are gated on it,
  so unsupported features are neither shown nor probed. It is only cached
  when complete; partial reads retry on the next awake probe.
- **Feature set:** report rate prefers `0x8061` (125–2000 Hz represented),
  SmartShift prefers `0x2111` with `0x2110` fallback, and `0x0003` supplies
  model ID plus the main firmware entity.
- **Writes are optimistic:** DPI changes update the visible state and a
  debounced probe verifies them later; notifications (backlight, device
  activity) refresh state without waiting for the 60 s poll.
- **Queue separation:** HID++ traffic runs on `dev.fluxhid.logitech.work`,
  never on the Bragi `workQueue`, so sleep/wake latency cannot block
  Corsair I/O.

## 4c. Input actions, per-device bindings and phantom guard

- **Device attribution:** a `CGEventTap` carries no source device. The
  manager opens each standard mouse interface read-only and records the
  last HID activity in `MouseButtonPressTracker`; the decision engine uses
  that key to resolve per-device bindings and Sniper DPI. Attribution is a
  best-effort heuristic (last active mouse within 350 ms).
- **Per-device state:** button overrides, dynamically added buttons, vendor
  buttons, DPI stages and Sniper DPI are keyed by the device's group/serial
  identity in `DeviceProfile`, with the shared profile as fallback. Legacy
  profile-wide entries are migrated once to the matching device.
- **Action payloads:** `MouseButtonBinding` optionally carries a recorded
  `KeyShortcut` or an open target (app path, bundle ID or URL). The engine
  emits dedicated side effects; the interceptor posts the shortcut (tagged
  as synthetic) or opens the target. Vendor buttons use the same executor.
- **Phantom validation (transition windows only):** mode switches and
  receiver re-enumeration can produce button reports that no user click
  caused. Every standard mouse interface exposes HID button elements; while
  a transition guard is active, an `otherMouseDown` is verified against
  those element values. A report the device says is not pressed is
  swallowed (phantom); a report the device confirms is pressed executes
  normally and also supplies the device key for per-device bindings.
  Outside the guard windows the hot path never queries IOKit — the old
  unconditional query ran on every side-button press and could block on
  the HID stack.
- **Transition guard:** the tap starts before HID interfaces open. Side and
  middle buttons are *verified* (not blindly dropped) for up to 2 s after
  start, after a new device and around Bragi software/hardware mode
  writes; the window is capped so presses cannot disappear for seconds. A
  press that reached the system always gets its release delivered, so a
  guard cannot leave a stuck button.
- **Navigation resolution:** frontmost app and the active layout's
  Back/Forward key codes are cached by `SmartNavigationDispatcher` and
  refreshed on app activation and input-source changes, keeping AppKit and
  HIToolbox off the input thread.
- **Profile banner:** `ProfileSwitchBanner` shows a short non-activating
  panel under the menu bar on manual, app-linked or mouse-button profile
  changes.

## 5. Bluetooth notes (Phase 6)

- **Corsair Bragi via Bluetooth (best-effort):** paired devices may not
  receive a registry control claim, so they used to land in the passive
  list. `handleDeviceMatched` opens Corsair VID + `0xFF42` endpoints
  directly; open-failure falls back to passive and the system battery
  reader. Verified: battery over Bluetooth (macOS fallback); RGB/DPI over
  Bluetooth remain capability-gated because many devices expose no vendor
  interface there.
- **Logitech:** Bolt/Unifying (receiver multiplex, `deviceIndex`,
  HID++ feature discovery) vs. direct Bluetooth (single gepaired HID
  device, no multiplex) are separate transports. Both are live-verified
  with the MX Master 3S and MX Keys S. MX Master 3S / MX Keys USB-C is
  charge-only (no wired HID++).
- **Razer:** no wireless hardware available — never mark BT cells as
  verified; fake/fixture path only until a device exists.

Hardware test matrix (fill per device × transport Wired/Dongle/Bluetooth):
see Phase 6 in the project plan; record VID/PID/pages/report sizes via
`fluxhid-probe` + Diagnostics dump before claiming support.

## 6. What "done" looks like for later phases

- Phase 3 (fakes) makes sections 1–3 testable: `FakeHIDChannel` replays
  notifications mid-exchange, disconnects, timeouts and reentrancy.
- Phase 4a extracts `BragiSession` as the single channel writer and closes
  the bypass APIs; Phase 4b isolates the tap decision engine (synchronous,
  allocation-light) from the tap adapter.
- Multi-vendor seams (Phase 5a) only widen *identification* (usage-page
  matching, `(vid,pid)` catalog, capability guards). Capability protocols
  are derived in Phase 7 from Bragi + HID++ reality, never designed upfront.
