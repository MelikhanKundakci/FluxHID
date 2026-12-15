// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One battery reading of a device.
public struct BatterySample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let percent: Int

    public init(timestamp: Date, percent: Int) {
        self.timestamp = timestamp
        self.percent = percent
    }
}

/// Turns a short battery history into "≈ 4 %/h, still ~12 h".
///
/// The point is to answer "does the battery drain faster than it should?"
/// with a number instead of a feeling — and to make a regression after an
/// update visible. Deliberately conservative: a slope without enough time
/// span or with a rising segment (charging, or a re-calibrating gauge) is
/// reported as unknown rather than as a wrong estimate.
public enum BatteryTrend {
    /// Minimum span between the first and last sample before a rate is
    /// trusted (below that, measurement noise dominates).
    public static let minimumSpan: TimeInterval = 15 * 60
    /// Rates below this are treated as "not draining" (gauge noise).
    public static let minimumDrainPercentPerHour: Double = 0.2

    public enum Direction: Equatable, Sendable {
        case draining
        case charging
        case flat
    }

    /// Percent per hour, positive when the battery is draining. `nil` when
    /// the samples cannot support a statement.
    public static func drainPercentPerHour(samples: [BatterySample]) -> Double? {
        guard let trend = analyze(samples), trend.direction == .draining else { return nil }
        return trend.percentPerHour
    }

    /// Full analysis including the direction of the trend.
    public static func analyze(_ samples: [BatterySample]) -> (direction: Direction, percentPerHour: Double)? {
        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        let span = last.timestamp.timeIntervalSince(first.timestamp)
        guard span >= minimumSpan, sorted.count >= 2 else { return nil }

        // Least squares over (hours, percent).
        let hours = sorted.map { $0.timestamp.timeIntervalSince(first.timestamp) / 3600.0 }
        let values = sorted.map { Double($0.percent) }
        let n = Double(sorted.count)
        let meanX = hours.reduce(0, +) / n
        let meanY = values.reduce(0, +) / n
        var numerator = 0.0
        var denominator = 0.0
        for index in hours.indices {
            let dx = hours[index] - meanX
            numerator += dx * (values[index] - meanY)
            denominator += dx * dx
        }
        guard denominator > 0 else { return nil }

        let slope = numerator / denominator
        if slope > minimumDrainPercentPerHour {
            return (.charging, slope)
        }
        if slope < -minimumDrainPercentPerHour {
            return (.draining, -slope)
        }
        return (.flat, 0)
    }

    /// Hours left at the given drain rate. `nil` when the rate is too small
    /// to extrapolate from, or the battery is empty already.
    public static func estimatedRemainingHours(
        currentPercent: Int,
        drainPercentPerHour: Double
    ) -> Double? {
        guard drainPercentPerHour >= minimumDrainPercentPerHour, currentPercent > 0 else { return nil }
        return Double(currentPercent) / drainPercentPerHour
    }
}
