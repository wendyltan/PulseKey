# PulseKey

**A physical AI Agent pulse monitor, instant focus switcher, and hardware safety key for macOS + Waveshare ESP32-S3-LCD-1.47 (USB-A).**

- **60fps Phosphor ECG Display**: Real-time oscilloscope-style heartbeat driven by OS-level activity of your explicitly enrolled agents, synced with the onboard RGB LED.
- **Multi-Lane ECG**: The Mac preview and ESP32 show up to three color-coded traces. Explicitly enrolling T3 Code also enables read-only detection of its concurrent runs. The Hardware tab's **测试双轨心电** button previews HYD-H and SOL-H for eight seconds.
- **One-Tap Focus Jump**: Press the physical `BOOT` button to bring the highest-priority waiting/errored/active agent window to the front.
- **Hardware-in-the-Loop High-Risk Gate**: Opt-in local CLI gate (`pulsekey-gate`) requires a deliberate 1-second physical hold on the dongle to approve destructive/irreversible commands.
- **Unplug Soft-Freeze & Seamless Resume**: Unplugging PulseKey sends `SIGSTOP` only to explicitly enrolled non-excluded process groups; plugging it back in sends `SIGCONT` to resume seamlessly.
- **Zero ToS Risk**: No local reverse proxies, no HTTPS interception, no API tampering, and opt-in by default.
