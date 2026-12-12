#!/usr/bin/env bash
# Copyright (c) 2026 Melikhan Kundakci
# SPDX-License-Identifier: MPL-2.0
#
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail

echo "=================================================="
echo " Corsair iCUE Cleaner / Uninstaller for macOS"
echo "=================================================="
echo ""
echo "This script stops Corsair iCUE (including root services) and removes:"
echo "  - /Applications/Corsair iCUE5 Software (if present)"
echo "  - /Applications/Corsair (if present)"
echo "  - LaunchAgents & LaunchDaemons for com.corsair.*"
echo "  - Optional: ~/Library/Application Support/Corsair & Caches"
echo ""
read -r -p "Continue? (y/N): " confirm
if [[ ! "$confirm" =~ ^[jJyY]$ ]]; then
    echo "Aborted."
    exit 0
fi

echo "-> Stopping user and root iCUE processes..."
pkill -f "iCUE" 2>/dev/null || true
sudo pkill -f "iCUEUpdateService|iCUE|CueLLAccessService" 2>/dev/null || true
sleep 1

echo "-> Unloading LaunchAgents..."
for plist in ~/Library/LaunchAgents/*corsair*.plist ~/Library/LaunchAgents/*Corsair*.plist; do
    if [[ -e "$plist" ]]; then
        launchctl unload "$plist" 2>/dev/null || true
        rm -f "$plist"
        echo "   Removed: $plist"
    fi
done

echo "-> Removing app bundles & LaunchDaemons (sudo)..."
for app_path in "/Applications/Corsair iCUE5 Software" "/Applications/Corsair" "/Applications/iCUE.app"; do
    if [[ -e "$app_path" ]]; then
        rm -rf "$app_path" 2>/dev/null || sudo rm -rf "$app_path"
        echo "   Removed: $app_path"
    fi
done

for daemon_plist in /Library/LaunchAgents/*corsair*.plist /Library/LaunchDaemons/*corsair*.plist /Library/LaunchAgents/*Corsair*.plist /Library/LaunchDaemons/*Corsair*.plist; do
    if [[ -e "$daemon_plist" ]]; then
        sudo launchctl unload "$daemon_plist" 2>/dev/null || true
        sudo rm -f "$daemon_plist"
        echo "   Removed: $daemon_plist"
    fi
done

echo ""
read -r -p "Also delete iCUE config data & caches under ~/Library? (y/N): " clean_data
if [[ "$clean_data" =~ ^[jJyY]$ ]]; then
    rm -rf "$HOME/Library/Application Support/Corsair"
    rm -rf "$HOME/Library/Caches/Corsair"
    rm -rf "$HOME/Library/Saved Application State/com.corsair."*
    rm -f "$HOME/Library/Preferences/com.corsair."*
    echo "   User data removed."
fi

echo ""
echo "Done! Launch FluxHID.app now."
