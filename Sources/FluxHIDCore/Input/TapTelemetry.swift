// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Rolling latency samples for the CGEventTap callback.
///
/// The tap runs on the input path, so its own cost *is* input latency. A
/// fixed-size ring keeps the hot path to one array write; percentile and
/// average are computed only when Diagnostics asks (every few seconds).
public struct TapLatencyTracker: Equatable, Sendable {
    /// Number of stored samples (ring capacity).
    public static let capacity = 256

    private var samples: [Double]
    private var writeIndex: Int = 0
    private var filled: Int = 0
    public private(set) var maxMicros: Double = 0
    public private(set) var count: Int = 0

    public init() {
        self.samples = Array(repeating: 0, count: Self.capacity)
    }

    /// Records one callback duration in microseconds.
    public mutating func record(_ micros: Double) {
        guard micros.isFinite, micros >= 0 else { return }
        samples[writeIndex] = micros
        writeIndex = (writeIndex + 1) % Self.capacity
        filled = min(filled + 1, Self.capacity)
        count += 1
        maxMicros = max(maxMicros, micros)
    }

    public var averageMicros: Double {
        guard filled > 0 else { return 0 }
        var sum = 0.0
        for index in 0..<filled {
            sum += samples[index]
        }
        return sum / Double(filled)
    }

    /// 99th percentile of the stored window (0 when empty).
    public func percentileMicros(_ percentile: Double) -> Double {
        guard filled > 0 else { return 0 }
        let sorted = Array(samples[0..<filled]).sorted()
        let clamped = min(1.0, max(0.0, percentile))
        let rank = Int((Double(sorted.count - 1) * clamped).rounded())
        return sorted[rank]
    }

    public mutating func reset() {
        samples = Array(repeating: 0, count: Self.capacity)
        writeIndex = 0
        filled = 0
        maxMicros = 0
        count = 0
    }
}

/// Why the tap dropped an event. Surfaced in Diagnostics so "my side button
/// does nothing" can be attributed instead of guessed.
public enum TapSwallowReason: String, Equatable, Sendable, CaseIterable {
    /// Anti-chatter blocked a duplicate key-down.
    case chatter
    /// Transition guard / phantom button report.
    case guardWindow
    /// A bound action (Back/Forward, macro, capture) replaced the event.
    case binding
}

/// Snapshot of tap throughput and latency.
public struct TapTelemetry: Equatable, Sendable {
    public var eventCount: Int
    public var passedCount: Int
    public var swallowedByReason: [TapSwallowReason: Int]
    public var averageMicros: Double
    public var p99Micros: Double
    public var maxMicros: Double
    public var eventsPerSecond: Double

    public var swallowedCount: Int {
        swallowedByReason.values.reduce(0, +)
    }

    public var isEmpty: Bool { eventCount == 0 }

    public static let empty = TapTelemetry(
        eventCount: 0,
        passedCount: 0,
        swallowedByReason: [:],
        averageMicros: 0,
        p99Micros: 0,
        maxMicros: 0,
        eventsPerSecond: 0
    )
}
