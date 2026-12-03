<div align="center">

<img src="docs/assets/pulsekey-icon.png" alt="PulseKey TVA Console Icon" width="128" />

# PULSEKEY · `UNIT PK-01`

**A retro-industrial physical pulse monitor, one-tap focus switcher, and hardware safety key for AI coding agents on macOS + ESP32-S3.**

**English** &nbsp;|&nbsp; [简体中文](README_ZH.md)

`macOS 14+ · Swift 6` &nbsp;·&nbsp; `ESP32-S3 · ST7789 320×172 @ 60fps` &nbsp;·&nbsp; `USB-CDC NDJSON v1` &nbsp;·&nbsp; `54/54 Swift Tests Passing`

*No proxies. No MITM. No API tampering. Pure OS-level telemetry and physical hardware interlock.*

</div>

---

## Instrument Overview

**PulseKey (`UNIT PK-01`)** pairs a native macOS menu-bar oscilloscope console with a thumb-sized **Waveshare ESP32-S3-LCD-1.47 (USB-A)** hardware dongle. Inspired by mid-century analog test benches and TVA Bakelite instrumentation, it turns background AI agent sessions (`T3 Code`, `Codex CLI`, `Antigravity`, or any enrolled CLI/app) into tangible visual, audible, and physical feedback right on your desk.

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

## What the ESP32-S3 Hardware Does

The USB-A dongle acts as a **zero-distraction physical instrument and hardware safety interlock** on your desk—even when your terminal or IDE is buried behind other windows:

| Physical Interaction | Hardware Feedback / Action |
| :--- | :--- |
| **Glance at the 1.47" LCD** | 60 fps phosphor ECG with up to **3 color-coded concurrent lanes**, live BPM & status ticker, plus a customizable retro CRT boot welcome screen stored in NVS. |
| **Peripheral RGB Pulse** | Onboard WS2812 LED (`GPIO 38`) flashes in sync with the latest R-peak color, or pulses rapid crimson during a high-risk gate alert. |
| **Short-Press `BOOT`** | **One-Tap Focus Jump** — brings the highest-priority agent window to the front (`waiting > error > running > idle > frozen`). |
| **Long-Press `BOOT` (500–2500 ms)** | **Hardware High-Risk Sign-Off** — approves a blocked destructive command intercepted by `pulsekey-gate` with an on-screen hold progress bar; releasing early or timing out aborts safely. |
| **Unplug / Re-Plug Dongle** | **Physical Soft-Freeze Key** — unplugging immediately pauses explicitly enrolled agent process groups (`SIGSTOP`); plugging back in verifies the bound device MAC and resumes seamlessly (`SIGCONT`). |

---

## System Architecture

PulseKey operates purely at the **OS process & local socket layer**—no local reverse proxy, no TLS interception, and no cloud relay.

```mermaid
flowchart LR
    subgraph Host["macOS Host (Swift 6 · Native AppKit/SwiftUI)"]
        Agents["Enrolled AI Agents<br/>(T3 Code / Codex CLI / Any App)"] -->|OS Process Tree CPU<br/>+ Read-Only T3 SQLite| Radar["ProcessRadar &<br/>RadarTelemetry"]
        CLI["pulsekey-gate CLI"] <-->|Unix Socket<br/>gate.sock| Coord["PulseKeyCoordinator<br/>(Freeze / Focus / Gate / Audio)"]
        Radar --> Coord
        Coord -->|SIGSTOP / SIGCONT<br/>& Window Focus| Agents
        Coord <--> UI["TVA MenuBar Console<br/>+ Floating NSPanel"]
    end

    subgraph Link["USB-Serial/JTAG CDC (NDJSON v1, ≤512B/line)"]
        TX["Host → Device: pulse (10–20Hz) · gate · cfg · ping"]
        RX["Device → Host: hello · btn (focus) · gate_resp · pong"]
    end

    subgraph Board["Waveshare ESP32-S3-LCD-1.47 (ESP-IDF C11)"]
        SM["Session SM &<br/>ECG Synth"] --> LCD["ST7789 320×172<br/>60fps SPI DMA"]
        SM --> RGB["WS2812 RGB<br/>GPIO 38 RMT"]
        BTN["BOOT Button<br/>GPIO 0"] --> SM
    end

    Coord --> TX --> SM
    SM --> RX --> Coord
```

* **Synchronized Dual-Screen ECG**: The host samples a shared monotonic clock (`ecg_ms`) and per-lane phase offsets (`phase`) so the macOS console and ESP32-S3 LCD sweep in lockstep without phase jumps when BPM changes.
* **Low-Overhead Idle Path**: Closing or hiding the popover/floating window unloads `TimelineView` and halts live SQLite detail polling—keeping host background CPU around **0.3%–2.3%**.

---

## 5-Minute Quick Start

> **No ESP32-S3 board on hand?** You can still run **PulseKey in Mac-only mode** right away—the TVA menu-bar oscilloscope, floating window, multi-lane radar, heartbeat audio, and local `pulsekey-gate` interception all work without hardware attached.

### Prerequisites
* **macOS 14 (Sonoma)+** with **Xcode / Swift 6.0+**
* *(Optional for hardware)* **Waveshare ESP32-S3-LCD-1.47 (USB-A)** + **ESP-IDF**

### Step 1 — Build & Install the macOS App

```bash
git clone https://github.com/<your-username>/PulseKey.git
cd PulseKey

# Run the 54 Swift unit & integration tests
swift test --package-path macos

# Build Release binaries (PulseKeyApp + pulsekey-gate)
swift build -c release --package-path macos

# Package & ad-hoc sign /Applications/PulseKey.app (embeds TVA icon & pulsekey-gate)
./scripts/package_app.sh

# Launch PulseKey in your menu bar
open -a /Applications/PulseKey.app
```

### Step 2 — *(Optional)* Flash the ESP32-S3 Firmware

```bash
# Run host-side C11 firmware logic & protocol vector tests
./firmware/tests/run_tests.sh

# Build & flash to Waveshare ESP32-S3-LCD-1.47 (requires ESP-IDF env)
./firmware/build.sh
idf.py -C firmware -p /dev/cu.usbmodem* flash
```

Plug the dongle into your Mac. PulseKey automatically discovers `/dev/cu.usbmodem*`, completes the `hello` handshake, and switches the top status lamp to emerald **`ONLINE`**.

### Step 3 — First-Launch Setup (Opt-In by Default)

1. **Enroll Agents (`AGENTS` deck)**: First-launch monitoring is strictly empty `[]`. Click **`+`** in the `AGENTS` tab and select the AI apps or CLIs you want to monitor (e.g., `T3 Code`, `Codex CLI`).
2. **Verify Hardware & Self-Test (`DEVICE` deck)**: Dial the `72 pt` rotary brightness knob, toggle the mechanical `RGB LED` / `BEEP` slide switches, or click **`TEST DUAL`** (8-second dual-lane ECG preview) and **`TEST GATE`** (red alert confirmation demo).
3. **Wrap High-Risk Shell Commands (`pulsekey-gate`)**:
   ```bash
   /Applications/PulseKey.app/Contents/MacOS/pulsekey-gate \
     --agent "Codex CLI" -c "echo 'demo:' && rm -rf /tmp/nonexistent-demo"
   ```
   Safe commands run immediately; high-risk commands trigger the crimson alert and wait for a physical `BOOT` hold (or local approval/denial in the Mac console).

---

## Core Capabilities & Decks

<div align="center">
  <img src="docs/assets/mac-agents-guard-showcase.png" alt="PulseKey macOS Console — AGENTS and GUARD decks" width="920" />
  <br />
  <sub>Left: <code>AGENTS</code> opt-in patchbay with high-saturation industrial pilot lamps (emerald / amber / crimson / muted) &amp; CPU bars · Right: <code>GUARD</code> hardware interlocks, high-risk gate rules, and system-protected exclusions.</sub>
</div>

### Heartbeat Rate Mapping

`BPM` is driven directly by state baseline + aggregated process-tree CPU (`ppid → pid`):

$$\text{BPM} = \text{stateBaseline} + \min\bigl(\lfloor \text{CPU\%} \times 0.65 \rfloor,\; 55\bigr)$$

| State | Baseline BPM | Signal Lamp | Trigger Condition |
| :--- | :---: | :---: | :--- |
| `FROZEN` | `45 BPM` | Amber (`#FFBE0B`) | Dongle unplugged while Soft-Freeze is armed |
| `IDLE` | `58 BPM` | Muted (`#5B4E40`) | Enrolled agents idle / standby |
| `WAITING` | `84 BPM` | Amber (`#FFBE0B`) | Agent awaiting user input or confirmation |
| `RUNNING` | `118 BPM` (+ up to `+55`) | Emerald (`#22D968`) | Active process tree / running agent thread |
| `ERROR` | `152 BPM` | Crimson (`#FF2E3B`) | Agent error state |
| `GATE` | `168 BPM` | Crimson (`#FF2E3B`) | High-risk command held pending physical `BOOT` sign-off |

---

## Hardware Pinout & Protocol Reference

Designed for the **Waveshare ESP32-S3-LCD-1.47 (USB-A, non-touch)** development board running pure C11 on **ESP-IDF** with double-buffered SPI DMA dirty-rectangle flushing at 60 fps.

| Peripheral | Pin / Spec |
| :--- | :--- |
| **ST7789 LCD** | `172 × 320` physical → `320 × 172` logical landscape (`Y_GAP = 34`, 40 MHz SPI2 DMA)<br>`MOSI = GPIO 45` · `SCLK = GPIO 40` · `CS = GPIO 42` · `DC = GPIO 41` · `RST = GPIO 39` · `BL = GPIO 48` |
| **WS2812 RGB LED** | `GPIO 38` (RMT 10 MHz, synced to latest R-peak or crimson gate alert) |
| **Physical Button (`BOOT`)** | `GPIO 0` (active LOW, internal pull-up, 25 ms debounce) |
| **Host Link** | Native ESP32-S3 USB-Serial/JTAG CDC (`/dev/cu.usbmodem*`, UTF-8 NDJSON, ≤ 512 B/line) |

Full wire specification: **[`docs/protocol.md`](docs/protocol.md)**.

---

## Security & Zero-ToS-Risk Principles

* **Opt-In by Default**: First-launch enrolled agent list is strictly empty `[]`. Nothing is monitored or frozen until you explicitly add it in the `AGENTS` deck.
* **No Network Interception**: Zero local reverse proxies, zero TLS/MITM certificates, zero API payload inspection or tampering.
* **Hard System Protection**: macOS core daemons, WindowServer, Finder, Terminal, and user-defined exclusions are strictly shielded from `SIGSTOP`—if an enrolled process shares a PGID with any protected process, the entire PGID is skipped.
* **Fail-Closed High-Risk Gate**: If `PulseKeyApp` is offline while Gate Guard is enabled, matching high-risk commands wrapped by `pulsekey-gate` are blocked automatically with exit code `77`.
* **Read-Only Metadata**: Optional T3 Code multi-lane inspection reads local SQLite metadata strictly read-only and pauses whenever the console UI is hidden.

---

## Repository Structure

```text
PulseKey/
├── macos/
│   ├── Sources/PulseKeyCore/      # Radar, ECG math, NDJSON protocol, freeze/gate engines, audio
│   ├── Sources/PulseKeyApp/       # TVA SwiftUI + AppKit console, rotary knob, mechanical switches
│   ├── Sources/PulseKeyGateCLI/   # `pulsekey-gate` hardware-in-the-loop CLI wrapper
│   └── Tests/PulseKeyCoreTests/   # 54 unit & integration tests
├── firmware/
│   ├── main/                      # ESP-IDF C11 firmware (ST7789 DMA, ECG synth, RMT RGB, CDC)
│   └── tests/                     # Host C11 logic & protocol vector test suite
├── scripts/
│   └── package_app.sh             # Atomic Release bundler, TVA icon generator & ad-hoc signer
└── docs/
    ├── protocol.md                # USB-CDC NDJSON v1 protocol & pinout reference
    └── assets/                    # 2× macOS console renders & native ESP32 framebuffer captures
```

---

## Testing & Verification

```bash
# macOS core, protocol, audio, multi-lane, gate & freeze tests (54/54)
swift test --package-path macos

# Firmware C11 logic, ECG synthesizer, state machine & protocol vectors
./firmware/tests/run_tests.sh
```
