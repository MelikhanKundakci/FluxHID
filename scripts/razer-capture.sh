#!/usr/bin/env bash
# Copyright (c) 2026 Melikhan Kundakci
# SPDX-License-Identifier: MPL-2.0
#
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Collect Razer device information for a support/testing issue.
# Read-only: no vendor writes, no device state changes.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

OUT="razer-capture-$(date +%Y%m%d-%H%M%S).txt"
{
  echo "# FluxHID Razer capture"
  echo "Date: $(date)"
  echo "macOS: $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  echo
  echo "## fluxhid-probe"
  swift run fluxhid-probe 2>&1 || true
  echo
  echo "## hidutil list"
  hidutil list 2>&1 || true
  echo
  echo "## system_profiler USB"
  system_profiler SPUSBDataType 2>/dev/null | awk 'BEGIN{RS="\n\n"} /Razer|0x1532/ {print $0 "\n"}' || true
  echo
  echo "## ioreg HID (Razer VID 0x1532)"
  ioreg -r -c IOHIDDevice -l 2>/dev/null | awk 'BEGIN{RS="\n\n"} /0x1532|"Razer"/ {print $0 "\n"}' || true
  echo
  echo "## IOHID report descriptors (vendor pages)"
  ioreg -r -c IOHIDDevice -l 2>/dev/null | awk 'BEGIN{RS="\n\n"} /0x1532|"Razer"/ {print $0 "\n"}' | grep -iE "ReportDescriptor|UsagePage|PrimaryUsage|MaxOutputReportSize|ReportID" || true
} > "$OUT"

echo "Wrote $OUT"
echo "Attach it to a Razer Testing issue:"
echo "https://github.com/MelikhanKundakci/FluxHID/issues/new?template=razer_testing.yml"
