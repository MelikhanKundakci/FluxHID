#!/usr/bin/env bash
# Copyright (c) 2026 Melikhan Kundakci
# SPDX-License-Identifier: MPL-2.0
#
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Regenerate Casks/fluxhid.rb in a homebrew-tap checkout from a release ZIP.
#
# Usage:
#   scripts/homebrew/update-cask.sh VERSION SHA256 TAP_CHECKOUT_DIR
#   scripts/homebrew/update-cask.sh 1.0.3 "$(cat FluxHID-1.0.3-macOS-Universal.zip.sha256 | awk '{print $1}')" /path/to/homebrew-tap
#
# The new Cask is written to TAP_CHECKOUT_DIR/Casks/fluxhid.rb. It is NOT
# committed or pushed here — the caller (release.yml) decides that.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEMPLATE="$ROOT_DIR/scripts/homebrew/fluxhid.rb.tmpl"

VERSION="${1:?usage: update-cask.sh VERSION SHA256 TAP_CHECKOUT_DIR}"
SHA256="${2:?usage: update-cask.sh VERSION SHA256 TAP_CHECKOUT_DIR}"
TAP_DIR="${3:?usage: update-cask.sh VERSION SHA256 TAP_CHECKOUT_DIR}"

VERSION="${VERSION#v}"
if [[ ! -f "$TEMPLATE" ]]; then
    echo "Error: template not found: $TEMPLATE" >&2
    exit 1
fi
if [[ ! -d "$TAP_DIR/Casks" ]]; then
    echo "Error: tap checkout missing Casks/ dir: $TAP_DIR" >&2
    exit 1
fi
if [[ ! "$SHA256" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Error: SHA256 must be 64 hex chars, got: $SHA256" >&2
    exit 1
fi

# Portable in-place substitution without GNU/BSD sed differences.
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
sed -e "s/__VERSION__/${VERSION}/g" -e "s/__SHA256__/${SHA256}/g" "$TEMPLATE" > "$TMP"
if grep -q '__VERSION__\|__SHA256__' "$TMP"; then
    echo "Error: unsubstituted placeholders remain" >&2
    exit 1
fi
cp "$TMP" "$TAP_DIR/Casks/fluxhid.rb"
echo "Updated $TAP_DIR/Casks/fluxhid.rb -> version ${VERSION}"
