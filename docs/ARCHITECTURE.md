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
| CGEventTap callback (main RunLoop) | Nothing persistent; reads lock-guarded snapshot copies | Synchronous decision only: snapshot → evaluate → mutate/return | `await`, `@MainActor` hops, `main.sync`, blocking I/O — macOS disables the tap (`tapDisabledByTimeout`) |
| `actionQueue` / Macro queue | Posting side effects (navigation, macros, shortcuts) | `CGEvent` posting, HIToolbox lookup (via `main.sync` hop *off* the tap) | Touch tap state directly |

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

Package-wide `swiftLanguageModes: [.v5]` stays. Per-target strictness uses
`swiftSettings` on the target (for the eventual language-mode upgrade:
`[.swiftLanguageMode(.v6)]`, applied to `FluxHIDCore` only in Phase 5b).

Measured baseline (2026-12-11, `-strict-concurrency=complete` on
`FluxHIDCore` only, distinct diagnostics): **5 warnings** (4 concurrency +
1 pre-existing deprecation printed by the same build), all triageable
without a rewrite:

| # | Location | Warning | Planned home |
|---|---|---|---|
| 2 | `MouseAccelerationController.swift:7-8` | `static let … CFString` not concurrency-safe (error in Swift 6 mode) | Phase 5b: `nonisolated(unsafe)` with comment, or instance constants |
| 1 | `MouseAccelerationController.swift:1` | Suggests `@preconcurrency import CoreFoundation` | Phase 5b (or earlier if trivial) |
| 1 | `FluxHIDManager.swift:962` (`onAsyncConnectionChange` closure) | Captured `var self` in concurrently-executing code | Phase 4a (channel-callback rework) |
| 1 | `MouseAccelerationController.swift:63` | `IOHIDSetParameter` deprecated since macOS 10.12 (not concurrency; listed for honesty) | opportunistic, unrelated |

Legitimate C bridges — IOKit RunLoop, CGEventTap callback, `Unmanaged`
contexts, heap HID buffers — may keep narrow, commented
`@unchecked Sendable` / `nonisolated(unsafe)` in small adapter types. The
goal is *isolated and justified*, not zero. Phase 5b burns the list down
and flips `FluxHIDCore` to `.v6` via `swiftSettings`; the app target stays
on `.v5` until needed.

## 5. What "done" looks like for later phases

- Phase 3 (fakes) makes sections 1–3 testable: `FakeHIDChannel` replays
  notifications mid-exchange, disconnects, timeouts and reentrancy.
- Phase 4a extracts `BragiSession` as the single channel writer and closes
  the bypass APIs; Phase 4b isolates the tap decision engine (synchronous,
  allocation-light) from the tap adapter.
- Multi-vendor seams (Phase 5a) only widen *identification* (usage-page
  matching, `(vid,pid)` catalog, capability guards). Capability protocols
  are derived in Phase 7 from Bragi + HID++ reality, never designed upfront.
