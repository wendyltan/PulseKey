# PulseKey USB-CDC Protocol (v1)

Transport: Native ESP32-S3 USB Serial/JTAG CDC (`/dev/cu.usbmodem*`), UTF-8 **NDJSON** (one JSON object per `\n`-terminated line, max 512 bytes including the newline). Unknown fields MUST be ignored for forward compatibility.

## 1. Host -> Device (macOS App -> ESP32-S3)

### 1.1 `pulse` (10-20 Hz telemetry / ECG drive)
```json
{"t":"pulse","v":1,"agent":"Codex","state":"running","bpm":112,"amp":0.85,"color":"#10B981","dots":[2,1,0,0,0,0],"msg":"RUN: swift test"}
```
- `agent` (string, max 16 chars): Active/dominant agent label for top-left header.
- `state` (enum): `"idle"` | `"running"` | `"waiting"` | `"error"` | `"frozen"`.
- `bpm` (int, 45..180): ECG sweep/heartbeat rate.
- `amp` (float, 0.1..1.0): QRS peak amplitude multiplier.
- `color` (string, `#RRGGBB`): Primary phosphor ECG & RGB LED color.
- `dots` (array of up to 6 ints): Parallel harness status dots (`0=off`, `1=idle`, `2=running`, `3=waiting`, `4=error`).
- `msg` (string, max 28 ASCII chars): Bottom status ticker line.

The v1 extension adds optional `lanes`, `ecg_ms`, and `phase`. The original top-level fields still describe the dominant agent and drive older v1 displays.

```json
{"t":"pulse","v":1,"agent":"T3 Code","state":"running","bpm":118,"amp":0.88,"color":"#00E5FF","dots":[2,0,0,0,0,0],"msg":"RUN: HYD-H + SOL-H","lanes":[{"tag":"HYD-H","color":"#00E5FF","bpm":118,"amp":0.88,"state":"running"},{"tag":"SOL-H","color":"#10B981","bpm":106,"amp":0.76,"state":"running"}],"ecg_ms":150}
```

- `lanes` (optional array, max 3): Display order from top to bottom. Each object carries a printable ASCII `tag` of 1–8 characters plus `color`, `bpm`, `amp`, and `state` with the same ranges as the top-level fields. An absent or empty array uses the top-level waveform. One entry uses the full-height scope with that entry's waveform.
- `ecg_ms` (optional integer, 0..959999): Host monotonic milliseconds modulo 960000, sampled at send time. The device advances this value by its own elapsed milliseconds since receipt. With no clock, firmware uses its local oscillator. The sweep covers 320 logical px at 96 px/s (45 when frozen). The device's GPIO 38 heartbeat follows the latest lane peak, with existing alert overrides.
- `phase` (optional array of integers, 0..59999): One offset per displayed trace. Both renderers use `((clock × bpm + offset) mod 60000) / 60000` as the P-QRS-T phase. The default offset is `20000 × laneIndex`, counting from zero. The host adjusts it when BPM changes on an existing lane to keep the current phase continuous.

For concurrent running lanes, `msg` follows display order. With two lanes, it includes available model names when they fit the 28-byte budget and falls back to tags when needed. With three lanes, it shows the first two tags and an omitted-lane count, such as `RUN: HYD-H + SOL-H (+1)`. The Mac draws the model names from local metadata on the channel rows.

### 1.2 `gate` (High-risk physical confirmation request)
```json
{"t":"gate","v":1,"id":"req_001","agent":"Codex","rule":"force_push","cmd":"git push --force origin main","timeout_ms":30000}
```
- Switches display to high-contrast crimson Gate overlay showing `agent`, `rule`, truncated `cmd`, and hold-to-approve progress bar.
- Board RGB pulses crimson rapidly.

### 1.3 `gate_cancel` (Dismiss active gate)
```json
{"t":"gate_cancel","v":1,"id":"req_001","reason":"timeout"}
```

### 1.4 `cfg` (Hardware preferences)
```json
{"t":"cfg","v":1,"brightness":80,"rgb":true,"hold_ms":1000,"welcome":"Hello Wendy, Welcome back"}
```
- `brightness`: 10..100 (% backlight PWM).
- `rgb`: boolean (enable/disable GPIO38 RGB heartbeat).
- `hold_ms`: 500..2500 (long-press duration required to approve a `gate`).
- `welcome` (optional string, max 48 printable ASCII chars): Custom boot welcome message persisted to device NVS and shown on the CRT boot screen (~1.8 s) on power-on. Empty string `""` disables the boot welcome screen; omitting `welcome` keeps the currently stored value.

### 1.5 `ping` (Liveness check)
```json
{"t":"ping","v":1,"ts":1733100000}
```

## 2. Device -> Host (ESP32-S3 -> macOS App)

### 2.1 `hello`
```json
{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}
```

### 2.2 `btn` (Physical BOOT button action outside Gate mode)
```json
{"t":"btn","v":1,"action":"focus"}
```

### 2.3 `gate_resp` (Physical decision for active Gate)
```json
{"t":"gate_resp","v":1,"id":"req_001","decision":"approve","hold_ms":1020}
```
- `decision`: `"approve"` | `"deny"` | `"timeout"`.

### 2.4 `pong`
```json
{"t":"pong","v":1,"ts":1733100000,"fps":60}
```

## 3. Hardware Pinout Reference (Waveshare ESP32-S3-LCD-1.47 USB-A)
- Display: ST7789 172x320 (logical landscape 320x172), `MOSI=45`, `SCLK=40`, `CS=42`, `DC=41`, `RST=39`, `BL=48` (offset 34 on 172-axis).
- Onboard WS2812 RGB LED: `GPIO 38`.
- Physical Button (`BOOT`): `GPIO 0` (active LOW, internal pull-up).
