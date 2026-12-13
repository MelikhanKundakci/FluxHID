#!/usr/bin/env bash
# Copyright (c) 2026 Melikhan Kundakci
# SPDX-License-Identifier: MPL-2.0
#
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_DIR="$ROOT_DIR/dist/FluxHID.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

EXTRA="${SWIFT_BUILD_FLAGS:-}"

# APP_STORE=1 builds the App Store variant. The GitHub self-updater
# (Sources/FluxHIDCore/Update/UpdateChecker.swift, Sources/FluxHID/UpdateService.swift
# and the update UI) is compiled out via -DAPP_STORE, so this build contains
# zero updater code or UI.
if [[ "${APP_STORE:-}" == "1" ]]; then
    EXTRA="$EXTRA -Xswiftc -DAPP_STORE"
    echo "APP_STORE=1: excluding the self-updater from this build"
fi

# Central version source (Phase 0): FLUXHID_VERSION env wins, then git tag at
# HEAD, then the nearest v* tag, then a fallback. BUILD_NUMBER is the commit
# count (monotonic, never reused) unless FLUXHID_BUILD_NUMBER is set.
if [[ -n "${FLUXHID_VERSION:-}" ]]; then
    VERSION="${FLUXHID_VERSION#v}"
elif git describe --tags --exact-match >/dev/null 2>&1; then
    VERSION="$(git describe --tags --exact-match | sed 's/^v//')"
elif git describe --tags >/dev/null 2>&1; then
    VERSION="$(git describe --tags | sed -E 's/^v([0-9]+\.[0-9]+\.[0-9]+).*/\1/')"
else
    VERSION="1.1.0"
fi
BUILD_NUMBER="${FLUXHID_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 3)}"
echo "FluxHID version ${VERSION} (build ${BUILD_NUMBER})"

if [[ "${1:-}" == "--native-only" ]]; then
    echo "Building FluxHID (release native)..."
    # shellcheck disable=SC2086
    swift build -c release $EXTRA
    # shellcheck disable=SC2086
    BIN_DIR="$(swift build -c release $EXTRA --show-bin-path)"
    cp "$BIN_DIR/FluxHID" "$MACOS_DIR/FluxHID"
else
    echo "Building FluxHID (release universal: arm64 + x86_64)..."
    # shellcheck disable=SC2086
    swift build -c release --arch arm64 $EXTRA
    # shellcheck disable=SC2086
    ARM_BIN_DIR="$(swift build -c release --arch arm64 $EXTRA --show-bin-path)"
    cp "$ARM_BIN_DIR/FluxHID" "$MACOS_DIR/FluxHID.arm64"

    # shellcheck disable=SC2086
    swift build -c release --arch x86_64 $EXTRA
    # shellcheck disable=SC2086
    X86_BIN_DIR="$(swift build -c release --arch x86_64 $EXTRA --show-bin-path)"
    cp "$X86_BIN_DIR/FluxHID" "$MACOS_DIR/FluxHID.x86_64"

    lipo -create -output "$MACOS_DIR/FluxHID" "$MACOS_DIR/FluxHID.arm64" "$MACOS_DIR/FluxHID.x86_64"
    rm -f "$MACOS_DIR/FluxHID.arm64" "$MACOS_DIR/FluxHID.x86_64"
fi

chmod +x "$MACOS_DIR/FluxHID"

swift "$ROOT_DIR/scripts/generate-icon.swift" "$RESOURCES_DIR/AppIcon.icns" "$ROOT_DIR/docs/assets/fluxhid-icon.png" || true

cat > "$CONTENTS_DIR/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>FluxHID</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.fluxhid.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>FluxHID</string>
    <key>CFBundleDisplayName</key>
    <string>FluxHID</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>LSUIElement</key>
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]] && command -v security >/dev/null 2>&1; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep -E "Apple Development|Developer ID Application" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
fi

if [[ -n "$IDENTITY" ]]; then
    echo "Signing bundle with stable certificate: $IDENTITY"
    codesign --force --deep --options runtime --sign "$IDENTITY" "$APP_DIR"
else
    echo "No local Apple Development certificate found; signing ad-hoc (--sign -)..."
    codesign --force --deep --sign - "$APP_DIR"
fi

codesign --verify --deep --strict "$APP_DIR"

echo "Binary architectures:"
lipo -info "$MACOS_DIR/FluxHID" || true

echo "Done! App bundle created at: $APP_DIR"
