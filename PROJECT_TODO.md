# PulseKey TODO & Milestone Ledger

## Milestone 1: Parallel MVP (Current)
- [x] Initialize `/Volumes/ExtSSD/Projects/PulseKey` git repo & shared protocol (`docs/protocol.md`)
- [ ] Track A (`feat/esp32-ecg-firmware`): ESP-IDF v5.5.5 firmware — 60fps phosphor ECG + RGB heartbeat + BOOT focus/gate hold + USB-CDC protocol + compile check
- [ ] Track B (`feat/macos-pulsekey-app`): Native SwiftUI menu-bar app + opt-in process radar + `pulsekey-gate` CLI + `SIGSTOP`/`SIGCONT` soft-freeze + focus jump + USB serial + unit tests
  - [ ] Idle CPU (`perf/macos-low-cpu`): Native process sampling and UI/serial throttling verified locally. Host CPU and physical USB/UI acceptance are pending final review.
  - [ ] Multi-Lane ECG (`feat/multi-lane-ecg`): Swift and firmware tests/builds pass. Isolated idle Core averaged 0.29% offline and 0.59% over a simulated USB serial connection, with no steady-state UI snapshots. The CRT now shows per-channel model names, and the v1 ticker summarizes concurrent lanes within its 28-byte limit. Live T3 concurrency and paired ESP32/Mac visual and RGB acceptance are pending.
- [ ] Cross-review (Track A <-> Track B read-only review via `hydrogen high`)
- [ ] Final review & report to user (before flashing live board or merging to `main`)
