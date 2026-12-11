# Contributing to FluxHID

Thank you for helping improve **FluxHID**!

## Development Setup

- macOS 14.0+ (Sonoma or newer)
- Xcode 16+ / Swift 6 toolchain

```bash
swift test
./scripts/build-app.sh
```

## Adding Support for Devices or Vendors

See [docs/ADDING_A_DRIVER.md](docs/ADDING_A_DRIVER.md) for a step-by-step guide on adding new USB Product IDs or implementing a new `PeripheralDriver` plugin.

## Clean-Room & Contributor Licensing (MIT)

- All contributions must be original clean-room code (do not copy code from GPL-licensed projects).
- By submitting a Pull Request to this repository, you agree that your contribution is licensed under the project's [MIT License](LICENSE), allowing FluxHID and its maintainers to distribute, modify, and package the software freely (including in signed/notarized or commercial distributions) while keeping the open-source codebase available under MIT.

## Pull Request Checklist

- [ ] `swift test` passes with zero failures.
- [ ] `./scripts/build-app.sh` produces a verified Universal Binary (`arm64` + `x86_64`).
- [ ] New UI labels are added to `Sources/FluxHIDCore/Localization/L10n.swift` (English & German).
- [ ] No vendor trademarked icons or proprietary binaries are included.
