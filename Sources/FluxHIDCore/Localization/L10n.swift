import Foundation

/// Supported UI language selection.
///
/// Adding a language: add a case with its BCP-47 prefix as raw value, add a
/// translation table in `L10n.tables`, and (for system auto-detection) the
/// generic prefix match below picks it up automatically. No other code needs
/// to change; the parity test (`SettingsAndLocalizationTests`) fails until
/// the new table covers every key.
public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case system = "system"
    case english = "en"
    case german = "de"

    public var id: String { rawValue }

    /// All concrete languages (every case except `.system`).
    public static var supportedLanguages: [AppLanguage] {
        allCases.filter { $0 != .system }
    }

    /// Resolves `.system` by matching `Locale.preferredLanguages` against the
    /// raw-value prefixes of `supportedLanguages`; falls back to English.
    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        switch self {
        case .system:
            for preferred in preferredLanguages.map({ $0.lowercased() }) {
                if let match = AppLanguage.supportedLanguages.first(where: { preferred.hasPrefix($0.rawValue) }) {
                    return match
                }
            }
            return .english
        default:
            return self
        }
    }

    public func displayName(in language: AppLanguage) -> String {
        switch self {
        case .system:
            return "Auto (System)"
        case .english:
            return "English"
        case .german:
            return "Deutsch"
        }
    }
}

/// Centralized localization tables keyed by `AppLanguage`.
///
/// English is the universal fallback: lookup walks
/// `tables[resolved] -> tables[.english] -> key`. Adding a language means
/// adding one table to `tables` — `tr`, `resolved`, and the parity test pick
/// it up generically.
public enum L10n {
    /// Keys registered for a concrete language (`.system` resolves first).
    public static func keys(for lang: AppLanguage) -> Set<String> {
        Set(table(for: lang).keys)
    }

    /// Backwards-compatible convenience for the English table.
    public static var englishKeys: Set<String> { keys(for: .english) }

    /// Backwards-compatible convenience for the German table.
    public static var germanKeys: Set<String> { keys(for: .german) }

    /// Union of all registered keys across every supported language.
    public static var allKeys: Set<String> {
        AppLanguage.supportedLanguages.reduce(into: Set<String>()) { $0.formUnion(keys(for: $1)) }
    }

    /// Translation table for a resolved language; empty for `.system` callers
    /// that forgot to resolve (use `tr` instead of accessing tables directly).
    public static func table(for lang: AppLanguage) -> [String: String] {
        tables[lang.resolved()] ?? [:]
    }

    public static func tr(_ key: String, lang: AppLanguage) -> String {
        let resolved = lang.resolved()
        if let value = tables[resolved]?[key] {
            return value
        }
        if resolved != .english, let value = tables[.english]?[key] {
            return value
        }
        return key
    }

    public static func tr(_ key: String, lang: AppLanguage, _ args: CVarArg...) -> String {
        let format = tr(key, lang: lang)
        return String(format: format, arguments: args)
    }

    /// Translation tables per concrete language. Add one entry per
    /// `AppLanguage` case (except `.system`); English is the fallback.
    private static let tables: [AppLanguage: [String: String]] = [
        .english: en,
        .german: de,
    ]

    private static let en: [String: String] = [
        // App & Navigation
        "app.name": "FluxHID",
        "app.subtitle": "Native HID driver, RGB engine & input suite without vendor bloat",
        "tab.overview": "Overview",
        "tab.mouse": "Mouse",
        "tab.keyboard": "Keyboard & Macros",
        "tab.lighting": "Lighting (RGB)",
        "tab.profiles": "Profiles",
        "tab.diagnostics": "Diagnostics & Settings",
        "rgb.noDevicesHint": "Connect a Corsair device via USB or its Slipstream receiver. Many devices expose no RGB control over Bluetooth.",
        "lighting.whiteBacklight": "Keyboard Backlight",
        "lighting.whiteBacklightHint": "White backlight level of supported Logitech keyboards (e.g. MX Keys).",
        "tab.about": "About",
        "about.tagline": "A native macOS driver for Corsair and Logitech peripherals.",
        "about.description": "FluxHID manages lighting, DPI, polling rate and battery status for supported devices without iCUE or Logitech software. It talks to the hardware directly through IOKit and the vendor protocols.",
        "about.version": "Version",
        "about.links": "Links",
        "about.source": "Source code",
        "about.releases": "Releases",
        "about.license": "License (MIT)",
        "about.credits": "Credits",
        "about.creditsText": "Built with SwiftUI, IOKit and public protocol documentation. HID++ behaviour was cross-checked against open-source implementations and public specifications; no third-party code is included.",
        "about.disclaimer": "Corsair and Logitech are trademarks of their respective owners. FluxHID is an independent project and is not affiliated with or endorsed by them.",
        "sidebar.language": "Language",
        "sidebar.profile": "Active Profile",
        "sidebar.filterActive": "Input Filter Active",
        "sidebar.filterLimited": "Permission Needed",
        "sidebar.icueClear": "No HID Conflict",
        "sidebar.icueConflict": "iCUE Conflict",
        "toolbar.rescan": "Rescan",

        // Menu Bar
        "menubar.openDashboard": "Open Dashboard",
        "menubar.quit": "Quit FluxHID",
        "menubar.noDevices": "No HID devices detected",
        "menubar.noDevicesHint": "Plug in your wireless receiver or USB cable and click Rescan.",
        "menubar.dpiQuick": "DPI Quick Select",
        "menubar.antiChatter": "Anti-Chatter (%d ms)",
        "menubar.rgbBrightness": "RGB Brightness",
        "menubar.rgbMode": "RGB Mode",
        "menubar.enableAccessibility": "Open Accessibility Settings…",
        "menubar.icueActive": "iCUE is running (HID conflict)",
        "menubar.stopNow": "Stop",
        "menubar.bat.title": "Menu Bar Battery Display",
        "menubar.bat.all": "All Wireless Devices",
        "menubar.bat.selected": "Selected Devices Only",
        "menubar.bat.primary": "Primary Device Only",
        "menubar.bat.iconOnly": "Icon Only",
        "menubar.bat.preview": "Preview: %@",

        // Overview
        "overview.title": "FluxHID Overview",
        "overview.launchAtLogin": "Launch at Login",
        "overview.hardware": "Connected Hardware",
        "overview.noDevicesTitle": "No compatible HID devices found",
        "overview.noDevicesDesc": "Connect your wireless receiver or plug in your mouse/keyboard via USB.",
        "overview.blockedChatter": "Blocked Double-Presses",
        "overview.debounceSub": "Debounce %d ms active",
        "overview.filterDisabled": "Filter disabled",
        "overview.mouseDropouts": "Mouse Freezes Detected",
        "overview.lastFreeze": "Last: %.0f ms",
        "overview.stable": "Stable",
        "overview.mouseAccel": "Mouse Acceleration",
        "overview.accelOff": "Off (Linear)",
        "overview.accelDefault": "macOS Default",
        "overview.sensitivitySub": "Sensitivity %.2fx",
        "overview.battery": "Battery:",
        "overview.pollingRate": "Polling Rate:",
        "overview.dpi": "DPI:",
        "overview.firmware": "Firmware:",
        "overview.location": "USB Location:",
        "overview.latency": "HID Latency:",

        // Banners
        "banner.icueTitle": "Vendor iCUE App/Service is Running",
        "banner.icueDesc": "Active processes (%@) compete for HID interface 0xFF42 and cause disconnects.",
        "banner.icueStopUser": "Stop iCUE",
        "banner.icueStopAdmin": "Stop Root Services (Admin)",
        "banner.axTitle": "Accessibility Permission Required",
        "banner.axDesc": "Grant Accessibility access in System Settings → Privacy & Security → Accessibility for Anti-Chatter, Mouse-Only Scroll, Key Remaps, and Macros. Running bundle: %@",
        "banner.axOpenSettings": "Open Settings",
        "banner.axRevealFinder": "Reveal in Finder",
        "banner.axRelaunch": "Relaunch App",
        "banner.hubTitle": "2.4 GHz Receivers Share the Same USB Hub (%@)",
        "banner.hubDesc": "Detected receivers: %@ (%@). Co-located 2.4 GHz receivers on one hub cause RF interference and dropouts. Separate at least one receiver with a short USB extension cable.",

        // Mouse
        "mouse.hardwareSection": "Mouse Hardware",
        "mouse.noMouse": "No Bragi mouse detected. macOS pointer, scroll, and button controls below still work with any mouse.",
        "mouse.selectDevice": "Selected Mouse",
        "mouse.activeDevice": "Active Mouse",
        "mouse.dpiStages": "5 Editable DPI Stages",
        "mouse.activeDPI": "Active: %d DPI",
        "mouse.stageLabel": "Stage %d",
        "mouse.linkXY": "Link X/Y",
        "mouse.sniperDPI": "Sniper DPI",
        "mouse.applyDPI": "Apply to Mouse",
        "mouse.smartShift": "SmartShift",
        "mouse.smartShiftThreshold": "Release Threshold",
        "mouse.smartShiftTorque": "Ratchet Force",
        "smartshift.freespin": "Free Spin",
        "smartshift.ratchet": "Ratchet",
        "mouse.pollingRate": "Polling Rate",
        "mouse.angleSnapping": "Angle Snapping (Line Straightening)",
        "mouse.nonBragiNote": "This mouse uses %@. macOS pointer, scroll, and button remapping below work normally; direct Bragi DPI writes are unavailable for this protocol.",
        "mouse.macosSection": "macOS Pointer & Scroll (Trackpad Untouched)",
        "mouse.disableAccel": "Disable macOS Mouse Acceleration (Linear Tracking)",
        "mouse.sensitivity": "macOS Pointer Speed",
        "mouse.reverseScroll": "Reverse Mouse Wheel Scroll Only (Keep Trackpad Natural)",
        "mouse.scrollSpeed": "Mouse Scroll Speed Multiplier",
        "mouse.buttonsSection": "Mouse Button Assignments",
        "mouse.btnBack": "Side Button Back (Button 4)",
        "mouse.btnForward": "Side Button Forward (Button 5)",
        "mouse.btnMiddle": "Middle Click (Button 3)",
        "mouse.btnExtra5": "Extra Side Button (Button 6)",
        "mouse.detectButton": "Detect Button",
        "mouse.detectingButton": "Press Mouse Button…",
        "mouse.addButtonMenu": "Add Button",
        "mouse.dynamicBtn": "Button %d (HID index %d)",
        "mouse.hwButton": "Hardware Button #%d (0x%@)",
        "mouse.lastButton": "Last detected extra mouse button: Button %d (HID index %d)",
        "mouse.lastVendorButton": "Last detected vendor button: %@",
        "mouse.pressToTest": "Tip: Press any side, middle, or extra mouse button — or click Detect Button above to add it.",
        "mouse.multiButtonHint": "Supports universal macOS HID mouse buttons (3–32 across all brands) plus Bragi hardware notifications. Dedicated firmware DPI/Profile buttons that do not emit HID events remain hardware-controlled.",

        // Keyboard & Macros
        "kb.chatterSection": "Anti-Chatter (Double-Typing Protection)",
        "kb.enableChatter": "Enable Anti-Chatter Filter",
        "kb.debounceTime": "Global Debounce Threshold",
        "kb.debounceHint": "Recommended: 35–50 ms. Filters rapid switch bounce while preserving OS key hold auto-repeat.",
        "kb.blockedCount": "Blocked Double-Presses",
        "kb.resetStats": "Reset Stats",
        "kb.testField": "Type rapidly here to test the anti-chatter filter…",
        "kb.problemKeys": "Detected Bouncing Keys",
        "kb.blockedTimes": "%dx blocked",
        "kb.shortestBounce": "• shortest bounce: %.1f ms",
        "kb.overrideReset": "Override: %d ms (Reset)",
        "kb.boostKey": "+20 ms for key",
        "kb.hardwareSection": "Keyboard Hardware & Layout",
        "kb.selectDevice": "Selected Keyboard",
        "kb.activeDevice": "Active Keyboard",
        "kb.pollingRate": "Keyboard Polling Rate",
        "kb.pollingLocked": "1000 Hz (Fixed by 2.4 GHz wireless firmware)",
        "kb.sleepTimer": "Wireless Sleep Timeout",
        "kb.sleepOff": "Off",
        "kb.sleepMin": "%d min",
        "kb.sub.chatter": "Anti-Chatter",
        "kb.sub.layout": "Hardware & Remaps",
        "kb.sub.macros": "Macro Studio",
        "kb.swapCmdOpt": "Swap Command (⌘) and Option (⌥)",
        "kb.capsToEsc": "Map Caps Lock to Escape (⎋)",
        "kb.remapSection": "Custom Key Remapper",
        "kb.addRemap": "Add Key Remap",
        "kb.fromKey": "From Key",
        "kb.toKey": "To Key",
        "kb.remapEmpty": "No custom key remappings yet. Pick keys above or click the record icon to capture any key.",
        "kb.recordKey": "Record key",
        "kb.pressAnyKey": "Press key…",
        "kb.sameKeyHint": "Source and target keys must be different.",
        "kb.clearAll": "Clear All",
        "kb.macroSection": "Macro Studio",
        "kb.newMacro": "New Macro",
        "kb.macroName": "Macro Name",
        "kb.macroText": "Text to Type",
        "kb.macroDelay": "Delay (ms)",
        "kb.addTextStep": "+ Text Step",
        "kb.addKeyStep": "+ Keystroke",
        "kb.addDelayStep": "+ Delay",
        "kb.testMacro": "Test Run",
        "kb.delete": "Delete",

        // Lighting
        "rgb.preview": "Live RGB Preview",
        "rgb.stabilityTip": "Hardware/Onboard Mode keeps device lighting running directly in mouse/keyboard memory with zero wireless RGB traffic. Software effects (Rainbow Wave, Breathing, Color Cycle) stream smooth frames over Bragi HID.",
        "rgb.controls": "Lighting Controls",
        "rgb.effect": "Lighting Effect",
        "rgb.primaryColor": "Primary Color",
        "rgb.secondaryColor": "Secondary Color",
        "rgb.brightness": "Brightness",
        "rgb.speed": "Animation Speed",
        "rgb.syncAll": "Sync Effect Across All Devices",
        "rgb.applyNow": "Apply Lighting",
        "rgb.swatches": "Quick Presets",
        "rgb.devices": "Connected RGB Devices",
        "rgb.noDevices": "No controllable RGB devices connected.",

        // Profiles
        "profiles.title": "Profiles & App Auto-Switching",
        "profiles.autoSwitch": "Automatically Switch Profile by Frontmost App",
        "profiles.newProfile": "New Profile",
        "profiles.duplicate": "Duplicate",
        "profiles.exportJSON": "Export JSON…",
        "profiles.importJSON": "Import JSON…",
        "profiles.activeBadge": "Active",
        "profiles.activate": "Activate",
        "profiles.name": "Profile Name",
        "profiles.linkedApp": "Linked App Bundle ID (Optional)",
        "profiles.pickRunningApp": "Pick Running App…",
        "profiles.none": "None (Manual)",

        // Diagnostics & Settings
        "diag.permissions": "macOS Permissions",
        "diag.axGranted": "Accessibility Granted",
        "diag.axMissing": "Accessibility Not Granted",
        "diag.tapActive": "CGEventTap Filter Active",
        "diag.tapInactive": "CGEventTap Filter Paused",
        "diag.bundlePath": "Bundle Path",
        "diag.icueSection": "iCUE Conflict & Cleanup",
        "diag.icueUserClear": "No user-level iCUE app running",
        "diag.icueUserActive": "Active user iCUE processes: %@",
        "diag.icueRootClear": "No root-level iCUE service running",
        "diag.icueRootActive": "Root background service: %@",
        "diag.icueDext": "DriverKit extension registered: %@",
        "diag.icueDextHint": "macOS System Extensions cannot be killed while installed. Run scripts/uninstall-icue.sh in Terminal to completely remove iCUE.",
        "diag.uninstallScript": "Clean iCUE Uninstaller Script:",
        "diag.generalSection": "General & Battery Alerts",
        "diag.pollInterval": "Poll battery & status every %d seconds",
        "diag.lowBatEnable": "Alert on Low Battery",
        "diag.lowBatThreshold": "Low Battery Threshold: %d%%",
        "diag.eventsSection": "Connection & Event Log",
        "diag.clearEvents": "Clear Log",
        "diag.copyEvents": "Copy Log",
        "diag.noEvents": "No events recorded yet.",
        "diag.copyDump": "Copy Device Dump for GitHub",
        "diag.copied": "Copied to Clipboard!",
        "diag.driversSection": "Loaded Peripheral Drivers",

        // Enums
        "kind.mouse": "Mouse",
        "kind.keyboard": "Keyboard",
        "kind.dongle": "Receiver",
        "kind.headset": "Headset",
        "kind.accessory": "Accessory",
        "kind.unknown": "Device",
        "bat.unknown": "Unknown",
        "bat.charging": "Charging",
        "bat.discharging": "On Battery",
        "bat.full": "Fully Charged",
        "poll.500": "500 Hz (Recommended for macOS)",
        "rgb.hardware": "Hardware / Onboard (Zero Wireless Load)",
        "rgb.solid": "Solid Color",
        "rgb.rainbowWave": "Rainbow Wave",
        "rgb.breathing": "Breathing",
        "rgb.colorCycle": "Color Cycle",
        "rgb.batteryStatus": "Battery Level Indicator",
        "rgb.off": "Lights Off",

        // Mouse button actions
        "mouseAction.passthrough": "Default (Passthrough)",
        "mouseAction.nativeSwipeBack": "Navigate Back (Universal)",
        "mouseAction.nativeSwipeForward": "Navigate Forward (Universal)",
        "mouseAction.browserBack": "Shortcut Back (⌘←)",
        "mouseAction.browserForward": "Shortcut Forward (⌘→)",
        "mouseAction.missionControl": "Mission Control",
        "mouseAction.appExpose": "App Exposé",
        "mouseAction.spaceLeft": "Move Left a Space",
        "mouseAction.spaceRight": "Move Right a Space",
        "mouseAction.copy": "Copy (⌘C)",
        "mouseAction.paste": "Paste (⌘V)",
        "mouseAction.playPause": "Play / Pause",
        "mouseAction.mute": "Mute Audio",
        "mouseAction.sniperDPI": "Sniper DPI (Hold)",
        "mouseAction.dpiUp": "DPI Up (next stage)",
        "mouseAction.dpiDown": "DPI Down (previous stage)",
        "mouseAction.dpiCycle": "Cycle DPI Stages",
        "mouse.searchActions": "Search actions…",
        "mouseCategory.custom": "Custom",
        "mouseCategory.navigation": "Navigation & Spaces",
        "mouseCategory.system": "macOS System",
        "mouseCategory.media": "Media & Display",
        "mouseCategory.windows": "Windows & Tabs",
        "mouseCategory.editing": "Editing",
        "mouseCategory.fluxhid": "FluxHID",
        "mouseAction.customShortcut": "Custom Keyboard Shortcut",
        "mouseAction.openTarget": "Open App / URL",
        "mouse.shortcutRecord": "Record Shortcut",
        "mouse.shortcutPress": "Press keys…",
        "mouse.shortcutNone": "No shortcut recorded",
        "mouse.openTargetPlaceholder": "App path, bundle ID or URL (https://…)",
        "mouse.chooseApp": "Choose App…",
        "mouse.openTargetInvalid": "Target not found (path, bundle ID or URL).",
        "mouseAction.showDesktop": "Show Desktop",
        "mouseAction.launchpad": "Launchpad",
        "mouseAction.spotlight": "Spotlight (⌘Space)",
        "mouseAction.screenshotArea": "Screenshot Area (⌘⇧4)",
        "mouseAction.screenshotFull": "Screenshot Screen (⌘⇧3)",
        "mouseAction.screenshotOptions": "Screenshot Options (⌘⇧5)",
        "mouseAction.lockScreen": "Lock Screen (⌃⌘Q)",
        "mouseAction.volumeUp": "Volume Up",
        "mouseAction.volumeDown": "Volume Down",
        "mouseAction.nextTrack": "Next Track",
        "mouseAction.previousTrack": "Previous Track",
        "mouseAction.brightnessUp": "Brightness Up",
        "mouseAction.brightnessDown": "Brightness Down",
        "mouseAction.closeWindow": "Close Window (⌘W)",
        "mouseAction.quitApp": "Quit App (⌘Q)",
        "mouseAction.fullscreen": "Toggle Fullscreen (⌃⌘F)",
        "mouseAction.switchWindow": "Switch Window (⌘`)",
        "mouseAction.newTab": "New Tab (⌘T)",
        "mouseAction.reopenTab": "Reopen Tab (⌘⇧T)",
        "mouseAction.cut": "Cut (⌘X)",
        "mouseAction.selectAll": "Select All (⌘A)",
        "mouseAction.undo": "Undo (⌘Z)",
        "mouseAction.redo": "Redo (⌘⇧Z)",
        "mouseAction.nextProfile": "Next Profile",
        "mouseAction.previousProfile": "Previous Profile",
        "profile.switched": "Profile active: %@",

        // Connection-event kind labels
        "evt.connected": "Connected",
        "evt.disconnected": "Disconnected",
        "evt.timeout": "Timeout",
        "evt.icueConflict": "iCUE Conflict",
        "evt.hubWarning": "USB Hub",
        "evt.info": "Info",

        // Log & notification strings (manager / app view model; diagnostics
        // export reuses these texts unchanged)
        "log.pollRate": "Polling rate -> %@",
        "log.pollRateLocked": "Polling rate is locked by firmware over wireless",
        "log.sleepTimerOff": "Sleep timer -> Off",
        "log.sleepTimerMin": "Sleep timer -> %d min",
        "log.modeHardware": "Mode -> Hardware",
        "log.modeSoftware": "Mode -> Software",
        "log.openFailed": "IOHIDDeviceOpen failed (0x%08X)",
        "log.connected": "Connected (PID 0x%04X, Loc 0x%08X)",
        "log.disconnected": "Disconnected",
        "log.noChannel": "No channel",
        "log.authorizationCancelled": "Authorization cancelled",
        "log.unableToCreateAppleScript": "Unable to create AppleScript",
        "log.tapPermissionMissing": "Accessibility permission missing — navigation, anti-chatter and remaps are inactive. Grant it in System Settings, then switch back to FluxHID.",
        "log.bragiDevice": "Bragi Device",
        "log.hwButton": "%@ – HW Button #%d",
        "log.profileActivated": "Profile activated",
        "log.lowBattery": "Low battery: %d%%",
        "log.lowBatteryBody": "%@: %d%% battery remaining",
        "log.profileCopySuffix": "Copy",

        // Update check (GitHub releases)
        "update.available": "FluxHID %@ is available",
        "update.install": "Update now",
        "update.openPage": "Details",
        "update.dismiss": "Later",
        "update.checking": "Checking for updates…",
        "update.upToDate": "FluxHID is up to date",
        "update.checkNow": "Check for updates",
        "update.parseFailed": "Could not read the latest release",
        "update.noZipAsset": "No downloadable update found",
        "update.checksumMismatch": "Downloaded update failed its checksum check",
        "update.notBundled": "Update install requires the bundled app",
        "update.unzipFailed": "Could not unpack the update",
        "update.appNotFound": "Update archive did not contain FluxHID.app"
    ]

    private static let de: [String: String] = [
        // App & Navigation
        "app.name": "FluxHID",
        "app.subtitle": "Nativer HID-Treiber, RGB-Engine & Eingabe-Suite ohne iCUE-Ballast",
        "tab.overview": "Übersicht",
        "tab.mouse": "Maus",
        "tab.keyboard": "Tastatur & Makros",
        "tab.lighting": "Beleuchtung (RGB)",
        "tab.profiles": "Profile",
        "tab.diagnostics": "Diagnose & Einstellungen",
        "rgb.noDevicesHint": "Verbinde ein Corsair-Gerät per USB oder Slipstream-Empfänger. Über Bluetooth bieten viele Geräte keine RGB-Steuerung.",
        "lighting.whiteBacklight": "Tastatur-Beleuchtung",
        "lighting.whiteBacklightHint": "Helligkeit der weißen Tastaturbeleuchtung unterstützter Logitech-Tastaturen (z. B. MX Keys).",
        "tab.about": "Über",
        "about.tagline": "Ein nativer macOS-Treiber für Corsair- und Logitech-Geräte.",
        "about.description": "FluxHID steuert Beleuchtung, DPI, Abtastrate und Akkustatus unterstützter Geräte ohne iCUE oder Logitech-Software. Die Kommunikation läuft direkt über IOKit und die Herstellerprotokolle.",
        "about.version": "Version",
        "about.links": "Links",
        "about.source": "Quellcode",
        "about.releases": "Releases",
        "about.license": "Lizenz (MIT)",
        "about.credits": "Danksagung",
        "about.creditsText": "Umgesetzt mit SwiftUI, IOKit und öffentlicher Protokolldokumentation. Das HID++-Verhalten wurde mit Open-Source-Implementierungen und öffentlichen Spezifikationen abgeglichen; es ist kein Fremdcode enthalten.",
        "about.disclaimer": "Corsair und Logitech sind Marken der jeweiligen Inhaber. FluxHID ist ein unabhängiges Projekt und steht in keiner Verbindung zu ihnen.",
        "sidebar.language": "Sprache",
        "sidebar.profile": "Aktives Profil",
        "sidebar.filterActive": "Eingabefilter aktiv",
        "sidebar.filterLimited": "Berechtigung fehlt",
        "sidebar.icueClear": "Kein HID-Konflikt",
        "sidebar.icueConflict": "iCUE-Konflikt",
        "toolbar.rescan": "Neu scannen",

        // Menu Bar
        "menubar.openDashboard": "Dashboard öffnen",
        "menubar.quit": "FluxHID beenden",
        "menubar.noDevices": "Keine HID-Geräte erkannt",
        "menubar.noDevicesHint": "Stecke den Funk-Empfänger oder das USB-Kabel ein und klicke Neu scannen.",
        "menubar.dpiQuick": "DPI Schnellwahl",
        "menubar.antiChatter": "Anti-Chatter (%d ms)",
        "menubar.rgbBrightness": "RGB Helligkeit",
        "menubar.rgbMode": "RGB Modus",
        "menubar.enableAccessibility": "Bedienungshilfen öffnen…",
        "menubar.icueActive": "iCUE läuft noch (HID-Konflikt)",
        "menubar.stopNow": "Beenden",
        "menubar.bat.title": "Akku-Anzeige in der Menüleiste",
        "menubar.bat.all": "Alle Funk-Geräte",
        "menubar.bat.selected": "Nur ausgewählte Geräte",
        "menubar.bat.primary": "Nur Hauptgerät",
        "menubar.bat.iconOnly": "Nur Symbol",
        "menubar.bat.preview": "Vorschau: %@",

        // Overview
        "overview.title": "FluxHID Übersicht",
        "overview.launchAtLogin": "Beim Anmelden starten",
        "overview.hardware": "Verbundene Hardware",
        "overview.noDevicesTitle": "Keine kompatiblen HID-Geräte gefunden",
        "overview.noDevicesDesc": "Stecke deinen Wireless-Empfänger an oder verbinde Maus/Tastatur per USB-Kabel.",
        "overview.blockedChatter": "Blockierte Doppeleingaben",
        "overview.debounceSub": "Debounce %d ms aktiv",
        "overview.filterDisabled": "Filter deaktiviert",
        "overview.mouseDropouts": "Maus-Aussetzer erkannt",
        "overview.lastFreeze": "Letzter: %.0f ms",
        "overview.stable": "Stabil",
        "overview.mouseAccel": "Mausbeschleunigung",
        "overview.accelOff": "Aus (Linear)",
        "overview.accelDefault": "macOS Standard",
        "overview.sensitivitySub": "Empfindlichkeit %.2fx",
        "overview.battery": "Akku:",
        "overview.pollingRate": "Polling-Rate:",
        "overview.dpi": "DPI:",
        "overview.firmware": "Firmware:",
        "overview.location": "USB Location:",
        "overview.latency": "HID Latenz:",

        // Banners
        "banner.icueTitle": "Corsair iCUE App/Dienst läuft noch",
        "banner.icueDesc": "Aktive Prozesse (%@) konkurrieren um HID-Schnittstelle 0xFF42 und verursachen Abbrüche.",
        "banner.icueStopUser": "iCUE beenden",
        "banner.icueStopAdmin": "Root-Dienste stoppen (Admin)",
        "banner.axTitle": "Bedienungshilfen-Berechtigung erforderlich",
        "banner.axDesc": "Aktiviere FluxHID unter Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen für Anti-Chatter, Maus-Scrollfix, Key-Remaps & Makros. Aktueller Pfad: %@",
        "banner.axOpenSettings": "Systemeinstellungen öffnen",
        "banner.axRevealFinder": "Im Finder zeigen",
        "banner.axRelaunch": "App neu starten",
        "banner.hubTitle": "2,4-GHz-Empfänger teilen sich denselben USB-Hub (%@)",
        "banner.hubDesc": "Erkannte Empfänger: %@ (%@). Direkt nebeneinander in einem USB-Hub stören sich 2,4-GHz-Funkdongles gegenseitig. Empfehlung: Mindestens einen Empfänger per USB-Verlängerungskabel trennen.",

        // Mouse
        "mouse.hardwareSection": "Maus-Hardware",
        "mouse.noMouse": "Keine Bragi-Maus erkannt. macOS Zeiger-, Scroll- & Tasten-Fixes unten funktionieren trotzdem mit jeder Maus.",
        "mouse.selectDevice": "Ausgewählte Maus",
        "mouse.activeDevice": "Aktive Maus",
        "mouse.dpiStages": "5 editierbare DPI-Stufen",
        "mouse.activeDPI": "Aktiv: %d DPI",
        "mouse.stageLabel": "Stufe %d",
        "mouse.linkXY": "X/Y koppeln",
        "mouse.sniperDPI": "Sniper-DPI",
        "mouse.applyDPI": "Auf Maus anwenden",
        "mouse.smartShift": "SmartShift",
        "mouse.smartShiftThreshold": "Auslöseschwelle",
        "mouse.smartShiftTorque": "Rastkraft",
        "smartshift.freespin": "Freilauf",
        "smartshift.ratchet": "Rastung",
        "mouse.pollingRate": "Polling-Rate",
        "mouse.angleSnapping": "Angle Snapping (Linienbegradigung)",
        "mouse.nonBragiNote": "Diese Maus nutzt %@. macOS Zeiger-, Scroll- und Tasten-Remapping unten funktionieren voll; direkte Bragi-DPI sind für dieses Protokoll nicht verfügbar.",
        "mouse.macosSection": "macOS Zeiger & Scrollrad (Trackpad bleibt unberührt)",
        "mouse.disableAccel": "macOS Mausbeschleunigung deaktivieren (Lineares Tracking)",
        "mouse.sensitivity": "macOS Zeiger-Geschwindigkeit",
        "mouse.reverseScroll": "Nur Maus-Scrollrichtung umkehren (Trackpad bleibt Standard)",
        "mouse.scrollSpeed": "Mausrad Scroll-Multiplikator",
        "mouse.buttonsSection": "Maustasten-Belegung",
        "mouse.btnBack": "Seitentaste Zurück (Taste 4)",
        "mouse.btnForward": "Seitentaste Vorwärts (Taste 5)",
        "mouse.btnMiddle": "Mittelklick (Taste 3)",
        "mouse.btnExtra5": "Zusatz-Seitentaste (Taste 6)",
        "mouse.detectButton": "Taste erkennen",
        "mouse.detectingButton": "Maustaste drücken…",
        "mouse.addButtonMenu": "Taste hinzufügen",
        "mouse.dynamicBtn": "Taste %d (HID-Index %d)",
        "mouse.hwButton": "Hardware-Taste #%d (0x%@)",
        "mouse.lastButton": "Zuletzt erkannte Zusatz-Maustaste: Taste %d (HID-Index %d)",
        "mouse.lastVendorButton": "Zuletzt erkannte Hersteller-Taste: %@",
        "mouse.pressToTest": "Tipp: Drücke eine beliebige Seiten-, Mittel- oder Zusatztaste – oder klicke oben auf „Taste erkennen“.",
        "mouse.multiButtonHint": "Unterstützt universell alle macOS-HID-Maustasten (Tasten 3–32 aller Marken) sowie Bragi-Hardware-Events. Reine Firmware-Tasten (z. B. DPI-/Profil-Umschalter ohne HID-Event) bleiben hardwaregesteuert.",

        // Keyboard & Macros
        "kb.chatterSection": "Anti-Chatter (Schutz vor Doppeleingaben)",
        "kb.enableChatter": "Anti-Chatter Filter aktivieren",
        "kb.debounceTime": "Globale Debounce-Zeit",
        "kb.debounceHint": "Empfohlen: 35–50 ms. Filtert schnelles Schalterprellen, während Gedrückthalten (Auto-Repeat) voll erhalten bleibt.",
        "kb.blockedCount": "Blockierte Doppeleingaben",
        "kb.resetStats": "Statistik zurücksetzen",
        "kb.testField": "Hier schnell tippen zum Testen des Anti-Chatter-Filters…",
        "kb.problemKeys": "Erkannte Problem-Tasten",
        "kb.blockedTimes": "%dx blockiert",
        "kb.shortestBounce": "• kürzestes Prellen: %.1f ms",
        "kb.overrideReset": "Override: %d ms (Reset)",
        "kb.boostKey": "+20 ms für Taste",
        "kb.hardwareSection": "Tastatur-Hardware & Layout",
        "kb.selectDevice": "Ausgewählte Tastatur",
        "kb.activeDevice": "Aktive Tastatur",
        "kb.pollingRate": "Tastatur Polling-Rate",
        "kb.pollingLocked": "1000 Hz (Durch 2,4-GHz-Firmware festgelegt)",
        "kb.sleepTimer": "Funk-Ruhezustand nach Inaktivität",
        "kb.sleepOff": "Aus",
        "kb.sleepMin": "%d Min.",
        "kb.sub.chatter": "Anti-Chatter",
        "kb.sub.layout": "Hardware & Remaps",
        "kb.sub.macros": "Makro-Studio",
        "kb.swapCmdOpt": "Command (⌘) und Option (⌥) tauschen",
        "kb.capsToEsc": "Caps Lock als Escape (⎋) verwenden",
        "kb.remapSection": "Eigene Tastenbelegung (Key Remapper)",
        "kb.addRemap": "Remapping hinzufügen",
        "kb.fromKey": "Quelltaste",
        "kb.toKey": "Zieltaste",
        "kb.remapEmpty": "Noch keine eigenen Tastenbelegungen vorhanden. Wähle oben Tasten aus oder klicke auf das Aufnahme-Symbol.",
        "kb.recordKey": "Taste aufnehmen",
        "kb.pressAnyKey": "Taste drücken…",
        "kb.sameKeyHint": "Quell- und Zieltaste müssen unterschiedlich sein.",
        "kb.clearAll": "Alle löschen",
        "kb.macroSection": "Makro-Studio",
        "kb.newMacro": "Neues Makro",
        "kb.macroName": "Makro-Name",
        "kb.macroText": "Text zum Tippen",
        "kb.macroDelay": "Pause (ms)",
        "kb.addTextStep": "+ Text-Schritt",
        "kb.addKeyStep": "+ Tastendruck",
        "kb.addDelayStep": "+ Pause",
        "kb.testMacro": "Testlauf",
        "kb.delete": "Löschen",

        // Lighting
        "rgb.preview": "Live RGB-Vorschau",
        "rgb.stabilityTip": "Der Hardware-/Onboard-Modus speichert Effekte direkt auf dem Gerät ohne Funklast. Software-Effekte (Regenbogenwelle, Atmen, Farbwechsel) streamen flüssige Frames über Bragi HID.",
        "rgb.controls": "Beleuchtungs-Steuerung",
        "rgb.effect": "Lichteffekt",
        "rgb.primaryColor": "Primärfarbe",
        "rgb.secondaryColor": "Sekundärfarbe",
        "rgb.brightness": "Helligkeit",
        "rgb.speed": "Geschwindigkeit",
        "rgb.syncAll": "Effekt auf alle Geräte synchronisieren",
        "rgb.applyNow": "Beleuchtung anwenden",
        "rgb.swatches": "Schnellwahl-Farben",
        "rgb.devices": "Verbundene RGB-Geräte",
        "rgb.noDevices": "Keine steuerbaren RGB-Geräte verbunden.",

        // Profiles
        "profiles.title": "Profile & App-Automatik",
        "profiles.autoSwitch": "Profil automatisch nach aktiver App wechseln",
        "profiles.newProfile": "Neues Profil",
        "profiles.duplicate": "Duplizieren",
        "profiles.exportJSON": "JSON exportieren…",
        "profiles.importJSON": "JSON importieren…",
        "profiles.activeBadge": "Aktiv",
        "profiles.activate": "Aktivieren",
        "profiles.name": "Profilname",
        "profiles.linkedApp": "Verknüpfte App Bundle-ID (Optional)",
        "profiles.pickRunningApp": "Laufende App wählen…",
        "profiles.none": "Keine (Manuell)",

        // Diagnostics & Settings
        "diag.permissions": "macOS Berechtigungen",
        "diag.axGranted": "Bedienungshilfen freigegeben",
        "diag.axMissing": "Bedienungshilfen nicht freigegeben",
        "diag.tapActive": "CGEventTap Eingabefilter aktiv",
        "diag.tapInactive": "CGEventTap Eingabefilter pausiert",
        "diag.bundlePath": "App-Pfad",
        "diag.icueSection": "iCUE-Konflikt & Bereinigung",
        "diag.icueUserClear": "Keine iCUE-Benutzer-App aktiv",
        "diag.icueUserActive": "Aktive iCUE-Prozesse: %@",
        "diag.icueRootClear": "Kein iCUE Root-Hintergrunddienst aktiv",
        "diag.icueRootActive": "Root-Hintergrunddienst: %@",
        "diag.icueDext": "DriverKit-Erweiterung registriert: %@",
        "diag.icueDextHint": "macOS System Extensions lassen sich während der Installation nicht beenden. Nutze scripts/uninstall-icue.sh im Terminal zur vollständigen Entfernung.",
        "diag.uninstallScript": "Skript zum sauberen Entfernen von iCUE:",
        "diag.generalSection": "Allgemein & Akku-Warnung",
        "diag.pollInterval": "Akku & Status alle %d Sekunden prüfen",
        "diag.lowBatEnable": "Bei niedrigem Akkustand warnen",
        "diag.lowBatThreshold": "Akku-Warnschwelle: %d%%",
        "diag.eventsSection": "Verbindungs- & Ereignisprotokoll",
        "diag.clearEvents": "Protokoll leeren",
        "diag.copyEvents": "Protokoll kopieren",
        "diag.noEvents": "Noch keine Ereignisse protokolliert.",
        "diag.copyDump": "Geräte-Dump für GitHub kopieren",
        "diag.copied": "In Zwischenablage kopiert!",
        "diag.driversSection": "Geladene Geräte-Treiber",

        // Enums
        "kind.mouse": "Maus",
        "kind.keyboard": "Tastatur",
        "kind.dongle": "Empfänger",
        "kind.headset": "Headset",
        "kind.accessory": "Zubehör",
        "kind.unknown": "Gerät",
        "bat.unknown": "Unbekannt",
        "bat.charging": "Lädt",
        "bat.discharging": "Akkubetrieb",
        "bat.full": "Voll geladen",
        "poll.500": "500 Hz (Empfohlen für macOS)",
        "rgb.hardware": "Hardware / Onboard (Keine Funklast)",
        "rgb.solid": "Statische Farbe",
        "rgb.rainbowWave": "Regenbogenwelle",
        "rgb.breathing": "Atmen",
        "rgb.colorCycle": "Farbwechsel",
        "rgb.batteryStatus": "Akku-Statusanzeige",
        "rgb.off": "Licht Aus",

        // Mouse button actions
        "mouseAction.passthrough": "Standard (Unverändert)",
        "mouseAction.nativeSwipeBack": "Zurück navigieren (Universal)",
        "mouseAction.nativeSwipeForward": "Vorwärts navigieren (Universal)",
        "mouseAction.browserBack": "Tastenkürzel Zurück (⌘←)",
        "mouseAction.browserForward": "Tastenkürzel Vorwärts (⌘→)",
        "mouseAction.missionControl": "Mission Control",
        "mouseAction.appExpose": "App-Exposé",
        "mouseAction.spaceLeft": "Space nach links",
        "mouseAction.spaceRight": "Space nach rechts",
        "mouseAction.copy": "Kopieren (⌘C)",
        "mouseAction.paste": "Einfügen (⌘V)",
        "mouseAction.playPause": "Wiedergabe / Pause",
        "mouseAction.mute": "Stummschalten",
        "mouseAction.sniperDPI": "Sniper-DPI (Halten)",
        "mouseAction.dpiUp": "DPI erhöhen (nächste Stufe)",
        "mouseAction.dpiDown": "DPI verringern (vorherige Stufe)",
        "mouseAction.dpiCycle": "DPI-Stufen durchschalten",
        "mouse.searchActions": "Aktionen durchsuchen…",
        "mouseCategory.custom": "Eigene",
        "mouseCategory.navigation": "Navigation & Spaces",
        "mouseCategory.system": "macOS-System",
        "mouseCategory.media": "Medien & Display",
        "mouseCategory.windows": "Fenster & Tabs",
        "mouseCategory.editing": "Bearbeiten",
        "mouseCategory.fluxhid": "FluxHID",
        "mouseAction.customShortcut": "Eigene Tastenkombination",
        "mouseAction.openTarget": "App / URL öffnen",
        "mouse.shortcutRecord": "Tastenkürzel aufnehmen",
        "mouse.shortcutPress": "Tasten drücken…",
        "mouse.shortcutNone": "Noch kein Tastenkürzel",
        "mouse.openTargetPlaceholder": "App-Pfad, Bundle-ID oder URL (https://…)",
        "mouse.chooseApp": "App wählen…",
        "mouse.openTargetInvalid": "Ziel nicht gefunden (Pfad, Bundle-ID oder URL).",
        "mouseAction.showDesktop": "Schreibtisch zeigen",
        "mouseAction.launchpad": "Launchpad",
        "mouseAction.spotlight": "Spotlight (⌘Leertaste)",
        "mouseAction.screenshotArea": "Bildschirmfoto Bereich (⌘⇧4)",
        "mouseAction.screenshotFull": "Bildschirmfoto Bildschirm (⌘⇧3)",
        "mouseAction.screenshotOptions": "Bildschirmfoto Optionen (⌘⇧5)",
        "mouseAction.lockScreen": "Bildschirm sperren (⌃⌘Q)",
        "mouseAction.volumeUp": "Lautstärke erhöhen",
        "mouseAction.volumeDown": "Lautstärke verringern",
        "mouseAction.nextTrack": "Nächster Titel",
        "mouseAction.previousTrack": "Vorheriger Titel",
        "mouseAction.brightnessUp": "Helligkeit erhöhen",
        "mouseAction.brightnessDown": "Helligkeit verringern",
        "mouseAction.closeWindow": "Fenster schließen (⌘W)",
        "mouseAction.quitApp": "App beenden (⌘Q)",
        "mouseAction.fullscreen": "Vollbild umschalten (⌃⌘F)",
        "mouseAction.switchWindow": "Fenster wechseln (⌘`)",
        "mouseAction.newTab": "Neuer Tab (⌘T)",
        "mouseAction.reopenTab": "Tab wieder öffnen (⌘⇧T)",
        "mouseAction.cut": "Ausschneiden (⌘X)",
        "mouseAction.selectAll": "Alles auswählen (⌘A)",
        "mouseAction.undo": "Widerrufen (⌘Z)",
        "mouseAction.redo": "Wiederholen (⌘⇧Z)",
        "mouseAction.nextProfile": "Nächstes Profil",
        "mouseAction.previousProfile": "Vorheriges Profil",
        "profile.switched": "Profil aktiv: %@",

        // Connection-event kind labels
        "evt.connected": "Verbunden",
        "evt.disconnected": "Getrennt",
        "evt.timeout": "Timeout",
        "evt.icueConflict": "iCUE-Konflikt",
        "evt.hubWarning": "USB Hub",
        "evt.info": "Info",

        // Log & notification strings (manager / app view model; diagnostics
        // export reuses these texts unchanged)
        "log.pollRate": "Polling-Rate -> %@",
        "log.pollRateLocked": "Polling-Rate ist per Firmware über Funk gesperrt",
        "log.sleepTimerOff": "Sleep-Timer -> Aus",
        "log.sleepTimerMin": "Sleep-Timer -> %d Min.",
        "log.modeHardware": "Modus -> Hardware",
        "log.modeSoftware": "Modus -> Software",
        "log.openFailed": "IOHIDDeviceOpen fehlgeschlagen (0x%08X)",
        "log.connected": "Verbunden (PID 0x%04X, Loc 0x%08X)",
        "log.disconnected": "Getrennt",
        "log.noChannel": "Kein Kanal",
        "log.authorizationCancelled": "Autorisierung abgebrochen",
        "log.unableToCreateAppleScript": "AppleScript konnte nicht erstellt werden",
        "log.tapPermissionMissing": "Bedienungshilfen-Berechtigung fehlt — Navigation, Anti-Chatter und Remaps sind inaktiv. In den Systemeinstellungen erteilen und zu FluxHID zurückwechseln.",
        "log.bragiDevice": "Bragi-Gerät",
        "log.hwButton": "%@ – HW-Taste #%d",
        "log.profileActivated": "Profil aktiviert",
        "log.lowBattery": "Niedriger Akku: %d%%",
        "log.lowBatteryBody": "%@: noch %d%% Akku",
        "log.profileCopySuffix": "Kopie",

        // Update check (GitHub releases)
        "update.available": "FluxHID %@ ist verfügbar",
        "update.install": "Jetzt aktualisieren",
        "update.openPage": "Details",
        "update.dismiss": "Später",
        "update.checking": "Suche nach Updates…",
        "update.upToDate": "FluxHID ist aktuell",
        "update.checkNow": "Nach Updates suchen",
        "update.parseFailed": "Konnte die neueste Version nicht lesen",
        "update.noZipAsset": "Kein herunterladbares Update gefunden",
        "update.checksumMismatch": "Update-Prüfsumme stimmt nicht überein",
        "update.notBundled": "Update erfordert die gebündelte App",
        "update.unzipFailed": "Update konnte nicht entpackt werden",
        "update.appNotFound": "Update-Archiv enthält keine FluxHID.app"
    ]
}
