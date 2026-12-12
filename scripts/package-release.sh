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
ZIP_NAME="FluxHID-${VERSION}-macOS-Universal.zip"
ZIP_PATH="$ROOT_DIR/dist/$ZIP_NAME"

rm -f "$ZIP_PATH" "${ZIP_PATH}.sha256"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
(cd "$ROOT_DIR/dist" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")

echo "Created release archive:"
ls -lh "$ZIP_PATH" "${ZIP_PATH}.sha256"
cat "${ZIP_PATH}.sha256"
