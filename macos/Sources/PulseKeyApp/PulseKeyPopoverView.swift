import AppKit
import PulseKeyCore
import SwiftUI

enum PulseKeyTab: String, CaseIterable, Identifiable {
    case agents = "Agents"
    case guardRules = "Guard"
    case hardware = "Hardware"

    var id: String { rawValue }
}

struct PulseKeyPopoverView: View {
    let store: PulseKeyStore
    @State private var selectedTab: PulseKeyTab = .agents
    @State private var showProcessPicker = false
    @State private var isWindowVisible = false

    var body: some View {
        VStack(spacing: 10) {
            HardwareHeaderBar(store: store, isVisible: isWindowVisible)

            ECGStripView(
                pulse: store.latestPulse,
                laneAgentIDs: store.laneAgentIDs,
                activeGate: store.activeGate,
                isVisible: isWindowVisible,
                isHardwareOnline: store.connectionStatus == .connected || store.connectionStatus == .gatePending,
                onFocusJump: { store.triggerFocusJump(agentID: $0) },
                onGateLocalDecision: { store.resolveActiveGateLocally($0) }
            )

            Picker("", selection: $selectedTab) {
                ForEach(PulseKeyTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch selectedTab {
                case .agents:
                    AgentsTabView(store: store, showProcessPicker: $showProcessPicker)
                case .guardRules:
                    GuardTabView(store: store)
                case .hardware:
                    HardwareTabView(store: store)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 230, maxHeight: 270, alignment: .top)
        }
        .padding(12)
        .frame(width: 340)
        .background(.ultraThinMaterial)
        .background(PopoverWindowVisibility(isVisible: $isWindowVisible))
        .onChange(of: isWindowVisible && showProcessPicker) { _, isVisible in
            store.setProcessPickerVisible(isVisible)
        }
        .onDisappear {
            store.setProcessPickerVisible(false)
        }
    }
}

// MenuBarExtra can keep its SwiftUI content mounted after hiding the window.
private struct PopoverWindowVisibility: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> WindowObserver {
        WindowObserver()
    }

    func updateNSView(_ view: WindowObserver, context: Context) {
        view.onChange = { visible in
            if isVisible != visible {
                isVisible = visible
            }
        }
        view.updateVisibility()
    }

    final class WindowObserver: NSView {
        var onChange: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            if let window {
                center.addObserver(
                    self,
                    selector: #selector(windowOcclusionChanged(_:)),
                    name: NSWindow.didChangeOcclusionStateNotification,
                    object: window
                )
            }
            updateVisibility()
        }

        @objc private func windowOcclusionChanged(_ notification: Notification) {
            updateVisibility()
        }

        func updateVisibility() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                onChange?(window?.isVisible == true && window?.occlusionState.contains(.visible) == true)
            }
        }
    }
}

private struct HardwareHeaderBar: View {
    let store: PulseKeyStore
    let isVisible: Bool

    var body: some View {
        HStack(spacing: 8) {
            PulseDot(
                color: statusColor,
                isAnimating: isVisible && (store.connectionStatus == .connected || store.connectionStatus == .gatePending)
            )

            Text("PulseKey")
                .font(.system(size: 13, weight: .semibold))

            Text(store.connectionStatus.badgeLabel)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(statusColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(statusColor.opacity(0.14), in: Capsule())

            Spacer()

            if store.connectionStatus == .frozen || !store.frozenTargets.isEmpty {
                Button {
                    store.requestEmergencyUnfreezeWithAuth()
                } label: {
                    Label("解冻", systemImage: "touchid")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.orange)
            }

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("退出 PulseKey")
        }
    }

    private var statusColor: Color {
        switch store.connectionStatus {
        case .connected: return .green
        case .frozen: return .orange
        case .gatePending: return .red
        case .offline: return .secondary
        }
    }
}

private struct PulseDot: View {
    let color: Color
    let isAnimating: Bool
    @State private var expanded = false

    var body: some View {
        ZStack {
            if isAnimating {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: 14, height: 14)
                    .scaleEffect(expanded ? 1.25 : 0.7)
                    .opacity(expanded ? 0.15 : 0.7)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .frame(width: 14, height: 14)
        .onChange(of: isAnimating, initial: true) { _, isAnimating in
            if isAnimating {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    expanded = true
                }
            } else {
                expanded = false
            }
        }
    }
}

// MARK: - Agents Tab

private struct AgentsTabView: View {
    let store: PulseKeyStore
    @Binding var showProcessPicker: Bool

    var body: some View {
        VStack(spacing: 8) {
            if store.preferences.enrolledAgents.isEmpty {
                Spacer()
                Button {
                    showProcessPicker = true
                } label: {
                    Label("添加进程 / 应用", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .popover(isPresented: $showProcessPicker, arrowEdge: .bottom) {
                    ProcessPickerPopover(store: store)
                }
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(store.preferences.enrolledAgents) { agent in
                            AgentRow(
                                agent: agent,
                                liveStatus: store.agentStatuses.first(where: { $0.id == agent.id }),
                                icon: store.appIcon(for: agent),
                                onToggle: { store.toggleAgent(agent.id, enabled: $0) },
                                onMoveToExclusions: { store.moveAgentToExclusions(agent) },
                                onRemove: { store.removeAgent(agent.id) }
                            )
                        }
                    }
                }

                HStack {
                    Button {
                        showProcessPicker = true
                    } label: {
                        Label("添加进程 / 应用", systemImage: "plus")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $showProcessPicker, arrowEdge: .bottom) {
                        ProcessPickerPopover(store: store)
                    }
                    Spacer()
                }
            }
        }
    }
}

private struct AgentRow: View {
    let agent: EnrolledAgent
    let liveStatus: AgentLiveStatus?
    let icon: NSImage?
    let onToggle: @MainActor @Sendable (Bool) -> Void
    let onMoveToExclusions: @MainActor @Sendable () -> Void
    let onRemove: @MainActor @Sendable () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(agent.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if let status = liveStatus {
                        Text(status.state.rawValue)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(stateColor(status.state))
                    }
                }

                MiniActivityBar(
                    cpuPercent: liveStatus?.totalCPUPercent ?? 0,
                    color: stateColor(liveStatus?.state ?? .idle)
                )
            }

            Spacer(minLength: 4)

            Toggle("", isOn: Binding(get: { agent.isEnabled }, set: onToggle))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()

            Menu {
                Button("移入排除列表", systemImage: "shield.slash", action: onMoveToExclusions)
                Button("移除", systemImage: "trash", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 20)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func stateColor(_ state: AgentState) -> Color {
        switch state {
        case .idle: return .cyan
        case .running: return .green
        case .waiting: return .orange
        case .error: return .red
        case .frozen: return .gray
        }
    }
}

private struct MiniActivityBar: View {
    let cpuPercent: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let ratio = min(max(cpuPercent / 100.0, 0.04), 1.0)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule()
                    .fill(color)
                    .frame(width: geo.size.width * ratio)
            }
        }
        .frame(height: 4)
    }
}

// MARK: - Guard Tab

private struct GuardTabView: View {
    let store: PulseKeyStore
    @State private var newRuleName = ""
    @State private var newRulePattern = ""
    @State private var regexError: String?
    @State private var newExclusionName = ""
    @State private var showExclusions = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(
                    "拔出即软冻结 (SIGSTOP / SIGCONT)",
                    isOn: Binding(
                        get: { store.preferences.unplugSoftFreezeEnabled },
                        set: { store.setUnplugSoftFreeze($0) }
                    )
                )
                .toggleStyle(.switch)
                .font(.system(size: 11.5, weight: .medium))

                Divider()

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(PresetRuleID.allCases) { preset in
                        Toggle(
                            preset.displayName,
                            isOn: Binding(
                                get: { store.preferences.enabledPresetRuleIDs.contains(preset) },
                                set: { store.togglePresetRule(preset, enabled: $0) }
                            )
                        )
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("规则名", text: $newRuleName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                            .frame(width: 82)
                        TextField("正则 e.g. DROP\\s+TABLE", text: $newRulePattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                        Button("添加") {
                            regexError = store.addCustomRule(name: newRuleName, pattern: newRulePattern)
                            if regexError == nil {
                                newRuleName = ""
                                newRulePattern = ""
                            }
                        }
                        .controlSize(.small)
                    }

                    if let regexError {
                        Text(regexError)
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                    }

                    ForEach(store.preferences.customRules) { rule in
                        HStack(spacing: 6) {
                            Toggle(
                                rule.name,
                                isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { store.toggleCustomRule(rule.id, enabled: $0) }
                                )
                            )
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11))
                            Spacer()
                            Text(rule.pattern)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Button {
                                store.removeCustomRule(rule.id)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider()

                DisclosureGroup("安全排除列表", isExpanded: $showExclusions) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            TextField("进程名", text: $newExclusionName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                            Button("加入") {
                                store.addUserExclusion(processName: newExclusionName)
                                newExclusionName = ""
                            }
                            .controlSize(.small)
                        }

                        ForEach(store.preferences.userExclusions) { item in
                            HStack {
                                Text(item.processName)
                                    .font(.system(size: 11, design: .monospaced))
                                Spacer()
                                Button {
                                    store.removeUserExclusion(item.id)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(store.systemProtectedNames.joined(separator: ", "))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
                .font(.system(size: 11.5, weight: .medium))

                HStack {
                    Button {
                        store.requestEmergencyUnfreezeWithAuth()
                    } label: {
                        Label("Touch ID / 密码应急解冻", systemImage: "touchid")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Hardware Tab

private struct HardwareTabView: View {
    let store: PulseKeyStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Picker(
                    "串口",
                    selection: Binding(
                        get: { store.connectedPortPath ?? store.availablePorts.first?.path ?? "" },
                        set: { path in
                            if !path.isEmpty {
                                store.connectPort(path)
                            }
                        }
                    )
                ) {
                    if store.availablePorts.isEmpty {
                        Text("未发现 /dev/cu.usbmodem*").tag("")
                    } else {
                        ForEach(store.availablePorts) { port in
                            Text(port.displayName).tag(port.path)
                        }
                    }
                }
                .font(.system(size: 11))

                Button {
                    store.refreshPorts()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)

                if store.connectedPortPath != nil {
                    Button("断开") {
                        store.disconnectPort()
                    }
                    .controlSize(.small)
                }
            }

            if let mac = store.deviceMAC {
                HStack(spacing: 8) {
                    Text("MAC \(mac)")
                    if let fw = store.firmwareVersion {
                        Text("FW \(fw)")
                    }
                    if let fps = store.boardFPS {
                        Text("\(fps) FPS")
                    }
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("屏幕亮度")
                        .font(.system(size: 11))
                    Spacer()
                    Text("\(store.preferences.hardware.brightness)%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(store.preferences.hardware.brightness) },
                        set: { store.updateBrightness(Int($0.rounded())) }
                    ),
                    in: 10...100,
                    step: 5
                )
            }

            Toggle(
                "RGB 心跳灯效 (GPIO38)",
                isOn: Binding(
                    get: { store.preferences.hardware.rgbEnabled },
                    set: { store.updateRGBEnabled($0) }
                )
            )
            .toggleStyle(.switch)
            .font(.system(size: 11))

            Toggle(
                "ICU 心跳音效（滴声）",
                isOn: Binding(
                    get: { store.preferences.hardware.audioBeepEnabled },
                    set: { store.updateAudioBeepEnabled($0) }
                )
            )
            .toggleStyle(.switch)
            .font(.system(size: 11))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("长按签核时长")
                        .font(.system(size: 11))
                    Spacer()
                    Text("\(store.preferences.hardware.holdDurationMs) ms")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(store.preferences.hardware.holdDurationMs) },
                        set: { store.updateHoldDurationMs(Int($0.rounded())) }
                    ),
                    in: 500...2500,
                    step: 100
                )
            }

            Spacer(minLength: 2)

            HStack(spacing: 8) {
                Button("测试峰值") {
                    store.triggerPeakTest()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("测试双轨心电") {
                    store.triggerDualLaneTest()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("预览 HYD + SOL，持续 8 秒")

                Button("测试高危闸门") {
                    store.triggerGateSelfTest()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
            }
        }
        .padding(.vertical, 2)
    }
}
