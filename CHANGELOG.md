# Changelog

## v1.0.0 (2026-12-11)

- Rebranded from early prototype to **FluxHID** (`dev.fluxhid.app`), trademark-clean and ready for public release.
- **Universal macOS Binary:** Native `arm64` (Apple Silicon) + `x86_64` (Intel) with generated `AppIcon.icns`.
- **Stable Code Signing:** Auto-detects Apple Development signing identity so macOS Accessibility permissions persist across rebuilds.
- **Full Bragi RGB Lighting Engine:** Planar (`0x01`) and Alternate Interleaved (`0x22`) RGB with Hardware/Onboard mode, Solid Color, Rainbow Wave, Breathing, Color Cycle, Battery Indicator, Off, Brightness, Speed, and Sync All Devices.
- **5 Editable DPI Stages & Sniper DPI:** Independent X/Y DPI sliders, stage color tags, polling rate (`125–2000 Hz`), angle snapping, linear mouse tracking, mouse-only reverse scroll, and button remapping.
- **Keyboard Anti-Chatter, Remapper & Macro Studio:** Debounce filter (`0–120 ms` + per-key overrides), arbitrary key-to-key remapping, `Cmd ↔ Opt` swap, `Caps Lock → Esc`, and async macro playback.
- **Profiles & Auto-Switching:** Named profiles (*Default*, *Gaming*, *Work*), per-app bundle auto-switching, JSON import/export.
- **3-Tier iCUE Conflict & Root Service Handling:** Safely stops user processes and root-owned services via admin prompt without touching FluxHID itself, plus 2.4 GHz USB hub co-location diagnostics.
- **Multilingual UI:** English default with automatic system language detection (English & German) and instant manual switcher.
