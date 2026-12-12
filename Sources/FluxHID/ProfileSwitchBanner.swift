// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Short, non-activating confirmation under the menu bar when the active
/// profile changes (manual, app-linked or mouse-button binding).
@MainActor
enum ProfileSwitchBanner {
    private static var panel: NSPanel?
    private static var label: NSTextField?
    private static var hideWorkItem: DispatchWorkItem?

    static func show(text: String, duration: TimeInterval = 1.6) {
        hideWorkItem?.cancel()
        guard let screen = NSScreen.main else { return }
        let size = NSSize(width: 360, height: 46)

        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .transient]

            let container = NSView(frame: NSRect(origin: .zero, size: size))
            container.wantsLayer = true
            container.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.94).cgColor
            container.layer?.cornerRadius = 12
            container.layer?.borderWidth = 1
            container.layer?.borderColor = NSColor.separatorColor.cgColor

            let label = NSTextField(labelWithString: "")
            label.alignment = .center
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.frame = NSRect(x: 12, y: (size.height - 18) / 2, width: size.width - 24, height: 18)
            container.addSubview(label)
            panel.contentView = container

            self.panel = panel
            self.label = label
        }

        guard let panel, let label else { return }
        label.stringValue = text
        let origin = NSPoint(
            x: screen.frame.midX - size.width / 2,
            y: screen.visibleFrame.maxY - size.height - 10
        )
        panel.setFrameOrigin(origin)
        panel.alphaValue = 0
        panel.orderFront(nil)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = 1
        }

        let item = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                panel.orderOut(nil)
            })
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }
}
