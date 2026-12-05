<div align="center">

<img src="docs/assets/pulsekey-icon.png" alt="PulseKey TVA Console Icon" width="128" />

# PULSEKEY · `UNIT PK-01`

**给你的 AI Agent 装上一颗看得见的心跳，和一把拔掉就能暂停的物理安全钥匙。TVA 复古工业控制台 + ESP32-S3 硬件狗。**

**简体中文** &nbsp;|&nbsp; [English](README_EN.md)

<p>
  <a href="#5-分钟快速上手"><img src="docs/assets/badge-macos.svg" alt="macOS 14+ · Swift 6" height="24" /></a>
  <a href="#esp32-s3-硬件狗能做什么"><img src="docs/assets/badge-esp32.svg" alt="ESP32-S3 ST7789 320x172 60FPS" height="24" /></a>
  <a href="docs/protocol.md"><img src="docs/assets/badge-protocol.svg" alt="USB-CDC NDJSON v1" height="24" /></a>
  <a href="#安全与零-tos-风险准则"><img src="docs/assets/badge-local.svg" alt="Privacy · Zero-Proxy" height="24" /></a>
</p>

*零代理 · 零 MITM · 零 API 篡改 · 纯操作系统级遥测与物理硬件联锁*

</div>

---

## 仪器概览

**PulseKey（`UNIT PK-01`）** 将原生 macOS 菜单栏示波控制台与拇指大小的 **Waveshare ESP32-S3-LCD-1.47（USB-A）** 硬件狗合二为一。整体视觉致敬中世纪模拟仪器与 TVA 胶木工业控制台，将后台运行的 AI 编程 Agent（`T3 Code`、`Antigravity`、`ChatGPT / Codex Desktop`、独立 `Codex CLI` 或任意你主动入列的 CLI / 应用）转化为桌面上看得见、听得着、按得到的实时脉搏与物理安全闸门。

<div align="center">
  <img src="docs/assets/mac-console-showcase.png" alt="PulseKey macOS 控制台 — LIVE 与 DEVICE 面板" width="920" />
  <br />
  <sub><b>macOS 控制台（2× Retina 原生渲染）</b> — 左：<code>LIVE</code> 多轨余辉心电与实时工具操作流 · 右：<code>DEVICE</code> 72 pt 滚花亮度旋钮、机械推拉开关（滑槽内 <code>ON</code>/<code>OFF</code> 丝印）与串口控制甲板。</sub>
</div>

<br />

<div align="center">
  <img src="docs/assets/esp32-showcase.png" alt="ESP32-S3 固件源码原生 320x172 帧缓冲渲染" width="920" />
  <br />
  <sub><b>ESP32-S3 固件源码真实帧缓冲渲染（320×172 RGB565，直接编译 <code>firmware/main/ui_renderer.c</code> 输出）</b> — 双轨实时余辉心电（<code>HYD-H + SOL-H</code>）· 高危闸门红屏告警（<code>HOLD BOOT</code> 物理签核）· 复古 CRT 开机欢迎屏。</sub>
</div>

---

## 系统架构与数据流

PulseKey 在本机 macOS 操作系统级遥测与 ESP32-S3 硬件之间建立纯本地双向闭环，不经过任何云端中转或 HTTPS 代理：

```mermaid
flowchart LR
    subgraph Host["macOS 宿主端 (PulseKeyApp · 菜单栏弹窗 + 独立悬浮窗)"]
        A["已入列 AI Agents\n(T3 Code / Antigravity / ChatGPT · Codex / CLI)"] -->|进程树 CPU 采样\n与只读本地 SQLite/JSONL| R["ProcessRadar &\n心电遥测引擎"]
        GCLI["pulsekey-gate CLI\n(可选高危命令包装器)"] -->|本地 Unix Socket\ngate.sock| G["高危规则引擎 &\n闸门桥接"]
        R --> C["PulseKeyCoordinator\n(焦点跳转 · 软冻结 · 心跳提示音)"]
        G --> C
        C -.->|"SIGSTOP / SIGCONT\n(拔出冻结 / 插回恢复)"| A
        C -.->|"NSRunningApplication\n一键唤起目标窗口"| A
    end

    subgraph Dongle["Waveshare ESP32-S3-LCD-1.47 (USB-A)"]
        CDC["USB-Serial/JTAG CDC\nUTF-8 NDJSON v1"]
        LCD["ST7789 320×172 屏幕\n60 fps SPI DMA 余辉心电"]
        LED["WS2812 RGB 灯珠\n(GPIO 38 · R 峰同步闪烁)"]
        BTN["物理 BOOT 按键\n(GPIO 0 · 短按 / 长按)"]
        CDC --> LCD
        CDC --> LED
        BTN --> CDC
    end

    C <-->|"/dev/cu.usbmodem*\n10–20 Hz pulse / gate / cfg / btn / hello"| CDC
```

* **遥测下行（Mac → ESP32）**：`ProcessRadar` 聚合每个已入列 Agent 及其子进程树（`ppid → pid`）的 CPU 占用，并结合 `T3 Code`、`Antigravity`、`ChatGPT（Codex Desktop）` 与独立 `Codex CLI`（`codex exec`）的只读本地 SQLite / JSONL 元数据（云端推理等待期稳态保持 `RUNNING`、`LIVE` 面板实时展示工具调用流与逐轨模型名，缺失时平滑回退 CPU 采样），按统一单调时钟（`ecg_ms`）以 10–20 Hz 通过原生 USB-CDC 推送最多 3 条并发心电轨及多路聚合状态栏。
* **物理控制上行（ESP32 → Mac）**：短按 `BOOT` 上报 `btn`（`focus`）一键把最需要处理的 Agent 窗口拉到前台；处于高危闸门时按住 `BOOT` 上报 `gate_resp`（`approve`）放行 `pulsekey-gate`。
* **硬件在位联锁**：基于 IOKit VID/PID（`303A:1001`）自动发现并校验串口，拔出 USB 硬件狗触发串口 EOF，立即仅向已入列且非受保护进程组发送 `SIGSTOP`；换口或重新插回并经 `hello` 校验绑定 MAC 一致后自动发送 `SIGCONT` 无缝恢复。

---

## ESP32-S3 硬件狗能做什么？

即使你合上了 Mac 菜单栏弹窗，插在桌边的 ESP32-S3 依然是一台常亮仪表与实体安全钥匙：

| 物理交互动作 | 实际效果 |
| :--- | :--- |
| **看屏幕（60 fps 余辉心电）** | 实时同屏显示最多 **3 条分色心电轨**（如 `HYD-H`、`SOL-H`）、BPM 读数、6 通道状态点阵，并支持断电持久化（NVS）的自定义复古 CRT 开机欢迎屏。 |
| **看灯光（WS2812 RGB）** | 板载灯珠（`GPIO 38`）与最新一次 R 峰脉冲精准同色同步闪烁；触发高危闸门时切为高频告警红闪。 |
| **短按 `BOOT` 物理键** | **一键焦点跳转** — 按 `waiting > error > running > idle > frozen` 优先级直接把最需要你介入的 Agent 窗口唤起至前台。 |
| **长按 `BOOT` 物理键（0.5–2.5 秒）** | **高危命令物理签核** — 当 `pulsekey-gate` 拦截到 `rm -rf`、`git push -f` 等危险命令时，屏幕全红告警，长按填满进度条才放行；提前松手或超时即安全中止。 |
| **拔出 / 插回 USB 硬件狗** | **离座物理软冻结** — 离开工位直接拔下硬件狗，已入列 Agent 立刻暂停（`SIGSTOP`）；回来插回同一把 MAC 校验通过的钥匙，所有任务自动继续（`SIGCONT`）。 |

---

## 5 分钟快速上手

> **暂时没有 ESP32-S3 开发板？** 你也可以直接编译运行 macOS 端 `PulseKeyApp`，先完整体验 TVA 复古菜单栏示波器、点击 `FLOAT` 默认置顶拉前的独立悬浮窗、180 ms ICU 参考音色心跳哔声（880 Hz + 奇次谐波）以及本地 `pulsekey-gate` 拦截确认。后续随时插上刷好固件的 Waveshare ESP32-S3-LCD-1.47，即插即连。

### 第一步：编译并安装 macOS 应用

环境要求：**macOS 14 (Sonoma)+** 与 **Xcode / Swift 6.0+**。

```bash
# 1. 运行全量 Swift 单元与集成测试
swift test --package-path macos

# 2. 编译 Release 产物（PulseKeyApp + pulsekey-gate）
swift build -c release --package-path macos

# 3. 原子打包并签名 /Applications/PulseKey.app（自动嵌入 TVA 图标与 CLI）
./scripts/package_app.sh

# 4. 启动 PulseKey
open -a /Applications/PulseKey.app
```

### 第二步：编译并烧录 ESP32-S3 固件 *（可选实体硬件）*

适用于 **Waveshare ESP32-S3-LCD-1.47（USB-A 无触控版）**，需预先激活 **ESP-IDF** 环境：

```bash
# 先在宿主机运行 C11 固件逻辑与协议向量测试
./firmware/tests/run_tests.sh

# 编译并烧录到开发板
./firmware/build.sh
idf.py -C firmware -p /dev/cu.usbmodem* flash
```

### 第三步：首次启动三步配置

1. **在 `AGENTS` 页主动入列要监控的 Agent**：PulseKey 严格遵守 **默认 Opt-In（首次启动名单为空 `[]`）**。点击 **`+`** 勾选运行中的 AI 工具（`T3 Code`、`Antigravity`、`ChatGPT / Codex Desktop`、`Codex CLI` 等），未入列的进程绝对不会被监控或冻结。
2. **在 `DEVICE` 页核验串口与自检**：确认 `/dev/cu.usbmodem*` 顶栏指示灯亮起翡翠绿 **`ONLINE`**；可旋转 72 pt 滚花旋钮调屏亮、上下推拉 `RGB LED` / `BEEP` 机械开关，并点击 **`TEST DUAL`** 或 **`TEST GATE`** 一键测试双轨心电与红屏签核。
3. **用 `pulsekey-gate` 包装高危终端命令**：

```bash
# 直接包装命令
/Applications/PulseKey.app/Contents/MacOS/pulsekey-gate \
  --agent "Codex CLI" -- git push --force origin main

# 零破坏演练测试（观察 ESP32 红屏与长按 BOOT 签核）
/Applications/PulseKey.app/Contents/MacOS/pulsekey-gate \
  --agent "Codex CLI" -c "echo 'rm -rf ./demo'"
```

安全命令零感知直接放行；命中预设或自定义正则的高危命令将弹出红屏告警（`168 BPM`），长按 `BOOT` 放行，拒绝或超时返回退出码 `77`。当闸门开关开启但 `PulseKeyApp` 离线时，命中高危规则的命令会**默认拦截（Fail-Closed）**。

---

## 控制台甲板与心率映射

<div align="center">
  <img src="docs/assets/mac-agents-guard-showcase.png" alt="PulseKey macOS 控制台 — AGENTS 与 GUARD 面板" width="920" />
  <br />
  <sub>左：<code>AGENTS</code> 通道配线架（高饱和翡翠绿 / 琥珀黄 / 告警红 / 熄灭灰工业宝石灯与 CPU 电平条）· 右：<code>GUARD</code> 硬件联锁开关、高危正则规则与系统保护排除名单。</sub>
</div>

### 心率（BPM）计算规则

`BPM = 状态基线 + min(⌊CPU% × 0.65⌋, 55)`（多轨并发时第 2、3 轨附加 `-7 / -14 BPM` 相位差以防波形重叠）：

| 状态 | 基线 BPM | 工业宝石灯色标 | 触发条件 |
| :--- | :---: | :---: | :--- |
| `FROZEN` | `45 BPM` | 琥珀黄（`#FFBE0B`） | 启用软冻结时拔出 USB 硬件狗 |
| `IDLE` | `58 BPM` | 熄灭暗灰（`#5B4E40`） | 已入列 Agent 空闲待机 |
| `WAITING` | `84 BPM` | 琥珀黄（`#FFBE0B`） | Agent 等待用户输入或确认 |
| `RUNNING` | `118 BPM`（最高 `+55`） | 翡翠绿（`#22D968`） | 进程树活跃运行 / T3 · Antigravity · Codex 活跃线程执行中 |
| `ERROR` | `152 BPM` | 告警红（`#FF2E3B`） | Agent 运行异常报错 |
| `GATE` | `168 BPM` | 告警红（`#FF2E3B`） | 高危命令拦截中，等待长按 `BOOT` 签核 |

---

## 硬件引脚与通信协议

| 外设 | 引脚与规格（Waveshare ESP32-S3-LCD-1.47 USB-A） |
| :--- | :--- |
| **ST7789 屏幕** | 物理 `172 × 320` → 逻辑横屏 `320 × 172`（`Y_GAP = 34`，40 MHz SPI2 DMA 双缓冲脏矩形刷新）<br>`MOSI = GPIO 45` · `SCLK = GPIO 40` · `CS = GPIO 42` · `DC = GPIO 41` · `RST = GPIO 39` · `BL = GPIO 48` |
| **WS2812 RGB 灯** | `GPIO 38`（RMT 10 MHz，同步 R 峰波形或红屏告警） |
| **物理按键（`BOOT`）** | `GPIO 0`（低电平有效，内部上拉，25 ms 消抖） |
| **主机通信** | 原生 ESP32-S3 USB-Serial/JTAG CDC（`/dev/cu.usbmodem*`，UTF-8 NDJSON，单行 ≤ 512 B） |

完整串口协议规范见：**[`docs/protocol.md`](docs/protocol.md)**。

---

## 安全与零 ToS 风险准则

* **默认零入列（Opt-In）**：首次启动监控列表严格为空 `[]`，绝不默认扫描或冻结任何未授权进程。
* **零网络劫持**：不设本地反向代理、不装 TLS/MITM 证书、不拦截也不篡改任何大模型 API 流量。
* **系统核心硬保护**：macOS 核心守护进程、WindowServer、Finder、终端及用户自定义排除项均受硬保护；若已入列进程与任何受保护进程共享 PGID，软冻结将自动跳过整个 PGID。
* **原生低空载**：纯 SwiftUI + AppKit 构建，弹窗与悬浮窗隐藏时自动卸载 `TimelineView` 并停止只读 SQLite / JSONL 工具流轮询，日常空载均摊仅 **~0.3%–2.3% CPU**。

---

## 仓库目录结构

```text
PulseKey/
├── macos/
│   ├── Sources/PulseKeyCore/      # 进程雷达、ECG 数学模型、只读元数据读取器、NDJSON 协议、软冻结/闸门引擎、心跳音频
│   ├── Sources/PulseKeyApp/       # TVA SwiftUI + AppKit 控制台、72 pt 旋钮、机械推拉开关
│   ├── Sources/PulseKeyGateCLI/   # `pulsekey-gate` 高危命令物理签核 CLI 包装器
│   └── Tests/PulseKeyCoreTests/   # 核心单元与集成测试套件
├── firmware/
│   ├── main/                      # ESP-IDF C11 固件（ST7789 DMA、心电合成、RMT RGB、USB-CDC）
│   └── tests/                     # 宿主机 C11 逻辑与协议向量测试套件
├── scripts/
│   └── package_app.sh             # Release 原子打包、TVA 图标生成与本地签名脚本
└── docs/
    ├── protocol.md                # USB-CDC NDJSON v1 协议与引脚规范
    └── assets/                    # 2× macOS 控制台高清图与 ESP32 源码原生帧缓冲渲染图
```
