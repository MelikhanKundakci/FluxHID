// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import os

/// Outcome of evaluating a keyboard event against the anti-chatter filter.
public enum KeyChatterDecision: Equatable, Sendable {
    case allow
    case block(intervalMs: Double)
}

/// Pure-Swift, deterministic mechanical key-chatter (double-typing) filter.
///
/// Thread-safe since Phase 4b: all mutable state is guarded by an
/// `OSAllocatedUnfairLock` (previously safety relied solely on the
/// interceptor's lock). Blocked-event *stats recording* is deferred:
/// `evaluate` only enqueues a lightweight `PendingBlock` (see
/// `pendingBlocks`); the adapter calls `flushPendingBlocks()` off-tap to
/// materialize `blockedCount`/`recentEvents`/`keyStats`. Timestamp checks
/// stay allocation-free on the hot path.
public final class KeyChatterFilter: @unchecked Sendable {
    /// Lightweight blocked-key record queued during `evaluate`, flushed
    /// off-tap via `flushPendingBlocks()`.
    public struct PendingBlock: Sendable {
        public let keyCode: UInt16
        public let intervalMs: Double
    }

    private struct State {
        var isEnabled: Bool = true
        var defaultThresholdMs: Double = 40.0
        var perKeyThresholdMs: [UInt16: Double] = [:]
        var blockedCount: Int = 0
        var recentEvents: [ChatterEvent] = []
        var keyStats: [UInt16: KeyChatterStat] = [:]
        var lastKeyDownNs: [UInt16: UInt64] = [:]
        /// Timestamp of the most recent *tracked* event (down or up) per key.
        var lastEventNs: [UInt16: UInt64] = [:]
        /// Whether that most recent event was a key-down.
        var lastEventWasDown: [UInt16: Bool] = [:]
        var pendingBlocks: [PendingBlock] = []
    }

    /// Window used for the "down → up → down" bounce pattern. A key-down
    /// that follows the release of the same key within this window cannot be
    /// a deliberate second press (30 ms ≈ 33 presses/second on one key), so
    /// it is chatter. Kept separate from the double-down threshold because
    /// the release edge is measured from a different anchor and a too-wide
    /// window would start eating deliberate fast re-presses.
    public static let releaseBounceWindowMs: Double = 30.0

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    public var isEnabled: Bool {
        get { lock.withLock { $0.isEnabled } }
        set { lock.withLock { $0.isEnabled = newValue } }
    }
    public var defaultThresholdMs: Double {
        get { lock.withLock { $0.defaultThresholdMs } }
        set { lock.withLock { $0.defaultThresholdMs = newValue } }
    }
    public var perKeyThresholdMs: [UInt16: Double] {
        get { lock.withLock { $0.perKeyThresholdMs } }
        set { lock.withLock { $0.perKeyThresholdMs = newValue } }
    }

    public var blockedCount: Int { lock.withLock { $0.blockedCount } }
    public var recentEvents: [ChatterEvent] { lock.withLock { $0.recentEvents } }
    public var keyStats: [UInt16: KeyChatterStat] { lock.withLock { $0.keyStats } }

    /// Queued blocked records awaiting `flushPendingBlocks()` (hot-path depth).
    public var pendingBlockCount: Int { lock.withLock { $0.pendingBlocks.count } }

    private let maxRecentEvents: Int

    public init(
        isEnabled: Bool = true,
        defaultThresholdMs: Double = 40.0,
        perKeyThresholdMs: [UInt16: Double] = [:],
        maxRecentEvents: Int = 100
    ) {
        self.lock.withLock { state in
            state.isEnabled = isEnabled
            state.defaultThresholdMs = defaultThresholdMs
            state.perKeyThresholdMs = perKeyThresholdMs
        }
        self.maxRecentEvents = max(10, maxRecentEvents)
    }

    public func evaluate(
        keyCode: UInt16,
        timestampNs: UInt64,
        isAutoRepeat: Bool,
        isKeyDown: Bool
    ) -> KeyChatterDecision {
        lock.withLock { state in
            guard state.isEnabled, !isAutoRepeat else {
                return .allow
            }

            guard isKeyDown else {
                // Releases are never blocked, but they are the anchor for
                // bounce detection: a duplicate report that lands *after*
                // the release (down, up, down) is the most common chatter
                // shape and was previously invisible to this filter.
                state.lastEventNs[keyCode] = timestampNs
                state.lastEventWasDown[keyCode] = false
                return .allow
            }

            let thresholdMs = max(0.0, state.perKeyThresholdMs[keyCode] ?? state.defaultThresholdMs)
            let thresholdNs = UInt64(thresholdMs * 1_000_000.0)

            guard thresholdNs > 0 else {
                state.lastKeyDownNs[keyCode] = timestampNs
                state.lastEventNs[keyCode] = timestampNs
                state.lastEventWasDown[keyCode] = true
                return .allow
            }

            let bounceNs = min(thresholdNs, UInt64(Self.releaseBounceWindowMs * 1_000_000.0))
            if let previousNs = state.lastEventNs[keyCode], timestampNs >= previousNs {
                let deltaNs = timestampNs - previousNs
                let wasDown = state.lastEventWasDown[keyCode] ?? false
                let limitNs = wasDown ? thresholdNs : bounceNs
                if deltaNs < limitNs {
                    let intervalMs = Double(deltaNs) / 1_000_000.0
                    // Hot path: enqueue only; stats materialize off-tap.
                    state.pendingBlocks.append(PendingBlock(keyCode: keyCode, intervalMs: intervalMs))
                    if state.pendingBlocks.count > 512 {
                        state.pendingBlocks.removeFirst(state.pendingBlocks.count - 512)
                    }
                    return .block(intervalMs: intervalMs)
                }
            }

            state.lastKeyDownNs[keyCode] = timestampNs
            state.lastEventNs[keyCode] = timestampNs
            state.lastEventWasDown[keyCode] = true
            return .allow
        }
    }

    /// Materializes queued blocked records into counters/events/stats.
    /// Call off-tap (adapter flush on the main queue after a block).
    public func flushPendingBlocks() {
        let pending = lock.withLock { state -> [PendingBlock] in
            let queued = state.pendingBlocks
            state.pendingBlocks = []
            return queued
        }
        guard !pending.isEmpty else { return }
        lock.withLock { state in
            for block in pending {
                recordBlockedLocked(state: &state, keyCode: block.keyCode, intervalMs: block.intervalMs)
            }
        }
    }

    public func resetStats() {
        lock.withLock { state in
            state.blockedCount = 0
            state.recentEvents.removeAll()
            state.keyStats.removeAll()
            state.lastKeyDownNs.removeAll()
            state.lastEventNs.removeAll()
            state.lastEventWasDown.removeAll()
            state.pendingBlocks.removeAll()
        }
    }

    private func recordBlockedLocked(state: inout State, keyCode: UInt16, intervalMs: Double) {
        state.blockedCount += 1
        let name = Self.keyName(for: keyCode)
        let event = ChatterEvent(
            keyCode: keyCode,
            keyName: name,
            intervalMs: intervalMs,
            blocked: true
        )
        state.recentEvents.insert(event, at: 0)
        if state.recentEvents.count > maxRecentEvents {
            state.recentEvents.removeLast(state.recentEvents.count - maxRecentEvents)
        }

        if var existing = state.keyStats[keyCode] {
            existing.blockedCount += 1
            existing.shortestIntervalMs = min(existing.shortestIntervalMs, intervalMs)
            existing.lastSeen = Date()
            state.keyStats[keyCode] = existing
        } else {
            state.keyStats[keyCode] = KeyChatterStat(
                keyCode: keyCode,
                keyName: name,
                blockedCount: 1,
                shortestIntervalMs: intervalMs
            )
        }
    }

    /// Common macOS virtual key codes for UI pickers, remapping, and diagnostics.
    public static let commonKeyCodes: [(code: UInt16, name: String)] = [
        (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"),
        (4, "H"), (34, "I"), (38, "J"), (40, "K"), (37, "L"), (46, "M"), (45, "N"),
        (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"),
        (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
        (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"), (25, "9"), (29, "0"),
        (36, "Return"), (48, "Tab"), (49, "Space"), (51, "Delete (Backspace)"), (117, "Forward Delete"), (53, "Escape"),
        (57, "Caps Lock"), (55, "Left Command (⌘)"), (54, "Right Command (⌘)"),
        (58, "Left Option (⌥)"), (61, "Right Option (⌥)"),
        (59, "Left Control (⌃)"), (62, "Right Control (⌃)"),
        (56, "Left Shift (⇧)"), (60, "Right Shift (⇧)"),
        (122, "F1"), (120, "F2"), (99, "F3"), (118, "F4"), (96, "F5"), (97, "F6"),
        (98, "F7"), (100, "F8"), (101, "F9"), (109, "F10"), (103, "F11"), (111, "F12"),
        (105, "F13"), (107, "F14"), (113, "F15"), (106, "F16"), (64, "F17"), (79, "F18"), (80, "F19"),
        (123, "Left Arrow (←)"), (124, "Right Arrow (→)"), (125, "Down Arrow (↓)"), (126, "Up Arrow (↑)"),
        (115, "Home"), (119, "End"), (116, "Page Up"), (121, "Page Down"),
        (82, "Numpad 0"), (83, "Numpad 1"), (84, "Numpad 2"), (85, "Numpad 3"), (86, "Numpad 4"),
        (87, "Numpad 5"), (88, "Numpad 6"), (89, "Numpad 7"), (91, "Numpad 8"), (92, "Numpad 9"), (76, "Numpad Enter"),
        (50, "Grave / ^"), (10, "ISO Section / <"), (27, "Minus / ß"), (24, "Equal / ´"),
        (33, "[ / Ü"), (30, "] / +"), (41, "; / Ö"), (39, "' / Ä"),
        (42, "\\ / #"), (43, ","), (47, "."), (44, "/ / -")
    ]

    public static func isModifierKeyCode(_ keyCode: UInt16) -> Bool {
        [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode)
    }

    public static func keyName(for keyCode: UInt16) -> String {
        if let match = commonKeyCodes.first(where: { $0.code == keyCode }) {
            return match.name
        }
        return "Key(\(keyCode))"
    }
}
