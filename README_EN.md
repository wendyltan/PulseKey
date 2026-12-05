<div align="center">

<img src="docs/assets/pulsekey-icon.png" alt="PulseKey TVA Console Icon" width="128" />

# PULSEKEY · `UNIT PK-01`

**Give your AI agents a real heartbeat—and a physical kill switch. A TVA-styled macOS oscilloscope + ESP32-S3 USB dongle with 60fps phosphor ECG, one-tap focus jump, and hold-to-approve safety gate.**

[简体中文](README.md) &nbsp;|&nbsp; **English**

<p>
  <a href="#5-minute-quick-start"><img src="docs/assets/badge-macos.svg" alt="macOS 14+ · Swift 6" height="24" /></a>
  <a href="#what-the-esp32-s3-dongle-does"><img src="docs/assets/badge-esp32.svg" alt="ESP32-S3 ST7789 320x172 60FPS" height="24" /></a>
  <a href="docs/protocol.md"><img src="docs/assets/badge-protocol.svg" alt="USB-CDC NDJSON v1" height="24" /></a>
  <a href="#security--zero-tos-risk-principles"><img src="docs/assets/badge-local.svg" alt="Privacy · Zero-Proxy" height="24" /></a>
</p>

*No proxies. No MITM. No API tampering. Pure OS-level telemetry and physical hardware interlock.*

</div>

---

## Instrument Overview

**PulseKey (`UNIT PK-01`)** pairs a native macOS menu-bar oscilloscope console with a thumb-sized **Waveshare ESP32-S3-LCD-1.47 (USB-A)** hardware dongle. Inspired by mid-century analog test benches and TVA Bakelite instrumentation, it turns background AI agent sessions (`T3 Code`, `Antigravity`, `ChatGPT / Codex Desktop`, standalone `Codex CLI`, or any enrolled CLI/app) into tangible visual, audible, and physical feedback right on your desk.

<div align="center">
  <img src="docs/assets/mac-console-showcase.png" alt="PulseKey macOS Console — LIVE and DEVICE decks" width="920" />
  <br />
  <sub><b>macOS Console (2× Retina)</b> — Left: <code>LIVE</code> multi-lane phosphor ECG &amp; live tool operations · Right: <code>DEVICE</code> rotary brightness knob, mechanical slide switches (<code>ON</code>/<code>OFF</code> track legends), and serial port deck.</sub>
</div>

<br />

<div align="center">
  <img src="docs/assets/esp32-showcase.png" alt="ESP32-S3 Native 320x172 Framebuffer Renders" width="920" />
  <br />
  <sub><b>ESP32-S3 Firmware Native Framebuffer (320×172 RGB565, rendered directly from <code>firmware/main/ui_renderer.c</code>)</b> — Multi-Lane Live ECG (<code>HYD-H + SOL-H</code>) · High-Risk Gate Red Alert (<code>HOLD BOOT</code>) · Retro CRT Boot Welcome Screen.</sub>
</div>

---

## System Architecture

PulseKey runs a strictly local, bidirectional control loop between macOS OS-level telemetry and the ESP32-S3 hardware dongle—zero cloud relays, zero HTTPS proxies.

```mermaid
flowchart LR
    subgraph Host["macOS Host (PulseKeyApp · MenuBarExtra + Floating NSPanel)"]
        A["Enrolled AI Agents\n(T3 Code / Antigravity / ChatGPT · Codex / CLI)"] -->|OS Process Tree CPU\n& Read-Only Local SQLite/JSONL| R["ProcessRadar &\nECG Telemetry Engine"]
        GCLI["pulsekey-gate CLI\n(Opt-in Command Wrapper)"] -->|Unix Domain Socket\ngate.sock| G["High-Risk Rule Engine &\nGate Bridge"]
        R --> C["PulseKeyCoordinator\n(Focus Jump · Soft-Freeze · Audio)"]
        G --> C
        C -.->|"SIGSTOP / SIGCONT\n(Unplug / Replug)"| A
        C -.->|"NSRunningApplication\nActivate Window"| A
    end

    subgraph Dongle["Waveshare ESP32-S3-LCD-1.47 (USB-A)"]
        CDC["USB-Serial/JTAG CDC\nUTF-8 NDJSON v1"]
        LCD["ST7789 320×172 LCD\n60 fps SPI DMA Phosphor ECG"]
        LED["WS2812 RGB LED\n(GPIO 38 · R-Peak Sync)"]
        BTN["Physical BOOT Button\n(GPIO 0 · Short / Long Press)"]
        CDC --> LCD
        CDC --> LED
        BTN --> CDC
    end

    C <-->|"/dev/cu.usbmodem*\n10–20 Hz pulse / gate / cfg / btn / hello"| CDC
```

* **Telemetry Upstream (Host → Device)**: `ProcessRadar` aggregates descendant process-tree CPU (`ppid → pid`) for explicitly enrolled agents and combines read-only local SQLite/JSONL metadata for `T3 Code`, `Antigravity`, `ChatGPT (Codex Desktop)`, and standalone `Codex CLI` (`codex exec`) (steady `RUNNING` heartbeats during cloud inference, per-lane model labels and live tool-call streams in `LIVE`, with seamless CPU fallback), streaming `pulse` NDJSON frames with synchronized `ecg_ms` clock, compact multi-lane ticker, and up to 3 parallel lanes over native USB-CDC.
* **Physical Control Downstream (Device → Host)**: Short-pressing `BOOT` emits `btn` (`focus`) to raise the highest-priority agent window; long-pressing during an active `gate` emits `gate_resp` (`approve`) to unblock `pulsekey-gate`.
* **Hardware Presence Interlock**: Discovers dongles via IOKit VID/PID (`303A:1001`) with handshake timeout fallback; unplugging triggers immediate EOF on the CDC descriptor, sending `SIGSTOP` only to enrolled non-protected process groups, and re-plugging (even on a different USB port) verifies the bound hardware MAC via `hello` before issuing `SIGCONT`.

---

## What the ESP32-S3 Dongle Does

Even when your Mac menu-bar popover is closed, the physical dongle on your desk acts as an always-on instrument and hardware key:

| Physical Interaction | What Happens |
| :--- | :--- |
| **Watch the 60 fps Screen** | Displays up to **3 color-coded phosphor ECG traces** (`HYD-H`, `SOL-H`, etc.) with live BPM readout, 6-channel status dots, and a custom retro CRT boot welcome screen persisted in NVS. |
| **Glance at the RGB LED** | Onboard WS2812 (`GPIO 38`) pulses in exact sync with the latest R-peak wave color, or flashes rapid crimson during a High-Risk Gate alert. |
| **Short-Press `BOOT` Button** | **One-Tap Focus Jump** — instantly brings the highest-priority agent window to the front (`waiting > error > running > idle > frozen`). |
| **Hold `BOOT` Button (0.5–2.5 s)** | **Hardware High-Risk Sign-Off** — approves a destructive command intercepted by `pulsekey-gate` (progress bar fills on screen; release early to abort). |
| **Unplug / Re-Plug USB Dongle** | **Physical Soft-Freeze Key** — unplugging freezes enrolled agents (`SIGSTOP`) when stepping away; plugging the same MAC-verified dongle back in resumes them seamlessly (`SIGCONT`). |

---

## 5-Minute Quick Start

> **No ESP32-S3 board yet?** You can still build and run `PulseKeyApp` on macOS right away to use the TVA menu-bar oscilloscope, default-pinned floating monitor (`FLOAT`), 180 ms ICU-reference heartbeat beep (880 Hz + odd harmonics), and local `pulsekey-gate` confirmation flow. Plug in a flashed Waveshare ESP32-S3-LCD-1.47 anytime later—auto-discovery connects immediately.

### Step 1 · Build & Launch on macOS

Requires **macOS 14 (Sonoma)+** and **Xcode / Swift 6.0+**.

```bash
# 1. Run the full Swift unit & integration test suite
swift test --package-path macos

# 2. Compile Release binaries (PulseKeyApp + pulsekey-gate)
swift build -c release --package-path macos

# 3. Bundle & ad-hoc sign /Applications/PulseKey.app (embeds TVA icon & CLI)
./scripts/package_app.sh

# 4. Launch PulseKey
open -a /Applications/PulseKey.app
```

### Step 2 · Flash the ESP32-S3 Dongle *(Optional Hardware)*

For **Waveshare ESP32-S3-LCD-1.47 (USB-A, non-touch)** with **ESP-IDF** configured:

```bash
# Run host-side C11 firmware logic & protocol vector tests
./firmware/tests/run_tests.sh

# Build & flash firmware
./firmware/build.sh
idf.py -C firmware -p /dev/cu.usbmodem* flash
```

### Step 3 · First-Launch Setup (3 Clicks)

1. **Enroll Your Agents (`AGENTS` tab)**: PulseKey is **opt-in by default** (empty list on first launch). Click **`+`** to pick running AI tools (`T3 Code`, `Antigravity`, `ChatGPT / Codex Desktop`, `Codex CLI`, etc.)—nothing is monitored or frozen unless enrolled.
2. **Verify Hardware & Self-Test (`DEVICE` tab)**: Confirm `/dev/cu.usbmodem*` shows **`ONLINE`** (emerald pilot lamp). Dial brightness with the 72 pt rotary knob, flip the mechanical `RGB LED` / `BEEP` switches, and click **`TEST DUAL`** or **`TEST GATE`** to verify live multi-lane ECG and crimson gate alerts.
3. **Wrap High-Risk Commands (`pulsekey-gate`)**: Prefix sensitive agent or shell commands with the bundled CLI:

```bash
# Direct command wrapper
/Applications/PulseKey.app/Contents/MacOS/pulsekey-gate \
  --agent "Codex CLI" -- git push --force origin main

# Shell command wrapper (zero-damage dry run)
/Applications/PulseKey.app/Contents/MacOS/pulsekey-gate \
  --agent "Codex CLI" -c "echo 'rm -rf ./demo'"
```

Safe commands pass through with zero friction; high-risk matches trigger the crimson Gate overlay (`168 BPM`). Hold `BOOT` to approve, or deny/timeout to abort with exit code `77`. If `PulseKeyApp` is offline while Gate Guard is enabled, matching high-risk commands **fail closed**.

---

## Console Decks & Telemetry Mapping

<div align="center">
  <img src="docs/assets/mac-agents-guard-showcase.png" alt="PulseKey macOS Console — AGENTS and GUARD decks" width="920" />
  <br />
  <sub>Left: <code>AGENTS</code> opt-in patchbay with high-saturation industrial pilot lamps (emerald / amber / crimson / muted) &amp; CPU bars · Right: <code>GUARD</code> hardware interlocks, high-risk gate rules, and system-protected exclusions.</sub>
</div>

### Heartbeat Rate Mapping

`BPM = stateBaseline + min(⌊CPU% × 0.65⌋, 55)` (plus `-7 / -14 BPM` lane offsets for parallel traces):

| State | Baseline BPM | Signal Lamp | Trigger Condition |
| :--- | :---: | :---: | :--- |
| `FROZEN` | `45 BPM` | Amber (`#FFBE0B`) | Dongle unplugged while Soft-Freeze is armed |
| `IDLE` | `58 BPM` | Muted (`#5B4E40`) | Enrolled agents idle / standby |
| `WAITING` | `84 BPM` | Amber (`#FFBE0B`) | Agent awaiting user input or confirmation |
| `RUNNING` | `118 BPM` (+ up to `+55`) | Emerald (`#22D968`) | Active process tree / running T3, Antigravity, or Codex thread |
| `ERROR` | `152 BPM` | Crimson (`#FF2E3B`) | Agent error state |
| `GATE` | `168 BPM` | Crimson (`#FF2E3B`) | High-risk command held pending physical `BOOT` sign-off |

---

## Hardware Pinout & Protocol

| Peripheral | Pin / Spec (Waveshare ESP32-S3-LCD-1.47 USB-A) |
| :--- | :--- |
| **ST7789 LCD** | `172 × 320` physical → `320 × 172` logical landscape (`Y_GAP = 34`, 40 MHz SPI2 DMA)<br>`MOSI = GPIO 45` · `SCLK = GPIO 40` · `CS = GPIO 42` · `DC = GPIO 41` · `RST = GPIO 39` · `BL = GPIO 48` |
| **WS2812 RGB LED** | `GPIO 38` (RMT 10 MHz, synced to latest R-peak or crimson gate alert) |
| **Physical Button (`BOOT`)** | `GPIO 0` (active LOW, internal pull-up, 25 ms debounce) |
| **Host Link** | Native ESP32-S3 USB-Serial/JTAG CDC (`/dev/cu.usbmodem*`, UTF-8 NDJSON, ≤ 512 B/line) |

Full wire specification: **[`docs/protocol.md`](docs/protocol.md)**.

---

## Security & Zero-ToS-Risk Principles

* **Opt-In by Default**: First-launch enrolled agent list is strictly empty `[]`.
* **No Network Interception**: Zero local reverse proxies, zero TLS/MITM certificates, zero API payload inspection or tampering.
* **Hard System Protection**: macOS core daemons, WindowServer, Finder, Terminal, and user-defined exclusions are strictly shielded from `SIGSTOP`—if an enrolled process shares a PGID with any protected process, the entire PGID is skipped.
* **Low-Overhead Native UI**: Pure SwiftUI + AppKit (`MenuBarExtra` + detachable `NSPanel`) unloads `TimelineView` and halts read-only SQLite/JSONL tool-stream polling whenever hidden, idling at **~0.3%–2.3% CPU**.

---

## Repository Structure

```text
PulseKey/
├── macos/
│   ├── Sources/PulseKeyCore/      # Radar, ECG math, read-only metadata readers, NDJSON protocol, freeze/gate, audio
│   ├── Sources/PulseKeyApp/       # TVA SwiftUI + AppKit console, rotary knob, mechanical switches
│   ├── Sources/PulseKeyGateCLI/   # `pulsekey-gate` hardware-in-the-loop CLI wrapper
│   └── Tests/PulseKeyCoreTests/   # Core unit & integration test suite
├── firmware/
│   ├── main/                      # ESP-IDF C11 firmware (ST7789 DMA, ECG synth, RMT RGB, CDC)
│   └── tests/                     # Host C11 logic & protocol vector test suite
├── scripts/
│   └── package_app.sh             # Atomic Release bundler, TVA icon generator & ad-hoc signer
└── docs/
    ├── protocol.md                # USB-CDC NDJSON v1 protocol & pinout reference
    └── assets/                    # 2× macOS console renders & native ESP32 framebuffer captures
```
