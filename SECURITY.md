# Security Policy

## Reporting a Vulnerability

If you discover a security issue in FluxHID (for example around HID packet parsing, AppleScript admin invocation, or Accessibility event handling), please open a private security advisory on GitHub or contact the maintainers before public disclosure.

## Scope & Privileges

- **Standard User Privileges:** FluxHID runs as a standard unprivileged macOS user app. Direct HID communication (`0xFF42`) uses `IOHIDManager` with non-seizing `kIOHIDOptionsTypeNone`.
- **Accessibility Permission:** Used strictly locally for key anti-chatter debouncing, custom remaps, mouse scroll inversion, button bindings, and macro playback via `CGEventTap`. No keystrokes or telemetry leave your machine.
- **Administrator Prompt:** Only triggered manually when the user explicitly requests stopping root-owned background vendor services (e.g., `iCUEUpdateService`) via macOS Authorization Services.
