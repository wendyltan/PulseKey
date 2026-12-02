# PulseKey — Project Instructions

**READ FIRST:** `/Volumes/ExtSSD/AGENTS.md` (canonical cross-project working agreement) and `docs/protocol.md` (shared USB-CDC protocol between ESP32-S3 firmware and macOS app).

## Hard Non-Negotiable Boundaries
1. **Zero ToS / Account-Ban Risk:** NEVER implement local reverse proxies, MITM HTTPS interception, API token sniffing, binary patching of third-party AI clients, or undocumented API scraping. Only use OS-level process/window inspection (`NSRunningApplication` / `ps` / `Accessibility`) and opt-in local shell/CLI gates (`pulsekey-gate`).
2. **Opt-In by Default:** On first launch, the managed agent list MUST be empty (`[]`). Never auto-enroll or auto-freeze arbitrary processes. Never hardcode proprietary remote tools (e.g., RDC) into core logic; provide a generic system-protected exclusion list + user-editable exclusion list instead.
3. **Safe Soft-Freeze & Seamless Resume:** Physical unplug freeze MUST use `SIGSTOP` / `SIGCONT` (never `SIGKILL`) strictly on explicitly enrolled non-excluded process groups, with Touch ID / password emergency unfreeze fallback in the app.
4. **Shared Tools Discipline:** Reuse `/Volumes/ExtSSD/Tools/分类/hardware/esp-idf-v5.5.5` and `/Volumes/ExtSSD/Tools/分类/hardware/espressif-idf54` (`idf5.5_py3.12_env`). Never download duplicate SDKs into the repo.
5. **UI Restraint:** Follow macOS native SwiftUI conventions and avoid redundant secondary labels; let layout, hierarchy, spacing, and live visual signals communicate state.

## Key Paths
- `docs/protocol.md`: Canonical USB-CDC NDJSON protocol contract.
- `firmware/`: ESP-IDF v5.5.5 project for Waveshare ESP32-S3-LCD-1.47 (USB-A, non-touch, ST7789 172x320, RGB GPIO38, BOOT GPIO0).
- `macos/`: SwiftPM / SwiftUI native macOS menu-bar app (`PulseKey`) + `pulsekey-gate` CLI.
