// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@preconcurrency import CoreFoundation
import Foundation
import IOKit

/// User pointer settings the controller writes to the global preferences.
///
/// Both keys live in `kCFPreferencesAnyApplication` (`.GlobalPreferences`),
/// i.e. they change the pointer for the whole session — trackpad included —
/// and they persist across reboots. That is why the controller snapshots the
/// values it found before the first write and puts them back on quit.
public struct PointerSettingsSnapshot: Codable, Equatable, Sendable {
    /// `com.apple.mouse.linear`; `nil` = the key was not set.
    public var linear: Bool?
    /// `com.apple.mouse.scaling`; `nil` = the key was not set.
    public var scaling: Double?

    public init(linear: Bool?, scaling: Double?) {
        self.linear = linear
        self.scaling = scaling
    }

    public var isEmpty: Bool { linear == nil && scaling == nil }
}

/// Read/write access to the pointer preferences. Injectable so the restore
/// policy can be exercised without touching the real (system-wide) domain.
public protocol PointerPreferencesStore: Sendable {
    func readLinear() -> Bool?
    func readScaling() -> Double?
    /// `nil` removes the key, restoring the macOS default for it.
    func writeLinear(_ value: Bool?)
    func writeScaling(_ value: Double?)
    /// Live (non-persistent) acceleration parameter of `IOHIDSystem`.
    func applyRuntimeAcceleration(_ value: Double)
    /// Persists pending writes immediately.
    func flush()
}

/// The real global preference domain plus the live `IOHIDSystem` parameter.
public struct GlobalPointerPreferences: PointerPreferencesStore {
    private nonisolated(unsafe) static let linearKey = "com.apple.mouse.linear" as CFString
    private nonisolated(unsafe) static let scalingKey = "com.apple.mouse.scaling" as CFString

    public init() {}

    public func readLinear() -> Bool? {
        guard let value = CFPreferencesCopyValue(
            Self.linearKey,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            return nil
        }
        return value as? Bool
    }

    public func readScaling() -> Double? {
        guard let value = CFPreferencesCopyValue(
            Self.scalingKey,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            return nil
        }
        return (value as? NSNumber)?.doubleValue
    }

    public func writeLinear(_ value: Bool?) {
        CFPreferencesSetValue(
            Self.linearKey,
            value.map { $0 as CFBoolean },
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    public func writeScaling(_ value: Double?) {
        CFPreferencesSetValue(
            Self.scalingKey,
            value.map { NSNumber(value: $0) },
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    public func applyRuntimeAcceleration(_ value: Double) {
        let matching = IOServiceMatching("IOHIDSystem")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }

        var connect: io_connect_t = 0
        let openResult = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect)
        guard openResult == KERN_SUCCESS else { return }
        defer { IOServiceClose(connect) }

        var param = Int32(value * 65536.0)
        let key = "HIDMouseAcceleration" as CFString
        // IOHIDSetParameter is deprecated since macOS 10.12 but remains the
        // only public way to set HIDMouseAcceleration live without a
        // logout; kept deliberately, scoped to this bridge.
        _ = IOHIDSetParameter(connect, key, &param, IOByteCount(MemoryLayout<Int32>.size))
    }

    public func flush() {
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }
}

/// Persists what the controller overwrote so a crash/relaunch cannot lose
/// the user's originals (a restarted app would otherwise snapshot its own
/// values as "original" and never really restore anything).
public protocol PointerSettingsJournal: Sendable {
    func loadOriginals() -> PointerSettingsSnapshot?
    func loadWritten() -> PointerSettingsSnapshot?
    func save(originals: PointerSettingsSnapshot?, written: PointerSettingsSnapshot?)
}

/// Default journal: two small JSON blobs in the app's user defaults.
public final class UserDefaultsPointerJournal: PointerSettingsJournal, @unchecked Sendable {
    private let defaults: UserDefaults
    private let originalsKey: String
    private let writtenKey: String
    private let lock = NSLock()

    public init(
        defaults: UserDefaults = .standard,
        originalsKey: String = "dev.fluxhid.pointer.originals",
        writtenKey: String = "dev.fluxhid.pointer.written"
    ) {
        self.defaults = defaults
        self.originalsKey = originalsKey
        self.writtenKey = writtenKey
    }

    public func loadOriginals() -> PointerSettingsSnapshot? {
        decode(originalsKey)
    }

    public func loadWritten() -> PointerSettingsSnapshot? {
        decode(writtenKey)
    }

    public func save(originals: PointerSettingsSnapshot?, written: PointerSettingsSnapshot?) {
        lock.lock()
        defer { lock.unlock() }
        write(originals, key: originalsKey)
        write(written, key: writtenKey)
    }

    private func decode(_ key: String) -> PointerSettingsSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PointerSettingsSnapshot.self, from: data)
    }

    private func write(_ snapshot: PointerSettingsSnapshot?, key: String) {
        guard let snapshot else {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Current pointer state as shown in Diagnostics.
public struct PointerSettingsStatus: Equatable, Sendable {
    public let current: PointerSettingsSnapshot
    /// Values that were present before FluxHID wrote anything (`nil` = unknown).
    public let originals: PointerSettingsSnapshot?
    /// `true` while the current values are still the ones FluxHID wrote.
    public let isOwnedByFluxHID: Bool

    public var canRestoreOriginals: Bool { originals != nil }
}

/// Controls macOS pointer linear mode (mouse acceleration disable) and
/// sensitivity — and, unlike before, puts the system back the way it was.
public enum MouseAccelerationController {
    /// Live environment (real preferences + user-defaults journal).
    public static var liveEnvironment: PointerControlEnvironment {
        PointerControlEnvironment(store: GlobalPointerPreferences(), journal: UserDefaultsPointerJournal())
    }

    /// Applies the profile's pointer settings and remembers what it replaced
    /// (the very first write of a session snapshots the originals).
    public static func apply(
        disableAcceleration: Bool,
        sensitivity: Double,
        in environment: PointerControlEnvironment = liveEnvironment
    ) {
        let clampedSens = min(3.0, max(0.2, sensitivity))

        if environment.journal.loadOriginals() == nil {
            let originals = PointerSettingsSnapshot(
                linear: environment.store.readLinear(),
                scaling: environment.store.readScaling()
            )
            environment.journal.save(originals: originals, written: nil)
        }

        environment.store.writeLinear(disableAcceleration)
        environment.store.writeScaling(clampedSens)
        environment.store.flush()
        environment.store.applyRuntimeAcceleration(disableAcceleration ? -1.0 : clampedSens)

        environment.journal.save(
            originals: environment.journal.loadOriginals(),
            written: PointerSettingsSnapshot(linear: disableAcceleration, scaling: clampedSens)
        )
    }

    /// Puts the snapshotted values back — but only if this app's values are
    /// still in place. If the user changed the pointer speed in System
    /// Settings meanwhile, their choice wins and nothing is overwritten.
    ///
    /// - Returns: `true` when the originals were restored.
    @discardableResult
    public static func restoreOriginals(
        in environment: PointerControlEnvironment = liveEnvironment
    ) -> Bool {
        guard let originals = environment.journal.loadOriginals() else { return false }
        let written = environment.journal.loadWritten()

        let current = PointerSettingsSnapshot(
            linear: environment.store.readLinear(),
            scaling: environment.store.readScaling()
        )
        if let written, !isOwned(current: current, written: written) {
            // Someone else changed the settings in the meantime.
            environment.journal.save(originals: nil, written: nil)
            return false
        }

        environment.store.writeLinear(originals.linear)
        environment.store.writeScaling(originals.scaling)
        environment.store.flush()
        environment.store.applyRuntimeAcceleration(originals.scaling ?? 1.0)
        environment.journal.save(originals: nil, written: nil)
        return true
    }

    /// Fallback for systems whose originals were never snapshotted (older
    /// builds wrote the keys without recording anything): removes FluxHID's
    /// override so macOS falls back to its own defaults.
    public static func resetToSystemDefaults(
        in environment: PointerControlEnvironment = liveEnvironment
    ) {
        environment.store.writeLinear(nil)
        environment.store.writeScaling(nil)
        environment.store.flush()
        environment.store.applyRuntimeAcceleration(1.0)
        environment.journal.save(originals: nil, written: nil)
    }

    /// Restores the originals when known, otherwise removes the override.
    /// Used by Diagnostics: one button that always leaves a clean state.
    public static func restoreOrReset(
        in environment: PointerControlEnvironment = liveEnvironment
    ) -> Bool {
        if restoreOriginals(in: environment) { return true }
        resetToSystemDefaults(in: environment)
        return false
    }

    public static func status(
        in environment: PointerControlEnvironment = liveEnvironment
    ) -> PointerSettingsStatus {
        let current = PointerSettingsSnapshot(
            linear: environment.store.readLinear(),
            scaling: environment.store.readScaling()
        )
        let written = environment.journal.loadWritten()
        return PointerSettingsStatus(
            current: current,
            originals: environment.journal.loadOriginals(),
            isOwnedByFluxHID: written.map { isOwned(current: current, written: $0) } ?? false
        )
    }

    public static func isLinearMouseEnabled(
        in environment: PointerControlEnvironment = liveEnvironment
    ) -> Bool {
        environment.store.readLinear() ?? false
    }

    /// `true` while every value the app wrote is still in place.
    static func isOwned(current: PointerSettingsSnapshot, written: PointerSettingsSnapshot) -> Bool {
        if let writtenLinear = written.linear, current.linear != writtenLinear { return false }
        if let writtenScaling = written.scaling,
           let currentScaling = current.scaling,
           abs(currentScaling - writtenScaling) > 0.001 {
            return false
        }
        // A written scaling that is now absent was changed by someone else.
        if written.scaling != nil && current.scaling == nil { return false }
        return true
    }
}

/// The two collaborators the controller needs, bundled so tests can swap in
/// in-memory implementations and never touch the real pointer settings.
public struct PointerControlEnvironment: Sendable {
    public var store: any PointerPreferencesStore
    public var journal: any PointerSettingsJournal

    public init(store: any PointerPreferencesStore, journal: any PointerSettingsJournal) {
        self.store = store
        self.journal = journal
    }
}
