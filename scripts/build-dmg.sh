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

if [[ ! -d "$APP_DIR" ]]; then
    echo "Error: $APP_DIR not found. Run ./scripts/build-app.sh first." >&2
    exit 1
fi

DEFAULT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")"
VERSION="${1:-$DEFAULT_VERSION}"
DMG_NAME="FluxHID-${VERSION}-macOS-Universal.dmg"
DMG_PATH="$ROOT_DIR/dist/$DMG_NAME"
STAGING_DIR="$ROOT_DIR/dist/dmg-staging"

rm -rf "$STAGING_DIR" "$DMG_PATH" "${DMG_PATH}.sha256"
mkdir -p "$STAGING_DIR"

cp -R "$APP_DIR" "$STAGING_DIR/FluxHID.app"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create \
    -volname "FluxHID" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

rm -rf "$STAGING_DIR"
(cd "$ROOT_DIR/dist" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")

echo "Created DMG installer:"
ls -lh "$DMG_PATH" "${DMG_PATH}.sha256"
cat "${DMG_PATH}.sha256"
