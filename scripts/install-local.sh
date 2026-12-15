#!/usr/bin/env bash
# Copyright (c) 2026 Melikhan Kundakci
# SPDX-License-Identifier: MPL-2.0
#
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Build FluxHID locally and install it into /Applications, replacing any
# running copy. Signed with the local "Apple Development" identity when
# available, so macOS Accessibility (TCC) grants survive rebuilds.
#
# Usage:
#   ./scripts/install-local.sh            # build + install + launch
#   ./scripts/install-local.sh --test     # run unit tests first
#   ./scripts/install-local.sh --no-open  # build + install only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

RUN_TESTS=0
OPEN_APP=1
for arg in "$@"; do
    case "$arg" in
        --test) RUN_TESTS=1 ;;
        --no-open) OPEN_APP=0 ;;
        *) echo "Unknown argument: $arg" >&2; exit 2 ;;
    esac
done

if [[ "$RUN_TESTS" == "1" ]]; then
    echo "▶ Running unit tests…"
    swift test
fi

echo "▶ Building FluxHID (release, native architecture)…"
./scripts/build-app.sh --native-only

APP_SRC="$ROOT_DIR/dist/FluxHID.app"
APP_DST="/Applications/FluxHID.app"
[[ -d "$APP_SRC" ]] || { echo "Error: $APP_SRC missing" >&2; exit 1; }

echo "▶ Stopping running FluxHID…"
osascript -e 'tell application "FluxHID" to quit' >/dev/null 2>&1 || true
# Give the app time to restore hardware mode while its event tap is still
# active (mode switches can emit phantom button reports).
for _ in $(seq 1 40); do
    pgrep -x FluxHID >/dev/null 2>&1 || break
    sleep 0.1
done
pkill -x FluxHID >/dev/null 2>&1 || true
# Wait until the old instance is really gone; otherwise `open` just
# activates the dying process and the new build never starts (menu bar
# icon without target, "restart needed" symptom).
for _ in $(seq 1 50); do
    pgrep -x FluxHID >/dev/null 2>&1 || break
    sleep 0.1
done

echo "▶ Installing to ${APP_DST}…"
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"

echo "▶ Signature:"
codesign -dv "$APP_DST" 2>&1 | grep -E "Identifier|Authority|Signature" || true

if [[ "$OPEN_APP" == "1" ]]; then
    echo "▶ Launching…"
    # LaunchServices occasionally returns -600 right after the old process
    # died; retry briefly.
    for _ in 1 2 3 4 5; do
        if open "$APP_DST" 2>/dev/null; then break; fi
        sleep 0.4
    done
fi

echo "Done. Local build installed (signed identity keeps Accessibility grants)."
