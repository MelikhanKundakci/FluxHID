// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation

/// Synchronous, allocation-light decision logic for the CGEventTap hot
/// path (Phase 4b extraction from `InputInterceptor`).
///
/// The interceptor (thin adapter) copies a snapshot under its lock, calls
/// `decide(...)`, applies the returned `Decision` to the live `CGEvent`,
/// and dispatches any side effects off-tap. This type owns *all* pure
/// decision rules: synthetic-tag guard, anti-chatter evaluation, key
/// remaps, Cmd/Opt swap, scroll scaling, capture/macro/sniper/action
/// resolution. It must never block, hop queues, or touch `CGEvent`s
/// directly — it works on plain values extracted by the adapter.
///
/// `KeyChatterFilter` evaluation lives here because it is stateful
/// (last-key-down timestamps + stats). Its stats *recording* is deferred
/// to the adapter flush (see `KeyChatterFilter.pendingBlocked`): the hot
/// path only checks timestamps and enqueues a lightweight record.
enum InputDecisionEngine {
    /// Snapshot handed to the engine per event (copied under the lock).
    struct Snapshot {
        var profile: DeviceProfile
        var macrosByID: [UUID: MacroDefinition]
        var isCapturingMouseButton: Bool
        /// Device key of the mouse that just reported input (nil = unknown).
        var activeMouseDeviceKey: String?

        init(
            profile: DeviceProfile,
            macrosByID: [UUID: MacroDefinition],
            isCapturingMouseButton: Bool,
            activeMouseDeviceKey: String? = nil
        ) {
            self.profile = profile
            self.macrosByID = macrosByID
            self.isCapturingMouseButton = isCapturingMouseButton
            self.activeMouseDeviceKey = activeMouseDeviceKey
        }
    }

    /// What the adapter should do with the event + which side effect to run.
    enum Decision {
        /// Pass the (possibly mutated) event through.
        case passAndMutate(keyCode: UInt16?, flags: CGEventFlags?)
        /// Pass through with pre-scaled scroll deltas (nil = leave axis).
        case passAndMutateScroll(deltaY: Int64?, deltaX: Int64?)
        /// Swallow the event; run the named side effect off-tap.
        case swallow(SideEffect)
        /// Pass untouched (synthetic events, continuous scroll, ...).
        case passThrough
    }

    enum SideEffect: Equatable {
        /// Anti-chatter blocked a key-down; stats need a flush/notify.
        case chatterBlocked
        /// Post a keyboard shortcut asynchronously (flags-changed remap /
        /// caps-lock-to-escape).
        case postShortcut(keyCode: CGKeyCode)
        /// Run a macro (mouse button down only).
        case runMacro(MacroDefinition)
        /// Report sniper-DPI active state on the main queue.
        case sniperMode(active: Bool)
        /// Observe a mouse button (for the UI "last detected" readout).
        case observeMouseButton(Int64)
        /// Perform a bound system action (mouse button down only).
        case performAction(MouseButtonAction)
        /// Post a recorded key combination.
        case sendShortcut(KeyShortcut)
        /// Open an app path, bundle identifier or URL.
        case openTarget(String)
    }

    // MARK: - Entry point

    static func decide(type: CGEventType, event: CGEvent, snapshot: Snapshot, chatter: KeyChatterFilter) -> ([SideEffect], Decision) {
        // Caller (adapter) already filtered the synthetic tag; re-check for
        // safety so the engine is correct standalone.
        if event.getIntegerValueField(.eventSourceUserData) == InputInterceptor.syntheticEventTag {
            return ([], .passThrough)
        }

        switch type {
        case .keyDown, .keyUp:
            return decideKeyboard(type: type, event: event, snapshot: snapshot, chatter: chatter)
        case .flagsChanged:
            return decideFlagsChanged(event: event, snapshot: snapshot)
        case .scrollWheel:
            return decideScroll(event: event, snapshot: snapshot)
        case .otherMouseDown, .otherMouseUp:
            return decideOtherMouse(type: type, event: event, snapshot: snapshot)
        default:
            return ([], .passThrough)
        }
    }

    // MARK: - Keyboard

    private static func decideKeyboard(type: CGEventType, event: CGEvent, snapshot: Snapshot, chatter: KeyChatterFilter) -> ([SideEffect], Decision) {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let isKeyDown = (type == .keyDown)

        let decision = chatter.evaluate(
            keyCode: keyCode,
            timestampNs: UInt64(event.timestamp),
            isAutoRepeat: isAutoRepeat,
            isKeyDown: isKeyDown
        )
        if case .block = decision {
            return ([.chatterBlocked], .swallow(.chatterBlocked))
        }

        let profile = snapshot.profile
        if let rule = profile.keyMacroBindings.first(where: { $0.isEnabled && $0.fromKeyCode == keyCode }),
           let macro = snapshot.macrosByID[rule.macroID] {
            if isAutoRepeat {
                return ([], .swallow(.runMacro(macro)))
            }
            if isKeyDown {
                let effect = SideEffect.runMacro(macro)
                return ([effect], .swallow(effect))
            }
            return ([], .swallow(.runMacro(macro)))
        }

        var newKeyCode: UInt16? = nil
        var newFlags: CGEventFlags? = nil

        if let rule = profile.keyRemaps.first(where: { $0.isEnabled && $0.fromKeyCode == keyCode }) {
            newKeyCode = rule.toKeyCode
        } else if profile.capsLockToEscape && keyCode == 57 {
            newKeyCode = 53
        }
        if profile.swapCommandOption {
            newFlags = swapCmdAndOptionFlags(event.flags)
        }
        return ([], .passAndMutate(keyCode: newKeyCode, flags: newFlags))
    }

    // MARK: - Flags changed

    private static func decideFlagsChanged(event: CGEvent, snapshot: Snapshot) -> ([SideEffect], Decision) {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let profile = snapshot.profile

        if let rule = profile.keyRemaps.first(where: { $0.isEnabled && $0.fromKeyCode == keyCode }) {
            if KeyChatterFilter.isModifierKeyCode(rule.toKeyCode) {
                return ([], .passAndMutate(keyCode: rule.toKeyCode, flags: nil))
            }
            if isModifierPressEdge(keyCode: keyCode, flags: event.flags) {
                let effect = SideEffect.postShortcut(keyCode: CGKeyCode(rule.toKeyCode))
                return ([effect], .swallow(effect))
            }
            return ([], .swallow(.postShortcut(keyCode: CGKeyCode(rule.toKeyCode))))
        } else if profile.capsLockToEscape && keyCode == 57 {
            let effect = SideEffect.postShortcut(keyCode: 53)
            return ([effect], .swallow(effect))
        }

        if profile.swapCommandOption {
            var newKeyCode: UInt16? = nil
            switch keyCode {
            case 55: newKeyCode = 58
            case 58: newKeyCode = 55
            case 54: newKeyCode = 61
            case 61: newKeyCode = 54
            default: break
            }
            return ([], .passAndMutate(keyCode: newKeyCode, flags: swapCmdAndOptionFlags(event.flags)))
        }

        return ([], .passThrough)
    }

    static func isModifierPressEdge(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        switch keyCode {
        case 54, 55: return flags.contains(.maskCommand)
        case 58, 61: return flags.contains(.maskAlternate)
        case 59, 62: return flags.contains(.maskControl)
        case 56, 60: return flags.contains(.maskShift)
        case 63: return flags.contains(.maskSecondaryFn)
        case 57: return true
        default: return true
        }
    }

    static func swapCmdAndOptionFlags(_ flags: CGEventFlags) -> CGEventFlags {
        var updated = flags
        let hasCmd = flags.contains(.maskCommand)
        let hasOpt = flags.contains(.maskAlternate)
        updated.remove(.maskCommand)
        updated.remove(.maskAlternate)
        if hasCmd { updated.insert(.maskAlternate) }
        if hasOpt { updated.insert(.maskCommand) }
        return updated
    }

    // MARK: - Scroll

    private static func decideScroll(event: CGEvent, snapshot: Snapshot) -> ([SideEffect], Decision) {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        guard isContinuous == 0 else {
            return ([], .passThrough)
        }

        let reverse = snapshot.profile.mouseReverseScroll
        let multiplier = snapshot.profile.mouseScrollMultiplier
        guard reverse || abs(multiplier - 1.0) > 0.05 else {
            return ([], .passThrough)
        }

        // The adapter applies scaling from the raw deltas; the engine only
        // decides *whether* to scale. Scaling math stays in the adapter's
        // mutation step (it needs the live event fields anyway) — but to
        // keep one source of truth, compute scaled deltas here and let the
        // adapter write them.
        let sign: Double = reverse ? -1.0 : 1.0
        let deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let deltaX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)

        var scaledY: Int64? = nil
        var scaledX: Int64? = nil
        if deltaY != 0 {
            let s = Int64((Double(deltaY) * sign * multiplier).rounded())
            scaledY = s == 0 ? (deltaY > 0 ? Int64(sign) : Int64(-sign)) : s
        }
        if deltaX != 0 {
            let s = Int64((Double(deltaX) * sign * multiplier).rounded())
            scaledX = s == 0 ? (deltaX > 0 ? Int64(sign) : Int64(-sign)) : s
        }
        return ([], .passAndMutateScroll(deltaY: scaledY, deltaX: scaledX))
    }

    // MARK: - Other mouse buttons

    private static func decideOtherMouse(type: CGEventType, event: CGEvent, snapshot: Snapshot) -> ([SideEffect], Decision) {
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        let isDown = (type == .otherMouseDown)

        var effects: [SideEffect] = []
        if isDown {
            effects.append(.observeMouseButton(buttonNumber))
        }

        if snapshot.isCapturingMouseButton {
            return (effects, .swallow(.observeMouseButton(buttonNumber)))
        }

        let binding = snapshot.profile.binding(forMouseButton: Int(buttonNumber), deviceKey: snapshot.activeMouseDeviceKey)
        if let macroID = binding.macroID, let macro = snapshot.macrosByID[macroID] {
            if isDown {
                effects.append(.runMacro(macro))
            }
            return (effects, .swallow(.runMacro(macro)))
        }

        guard binding.action != .passthrough else {
            return (effects, .passThrough)
        }

        if binding.action == .customShortcut, let shortcut = binding.shortcut {
            let effect = SideEffect.sendShortcut(shortcut)
            if isDown { effects.append(effect) }
            return (effects, .swallow(effect))
        }

        if binding.action == .openTarget, let target = binding.openTarget, !target.isEmpty {
            let effect = SideEffect.openTarget(target)
            if isDown { effects.append(effect) }
            return (effects, .swallow(effect))
        }

        if binding.action == .sniperDPI {
            let effect = SideEffect.sniperMode(active: isDown)
            effects.append(effect)
            return (effects, .swallow(effect))
        }

        if isDown {
            let effect = SideEffect.performAction(binding.action)
            effects.append(effect)
            return (effects, .swallow(effect))
        }
        return (effects, .swallow(.performAction(binding.action)))
    }
}
