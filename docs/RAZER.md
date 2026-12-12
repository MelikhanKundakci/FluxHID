# Razer support: status and how to help test

**Status: not implemented and not verified.** FluxHID's universal input engine
(anti-chatter, remaps, macros, navigation, scroll fixes) works with any Razer
mouse or keyboard, but vendor-level control (DPI, polling rate, lighting,
battery, profiles) is **not claimed** and is hidden for Razer devices.

We do not ship blind vendor code. This document describes what is needed to
implement Razer support with real hardware, without copying third-party code.

## Why there is no Razer driver yet

- No Razer hardware is available to the maintainer for live verification.
- Razer devices use vendor HID reports; writing guessed values can leave a
  device in a bad state.
- Untested "support" in the UI would be misleading.

## What we need from testers

Open a **Razer Testing** issue (`.github/ISSUE_TEMPLATE/razer_testing.yml`) with:

1. Exact model and VID/PID (the dump includes both).
2. Connection type: USB cable, 2.4 GHz dongle, or Bluetooth.
3. macOS version and whether Synapse/Razer software is installed/running.
4. A FluxHID device dump and the capture bundle from the script below.
5. Willingness to run a test build and report what changes.

### Capture bundle

Run from the repository root:

```bash
./scripts/razer-capture.sh
```

It writes `razer-capture-<timestamp>.txt` with:

- `swift run fluxhid-probe` device dump
- `ioreg` HID device tree for Razer (`0x1532`)
- `system_profiler SPUSBDataType` entries
- `hidutil list` output
- HID report descriptor hex for the vendor interfaces (when readable)

Attach the file to the issue. Remove serial numbers if you prefer.

### Optional: protocol captures

For lighting/DPI writes, a USB capture of the official software performing one
action is the most useful artifact (e.g. one DPI change, one brightness step).
Please describe exactly which action was performed and at what timestamp.
macOS cannot run USBPcap; captures from a Windows/Linux machine with the same
device are acceptable.

## Implementation plan (clean-room)

1. **Identification only:** enumerate Razer VID `0x1532`, list interfaces,
   usage pages and report sizes; expose the dump in Diagnostics.
2. **Read-only telemetry:** battery, DPI and firmware if they can be read
   without changing device state. Fixture/replay tests from captures.
3. **Capability gating:** only show controls for features the device reports
   or that were verified on that exact model.
4. **Writes:** DPI/lighting/polling, one feature at a time, with read-back
   verification and a restore path. Test matrix per model × connection.
5. **Claim support** in the README only after a tester confirms the matrix.

Reference material (read for behavior, no code copied):

- OpenRazer protocol documentation and device list
- libratbag device/protocol notes
- Public USB/HID captures contributed by testers

## Test matrix template

| Model | VID:PID | USB | Dongle | Bluetooth | Battery | DPI | Lighting | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| _(your device)_ | | ☐ | ☐ | ☐ | ☐ | ☐ | ☐ | |

Until a row is verified, Razer remains listed as **not verified** in the README.
