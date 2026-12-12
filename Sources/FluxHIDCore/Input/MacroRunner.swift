// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation

/// Executes `MacroDefinition` sequences asynchronously without blocking the `CGEventTap`.
public enum MacroRunner {
    private static let queue = DispatchQueue(label: "dev.fluxhid.macro.runner", qos: .userInteractive)

    public static func run(_ macro: MacroDefinition) {
        queue.async {
            guard let source = CGEventSource(stateID: .hidSystemState) else { return }

            for step in macro.steps {
                switch step.kind {
                case .delayMs:
                    let ms = max(1, min(10_000, step.delayMs))
                    Thread.sleep(forTimeInterval: Double(ms) / 1000.0)

                case .keyTap:
                    let keyCode = CGKeyCode(step.keyCode)
                    let flags = CGEventFlags(rawValue: step.modifiersRaw)
                    if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
                       let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                        down.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
                        up.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
                        down.flags = flags
                        up.flags = flags
                        down.post(tap: .cghidEventTap)
                        Thread.sleep(forTimeInterval: 0.012)
                        up.post(tap: .cghidEventTap)
                    }

                case .mouseClick:
                    let button = CGMouseButton(rawValue: UInt32(step.keyCode)) ?? .left
                    let typeDown: CGEventType
                    let typeUp: CGEventType
                    switch button {
                    case .left:
                        typeDown = .leftMouseDown
                        typeUp = .leftMouseUp
                    case .right:
                        typeDown = .rightMouseDown
                        typeUp = .rightMouseUp
                    default:
                        typeDown = .otherMouseDown
                        typeUp = .otherMouseUp
                    }
                    let point = CGEvent(source: nil)?.location ?? .zero
                    if let down = CGEvent(mouseEventSource: source, mouseType: typeDown, mouseCursorPosition: point, mouseButton: button),
                       let up = CGEvent(mouseEventSource: source, mouseType: typeUp, mouseCursorPosition: point, mouseButton: button) {
                        down.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
                        up.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
                        down.post(tap: .cghidEventTap)
                        Thread.sleep(forTimeInterval: 0.02)
                        up.post(tap: .cghidEventTap)
                    }

                case .mouseMove:
                    let parts = step.text.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    guard parts.count == 2 else { continue }
                    let point = CGPoint(x: parts[0], y: parts[1])
                    if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
                        move.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
                        move.post(tap: .cghidEventTap)
                    }

                case .text:
                    guard !step.text.isEmpty else { continue }
                    for scalar in step.text.utf16 {
                        var unit = scalar
                        if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                           let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                            down.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
                            up.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
                            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
                            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
                            down.post(tap: .cghidEventTap)
                            up.post(tap: .cghidEventTap)
                            Thread.sleep(forTimeInterval: 0.004)
                        }
                    }
                }
            }
        }
    }
}
