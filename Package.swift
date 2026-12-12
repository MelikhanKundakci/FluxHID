// swift-tools-version: 6.0
// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

let package = Package(
    name: "FluxHID",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FluxHIDCore",
            targets: ["FluxHIDCore"]
        ),
        .executable(
            name: "FluxHID",
            targets: ["FluxHID"]
        ),
        .executable(
            name: "fluxhid-probe",
            targets: ["fluxhid-probe"]
        )
    ],
    targets: [
        .target(
            name: "FluxHIDCore",
            // Phase 5b: Swift 6 language mode for this target only
            // (package-wide swiftLanguageModes stays .v5). Strict
            // concurrency remains complete via the language mode; the
            // one remaining diagnostic is the documented
            // IOHIDSetParameter deprecation in MouseAccelerationController.
            // See docs/ARCHITECTURE.md §4.
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "FluxHID",
            dependencies: ["FluxHIDCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "fluxhid-probe",
            dependencies: ["FluxHIDCore"]
        ),
        .testTarget(
            name: "FluxHIDTests",
            dependencies: ["FluxHIDCore"]
        )
    ],
    swiftLanguageModes: [.v5]
)
