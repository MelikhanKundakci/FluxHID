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

## Clean-Room & Contributor Licensing (MPL-2.0)

- All contributions must be original clean-room code. Do not copy code from GPL, LGPL or other projects; public documentation and behavior references are fine.
- By submitting a Pull Request, you agree that your contribution is licensed under the project's [Mozilla Public License 2.0](LICENSE), with the copyright/SPDX header preserved. Modified FluxHID source files stay available under the MPL-2.0 when distributed, while larger works may combine FluxHID with other code.
- New first-party source files must carry the MPL-2.0 header used across the repository.

## Pull Request Checklist

- [ ] `swift test` passes with zero failures.
- [ ] `./scripts/build-app.sh` produces a verified Universal Binary (`arm64` + `x86_64`).
- [ ] New UI labels are added to `Sources/FluxHIDCore/Localization/L10n.swift` (English & German).
- [ ] No vendor trademarked icons or proprietary binaries are included.
