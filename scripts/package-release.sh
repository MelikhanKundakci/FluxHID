#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="${1:-1.0.0}"
APP_DIR="$ROOT_DIR/dist/FluxHID.app"
ZIP_NAME="FluxHID-${VERSION}-macOS-Universal.zip"
ZIP_PATH="$ROOT_DIR/dist/$ZIP_NAME"

if [[ ! -d "$APP_DIR" ]]; then
    echo "Error: $APP_DIR not found. Run ./scripts/build-app.sh first." >&2
    exit 1
fi

rm -f "$ZIP_PATH" "${ZIP_PATH}.sha256"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
(cd "$ROOT_DIR/dist" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")

echo "Created release archive:"
ls -lh "$ZIP_PATH" "${ZIP_PATH}.sha256"
cat "${ZIP_PATH}.sha256"
