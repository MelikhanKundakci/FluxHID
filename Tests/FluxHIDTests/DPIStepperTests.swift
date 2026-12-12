// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
@testable import FluxHIDCore

final class DPIStepperTests: XCTestCase {
    private let stages = [400, 800, 1600, 3200, 6400]

    func testUpMovesToNextStage() {
        XCTAssertEqual(DPIStepper.next(current: 800, stages: stages, direction: .up), 1600)
    }

    func testUpClampsAtHighestStage() {
        XCTAssertEqual(DPIStepper.next(current: 6400, stages: stages, direction: .up), 6400)
    }

    func testDownMovesToPreviousStage() {
        XCTAssertEqual(DPIStepper.next(current: 3200, stages: stages, direction: .down), 1600)
    }

    func testDownClampsAtLowestStage() {
        XCTAssertEqual(DPIStepper.next(current: 400, stages: stages, direction: .down), 400)
    }

    func testCycleWrapsAround() {
        XCTAssertEqual(DPIStepper.next(current: 6400, stages: stages, direction: .cycle), 400)
        XCTAssertEqual(DPIStepper.next(current: 800, stages: stages, direction: .cycle), 1600)
    }

    func testUnknownCurrentStartsAtNextHigherStage() {
        XCTAssertEqual(DPIStepper.next(current: 1000, stages: stages, direction: .up), 1600)
        XCTAssertEqual(DPIStepper.next(current: 1000, stages: stages, direction: .cycle), 1600)
    }

    func testUnsortedStagesUseAscendingOrderForUpDown() {
        let unsorted = [1600, 400, 6400, 800, 3200]
        XCTAssertEqual(DPIStepper.next(current: 1600, stages: unsorted, direction: .up), 3200)
        XCTAssertEqual(DPIStepper.next(current: 1600, stages: unsorted, direction: .down), 800)
    }

    func testNilCurrentAndEmptyStages() {
        XCTAssertEqual(DPIStepper.next(current: nil, stages: stages, direction: .up), 400)
        XCTAssertNil(DPIStepper.next(current: 800, stages: [], direction: .up))
    }
}
