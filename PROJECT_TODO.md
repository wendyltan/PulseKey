# PulseKey TODO & Milestone Ledger

## Milestone 1: Parallel MVP (Current)
- [x] Initialize `/Volumes/ExtSSD/Projects/PulseKey` git repo & shared protocol (`docs/protocol.md`)
- [ ] Track A (`feat/esp32-ecg-firmware`): ESP-IDF v5.5.5 firmware — 60fps phosphor ECG + RGB heartbeat + BOOT focus/gate hold + USB-CDC protocol + compile check
- [ ] Track B (`feat/macos-pulsekey-app`): Native SwiftUI menu-bar app + opt-in process radar + `pulsekey-gate` CLI + `SIGSTOP`/`SIGCONT` soft-freeze + focus jump + USB serial + unit tests
- [ ] Cross-review (Track A <-> Track B read-only review via `hydrogen high`)
- [ ] Final review & report to user (before flashing live board or merging to `main`)
