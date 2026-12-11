import Foundation

/// Outcome of evaluating a keyboard event against the anti-chatter filter.
public enum KeyChatterDecision: Equatable, Sendable {
    case allow
    case block(intervalMs: Double)
}

/// Pure-Swift, deterministic mechanical key-chatter (double-typing) filter.
public final class KeyChatterFilter {
    public var isEnabled: Bool = true
    public var defaultThresholdMs: Double = 40.0
    public var perKeyThresholdMs: [UInt16: Double] = [:]

    public private(set) var blockedCount: Int = 0
    public private(set) var recentEvents: [ChatterEvent] = []
    public private(set) var keyStats: [UInt16: KeyChatterStat] = [:]

    private var lastKeyDownNs: [UInt16: UInt64] = [:]
    private let maxRecentEvents: Int

    public init(
        isEnabled: Bool = true,
        defaultThresholdMs: Double = 40.0,
        perKeyThresholdMs: [UInt16: Double] = [:],
        maxRecentEvents: Int = 100
    ) {
        self.isEnabled = isEnabled
        self.defaultThresholdMs = defaultThresholdMs
        self.perKeyThresholdMs = perKeyThresholdMs
        self.maxRecentEvents = max(10, maxRecentEvents)
    }

    public func evaluate(
        keyCode: UInt16,
        timestampNs: UInt64,
        isAutoRepeat: Bool,
        isKeyDown: Bool
    ) -> KeyChatterDecision {
        guard isEnabled, isKeyDown, !isAutoRepeat else {
            return .allow
        }

        let thresholdMs = max(0.0, perKeyThresholdMs[keyCode] ?? defaultThresholdMs)
        let thresholdNs = UInt64(thresholdMs * 1_000_000.0)

        defer {
            if thresholdNs == 0 {
                lastKeyDownNs[keyCode] = timestampNs
            }
        }

        guard thresholdNs > 0 else {
            return .allow
        }

        if let previousNs = lastKeyDownNs[keyCode], timestampNs >= previousNs {
            let deltaNs = timestampNs - previousNs
            if deltaNs < thresholdNs {
                let intervalMs = Double(deltaNs) / 1_000_000.0
                recordBlocked(keyCode: keyCode, intervalMs: intervalMs)
                return .block(intervalMs: intervalMs)
            }
        }

        lastKeyDownNs[keyCode] = timestampNs
        return .allow
    }

    public func resetStats() {
        blockedCount = 0
        recentEvents.removeAll()
        keyStats.removeAll()
        lastKeyDownNs.removeAll()
    }

    private func recordBlocked(keyCode: UInt16, intervalMs: Double) {
        blockedCount += 1
        let name = Self.keyName(for: keyCode)
        let event = ChatterEvent(
            keyCode: keyCode,
            keyName: name,
            intervalMs: intervalMs,
            blocked: true
        )
        recentEvents.insert(event, at: 0)
        if recentEvents.count > maxRecentEvents {
            recentEvents.removeLast(recentEvents.count - maxRecentEvents)
        }

        if var existing = keyStats[keyCode] {
            existing.blockedCount += 1
            existing.shortestIntervalMs = min(existing.shortestIntervalMs, intervalMs)
            existing.lastSeen = Date()
            keyStats[keyCode] = existing
        } else {
            keyStats[keyCode] = KeyChatterStat(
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
