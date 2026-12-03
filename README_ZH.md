<div align="center">

<img src="docs/assets/pulsekey-icon.png" alt="PulseKey TVA Console Icon" width="128" />

# PULSEKEY · `UNIT PK-01`

**面向 macOS + ESP32-S3 的复古工业风 AI Agent 实体心电监护仪、一键焦点切换器与硬件安全钥匙。**

[English](README.md) &nbsp;|&nbsp; **简体中文**

`macOS 14+ · Swift 6` &nbsp;·&nbsp; `ESP32-S3 · ST7789 320×172 @ 60fps` &nbsp;·&nbsp; `USB-CDC NDJSON v1` &nbsp;·&nbsp; `54/54 Swift 单测全绿`

*零代理、零抓包、零 API 篡改——纯系统级进程遥测与实体硬件联锁。*

</div>

---

## 仪表总览

**PulseKey（`UNIT PK-01`）** 由原生 macOS 菜单栏示波器控制台与拇指大小的 **Waveshare ESP32-S3-LCD-1.47（USB-A）** 实体硬件组成。整机视觉取材于中世纪模拟测试台与 TVA 胶木仪表工艺，将后台静默运行的 AI 编程 Agent（`T3 Code`、`Codex CLI`、`Antigravity` 或任意你手动勾选的 CLI/桌面应用）转化为桌面可看、可听、可按的实体脉搏与安全联锁。

<div align="center">
  <img src="docs/assets/mac-console-showcase.png" alt="PulseKey macOS 控制台 — LIVE 与 DEVICE 面板" width="920" />
  <br />
  <sub><b>macOS 控制台实机渲染（2× Retina）</b> — 左：<code>LIVE</code> 多轨余辉心电与实时工具调用流 · 右：<code>DEVICE</code> 72 pt 滚花亮度旋钮、机械推拉开关（滑槽内嵌静态 <code>ON</code>/<code>OFF</code> 丝印）与串口控制甲板。</sub>
</div>

<br />

<div align="center">
  <img src="docs/assets/esp32-showcase.png" alt="ESP32-S3 固件源码原生 320x172 帧缓冲渲染" width="920" />
  <br />
  <sub><b>ESP32-S3 固件原生帧缓冲（320×172 RGB565，直接由 <code>firmware/main/ui_renderer.c</code> 源码渲染）</b> — 双轨实时心电（<code>HYD-H + SOL-H</code>） · 高危闸门红屏告警（<code>HOLD BOOT</code>） · 复古 CRT 开机欢迎屏。</sub>
</div>

---

## ESP32-S3 硬件能做什么？

插在 Mac 上的 USB-A 实体屏不仅是一块桌面状态副屏，更是一把**物理级交互与安全联锁钥匙**——即使终端或 IDE 被其他窗口遮挡，余光一扫、抬手一按即可掌控全局：

| 实体交互方式 | 硬件反馈与触发动作 |
| :--- | :--- |
| **直视 1.47 寸实体屏** | 60 fps 余辉心电示波器，支持最多 **3 条分色并发通道**、实时 BPM 读数与底部状态条；支持 NVS 持久化自定义复古 CRT 开机欢迎语。 |
| **余光感知 RGB 脉搏灯** | 板载 WS2812 RGB 灯（`GPIO 38`）随最新 R 峰实时同步闪动对应通道色，高危闸门触发时切换为急促告警红闪。 |
| **短按 `BOOT` 实体键** | **一键焦点跳转（Focus Jump）**——按严格优先级（`waiting > error > running > idle > frozen`）瞬间唤醒最需要你处理的 Agent 窗口。 |
| **长按 `BOOT`（500–2500 ms）** | **高危命令物理签核（High-Risk Gate）**——`pulsekey-gate` 拦截危险指令后屏幕切为告警红屏，需实体长按 `BOOT` 蓄满进度条方可放行；中途松手或超时即安全中止。 |
| **热拔出 / 重新插回** | **实体软冻结安全锁（Soft-Freeze）**——拔下 PulseKey 立刻对已入列 Agent 进程组发送 `SIGSTOP` 冻结；插回后校验绑定设备 MAC 自动发送 `SIGCONT` 无缝恢复（支持 Touch ID / 密码紧急解冻）。 |

---

## 系统架构与数据流

PulseKey 严格运行在 **macOS 系统进程层 + 本地 Unix Socket + USB-CDC 串口**，不设任何本地代理，不触碰任何云端 API 流量：

```mermaid
flowchart LR
    subgraph Host["macOS 宿主机（Swift 6 · 原生 AppKit/SwiftUI）"]
        Agents["已入列 AI Agent<br/>（T3 Code / Codex CLI / 任意应用）"] -->|OS 进程树 CPU 聚合<br/>+ 只读 T3 SQLite| Radar["ProcessRadar &<br/>RadarTelemetry"]
        CLI["pulsekey-gate CLI"] <-->|本地 Unix Socket<br/>gate.sock| Coord["PulseKeyCoordinator<br/>（冻结 / 聚焦 / 闸门 / 音频）"]
        Radar --> Coord
        Coord -->|SIGSTOP / SIGCONT<br/>与窗口焦点唤醒| Agents
        Coord <--> UI["TVA 菜单栏控制台<br/>+ 可弹出独立悬浮窗"]
    end

    subgraph Link["USB-Serial/JTAG CDC（NDJSON v1，单行 ≤512B）"]
        TX["Host → Device：pulse（10–20Hz）· gate · cfg · ping"]
        RX["Device → Host：hello · btn（焦点跳转）· gate_resp · pong"]
    end

    subgraph Board["Waveshare ESP32-S3-LCD-1.47（ESP-IDF C11）"]
        SM["会话状态机 &<br/>ECG 波形合成器"] --> LCD["ST7789 320×172<br/>60fps SPI DMA"]
        SM --> RGB["WS2812 RGB<br/>GPIO 38 RMT"]
        BTN["BOOT 实体键<br/>GPIO 0"] --> SM
    end

    Coord --> TX --> SM
    SM --> RX --> Coord
```

* **双端同相心电同步**：宿主机按单调时钟（`ecg_ms`）与每条轨道的相位偏置（`phase`）下发遥测，Mac 面板与 ESP32 实体屏的 P-QRS-T 波形完全同步，且 BPM 变化时相位平滑连续不跳变。
* **极低空载开销**：收起菜单栏弹窗并关闭悬浮窗后，自动卸载 `TimelineView` 并暂停 SQLite 详情轮询，后台空载 CPU 稳定在 **0.3%–2.3%** 左右。

---

## 5 分钟快速上手

> **手头暂时没有 ESP32-S3 开发板？** 完全可以先**纯 Mac 体验**——TVA 菜单栏示波器、独立悬浮窗、多轨雷达、监护哔声与本地 `pulsekey-gate` 拦截全部无需硬件即可直接运行。

### 环境要求
* **macOS 14 (Sonoma) 及以上**，安装 **Xcode / Swift 6.0+**
* *（连接实体屏可选）* **Waveshare ESP32-S3-LCD-1.47（USB-A）** + **ESP-IDF**

### 第一步：编译并打包 macOS 应用

```bash
git clone https://github.com/<your-username>/PulseKey.git
cd PulseKey

# 运行全部 54 项 Swift 单元与集成测试
swift test --package-path macos

# 编译 Release 版本（PulseKeyApp + pulsekey-gate）
swift build -c release --package-path macos

# 打包并签名 /Applications/PulseKey.app（自动嵌入 TVA 胶木图标与 pulsekey-gate）
./scripts/package_app.sh

# 启动菜单栏应用
open -a /Applications/PulseKey.app
```

### 第二步：*（可选）* 编译并烧录 ESP32-S3 固件

```bash
# 运行宿主机侧 C11 固件逻辑与协议向量自测
./firmware/tests/run_tests.sh

# 编译并烧录到 Waveshare ESP32-S3-LCD-1.47（需先激活 ESP-IDF 环境）
./firmware/build.sh
idf.py -C firmware -p /dev/cu.usbmodem* flash
```

插上 USB 口后，PulseKey 会自动发现 `/dev/cu.usbmodem*` 并完成 `hello` 握手，顶栏状态宝石灯即刻转为高饱和翡翠绿 **`ONLINE`**。

### 第三步：首次启动三步走（默认零侵入 Opt-In）

1. **手动入列监控目标（`AGENTS` 页）**：首次启动默认监控名单严格为空 `[]`。点击 `AGENTS` 页的 **`+`**，挑选你想监护的 AI 应用或 CLI（如 `T3 Code`、`Codex CLI`）。
2. **验机与手感自检（`DEVICE` 页）**：旋转 `72 pt` 亮度旋钮、拨动带 `ON`/`OFF` 滑槽丝印的 `RGB LED` / `BEEP` 机械开关，点一下 **`TEST DUAL`**（8 秒双轨心电预览）或 **`TEST GATE`**（高危红屏自测）。
3. **用 `pulsekey-gate` 保护高危命令**：
   ```bash
   /Applications/PulseKey.app/Contents/MacOS/pulsekey-gate \
     --agent "Codex CLI" -c "echo 'demo:' && rm -rf /tmp/nonexistent-demo"
   ```
   安全命令无感直通；命中高危规则（`rm -rf`、`git push -f`、凭据读取、`curl | sh` 或自定义正则）则立刻拉起红屏告警，等待实体长按 `BOOT` 放行，否则以退出码 `77` 安全拦截。

---

## 更多控制台甲板与心率机制

<div align="center">
  <img src="docs/assets/mac-agents-guard-showcase.png" alt="PulseKey macOS 控制台 — AGENTS 与 GUARD 面板" width="920" />
  <br />
  <sub>左：<code>AGENTS</code> 通道配线架（翡翠绿 / 琥珀黄 / 告警红 / 熄灭灰高饱和工业宝石灯与 CPU 电平条） · 右：<code>GUARD</code> 硬件联锁开关、高危正则规则库与系统核心保护名单。</sub>
</div>

### 心跳 BPM 映射公式

心率基于「状态基线 + 已入列进程树（`ppid → pid`）汇总 CPU 增量」实时计算：

$$\text{BPM} = \text{stateBaseline} + \min\bigl(\lfloor \text{CPU\%} \times 0.65 \rfloor,\; 55\bigr)$$

| 状态 | 基线 BPM | 指示灯色标 | 触发条件 |
| :--- | :---: | :---: | :--- |
| `FROZEN` | `45 BPM` | 琥珀黄（`#FFBE0B`） | 开启拔出软冻结时拔下硬件 |
| `IDLE` | `58 BPM` | 熄灭灰（`#5B4E40`） | 已入列 Agent 空闲待机 |
| `WAITING` | `84 BPM` | 琥珀黄（`#FFBE0B`） | Agent 正在等待用户输入或确认 |
| `RUNNING` | `118 BPM`（最高 `+55`） | 翡翠绿（`#22D968`） | 进程树活跃计算或 Agent 线程运行中 |
| `ERROR` | `152 BPM` | 告警红（`#FF2E3B`） | Agent 处于报错状态 |
| `GATE` | `168 BPM` | 告警红（`#FF2E3B`） | 高危指令挂起，等待实体长按 `BOOT` 签核 |

---

## 硬件引脚与通信协议

固件基于 **ESP-IDF（纯 C11）** 面向 **Waveshare ESP32-S3-LCD-1.47（USB-A 无触摸版）** 编写，采用双帧缓冲 + SPI DMA 脏矩形刷新，稳定输出 60 fps。

| 外设 | 引脚与规格 |
| :--- | :--- |
| **ST7789 屏幕** | 物理 `172 × 320` → 逻辑横屏 `320 × 172`（`Y_GAP = 34`，40 MHz SPI2 DMA）<br>`MOSI = GPIO 45` · `SCLK = GPIO 40` · `CS = GPIO 42` · `DC = GPIO 41` · `RST = GPIO 39` · `BL = GPIO 48` |
| **WS2812 RGB 灯** | `GPIO 38`（RMT 10 MHz，同步最新 R 峰脉冲或红屏告警） |
| **实体按键（`BOOT`）** | `GPIO 0`（低电平有效，内部上拉，25 ms 消抖） |
| **串口通信链路** | ESP32-S3 原生 USB-Serial/JTAG CDC（`/dev/cu.usbmodem*`，UTF-8 NDJSON，单行 ≤ 512 字节） |

完整通信协议见 **[`docs/protocol.md`](docs/protocol.md)**。

---

## 安全红线与零封号风险原则

* **默认零监控（Opt-In）**：首次启动入列名单为空 `[]`，仅监控和冻结你明确勾选的目标。
* **零网络劫持**：不架设本地反向代理，不安装自签证书，不拦截或篡改任何模型 API 流量。
* **系统核心硬保护**：macOS 核心守护进程、WindowServer、Finder、Terminal 及用户自定义排除项严禁被 `SIGSTOP`；若某入列进程与受保护进程共享同一个 PGID，整组安全跳过。
* **离线失效关闭（Fail-Closed）**：若开启了高危闸门但 `PulseKeyApp` 未运行，`pulsekey-gate` 仍会在本地校验规则并自动拦截高危指令（退出码 `77`）。
* **只读元数据**：T3 Code 多轨解析严格以只读方式读取本地 SQLite，且面板隐藏时自动停止轮询。

---

## 仓库目录结构

```text
PulseKey/
├── macos/
│   ├── Sources/PulseKeyCore/      # 进程雷达、ECG 数学、NDJSON 协议、冻结/闸门引擎、监护音频
│   ├── Sources/PulseKeyApp/       # TVA 复古工业风 SwiftUI/AppKit 控制台、旋钮与机械推拉开关
│   ├── Sources/PulseKeyGateCLI/   # `pulsekey-gate` 高危命令硬件联锁 CLI
│   └── Tests/PulseKeyCoreTests/   # 54 项单元与集成测试
├── firmware/
│   ├── main/                      # ESP-IDF C11 固件（ST7789 DMA、ECG 合成、RMT RGB、CDC）
│   └── tests/                     # 宿主机 C11 逻辑与协议向量测试套件
├── scripts/
│   └── package_app.sh             # 原子 Release 打包、TVA 图标生成与本地签名脚本
└── docs/
    ├── protocol.md                # USB-CDC NDJSON v1 协议与硬件引脚参考
    └── assets/                    # 2× macOS 控制台渲染图与 ESP32 原生帧缓冲抓图
```

---

## 测试与验证

```bash
# macOS 核心、协议、音频、多轨、闸门与软冻结测试（54/54）
swift test --package-path macos

# 固件 C11 逻辑、ECG 波形合成、状态机与协议向量测试
./firmware/tests/run_tests.sh
```
