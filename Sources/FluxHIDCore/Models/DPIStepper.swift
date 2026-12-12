// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Steps through the profile's DPI stages. Pure logic so the button actions
/// are testable without a mouse or an event tap.
public enum DPIStepDirection: Sendable {
    case up
    case down
    case cycle
}

public enum DPIStepper {
    public static func next(current: Int?, stages: [Int], direction: DPIStepDirection) -> Int? {
        guard !stages.isEmpty else { return nil }
        let ascending = Array(Set(stages)).sorted()
        guard let lowest = ascending.first, let highest = ascending.last else { return nil }
        guard let value = current else { return stages[0] }

        switch direction {
        case .up:
            return ascending.first { $0 > value } ?? highest
        case .down:
            return ascending.last { $0 < value } ?? lowest
        case .cycle:
            if let index = stages.firstIndex(of: value) {
                return stages[(index + 1) % stages.count]
            }
            return stages.first { $0 > value } ?? stages[0]
        }
    }
}
