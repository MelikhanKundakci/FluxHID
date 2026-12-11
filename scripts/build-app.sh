#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_ARCH_FLAGS=(--arch arm64 --arch x86_64)
if [[ "${1:-}" == "--native-only" ]]; then
    BUILD_ARCH_FLAGS=()
fi

echo "Building FluxHID (release ${BUILD_ARCH_FLAGS[*]:-native})..."
if [[ ${#BUILD_ARCH_FLAGS[@]} -gt 0 ]]; then
    swift build -c release "${BUILD_ARCH_FLAGS[@]}" ${SWIFT_BUILD_FLAGS:-}
    BIN_DIR="$(swift build -c release "${BUILD_ARCH_FLAGS[@]}" ${SWIFT_BUILD_FLAGS:-} --show-bin-path)"
else
    swift build -c release ${SWIFT_BUILD_FLAGS:-}
    BIN_DIR="$(swift build -c release ${SWIFT_BUILD_FLAGS:-} --show-bin-path)"
fi

APP_DIR="$ROOT_DIR/dist/FluxHID.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/FluxHID" "$MACOS_DIR/FluxHID"
chmod +x "$MACOS_DIR/FluxHID"

swift "$ROOT_DIR/scripts/generate-icon.swift" "$RESOURCES_DIR/AppIcon.icns" "$ROOT_DIR/docs/assets/fluxhid-icon.png" || true

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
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
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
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
