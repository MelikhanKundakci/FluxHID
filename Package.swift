// swift-tools-version: 6.0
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
