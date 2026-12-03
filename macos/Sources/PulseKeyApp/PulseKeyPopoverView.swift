import AppKit
import PulseKeyCore
import SwiftUI

private enum PulseKeyTab: String, CaseIterable {
    case live = "LIVE"
    case agents = "AGENTS"
    case guardRules = "GUARD"
    case hardware = "DEVICE"

    var help: String {
        switch self {
        case .live: "查看活动与命令流"
        case .agents: "管理受监控的应用"
        case .guardRules: "管理软冻结、闸门规则与排除项"
        case .hardware: "设置串口、硬件参数与自检"
        }
    }
}

struct PulseKeyPopoverView: View {
    private static let chassisHeight: CGFloat = 640

    let store: PulseKeyStore
    let onPopOut: () -> Void
    @State private var selectedTab: PulseKeyTab = .live
    @State private var showProcessPicker = false
    @State private var isWindowVisible = false

    var body: some View {
        VStack(spacing: 7) {
            ScopeHeader(store: store) {
                Button("FLOAT", action: onPopOut)
                    .buttonStyle(ScopePushButtonStyle())
                    .help("弹出悬浮窗")

                if !store.requiresUnfreeze {
                    Button("PWR") { NSApplication.shared.terminate(nil) }
                        .buttonStyle(ScopePushButtonStyle())
                        .help("退出 PulseKey")
                }
            }
            .layoutPriority(1)

            ScopeDisplay(store: store, isVisible: isWindowVisible)
                .layoutPriority(1)

            ScopeKeyBank(options: PulseKeyTab.allCases, selection: selectedTab,
                         onSelect: { selectedTab = $0 }) { tab in
                Text(tab.rawValue).help(tab.help)
            }
            .accessibilityLabel("Console mode")
            .layoutPriority(1)

            Group {
                switch selectedTab {
                case .live:
                    LiveConsoleView(store: store, isVisible: isWindowVisible)
                case .agents:
                    AgentsTabView(store: store, showProcessPicker: $showProcessPicker)
                case .guardRules:
                    GuardTabView(store: store)
                case .hardware:
                    HardwareTabView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .modifier(ScopeChassis())
        // Keep the menu-bar window size independent of the active tab and the trace count.
        .frame(width: 468, height: Self.chassisHeight, alignment: .top)
        .background(PopoverWindowVisibility { isWindowVisible = $0 })
        .onChange(of: isWindowVisible && selectedTab == .live) { _, visible in
            store.setConsoleVisible(visible, on: .popover)
        }
        .onChange(of: isWindowVisible && selectedTab == .agents && showProcessPicker) { _, visible in
            store.setProcessPickerVisible(visible)
        }
        .onDisappear {
            store.setConsoleVisible(false, on: .popover)
            store.setProcessPickerVisible(false)
        }
    }
}

struct ScopeHeader<Actions: View>: View {
    let store: PulseKeyStore
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                ScopeNameplate()

                HStack(spacing: 5) {
                    ScopePilotLamp(color: statusColor, lit: store.connectionStatus != .offline)
                    Text(store.connectionStatus.scopeLabel).scopeLegend()
                }
                .accessibilityElement(children: .combine)
                .help("PulseKey 硬件连接状态")
            }
            .fixedSize(horizontal: true, vertical: false)

            ViewThatFits(in: .horizontal) {
                ScopeVent()
                    .frame(minWidth: 24)
                    .padding(.horizontal, 12)
                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity)
            .layoutPriority(-1)

            HStack(spacing: 9) {
                actions()

                if store.requiresUnfreeze {
                    Button("UNFREEZE") { store.requestEmergencyUnfreezeWithAuth() }
                        .buttonStyle(ScopePushButtonStyle(active: true))
                        .help("使用 Touch ID 或密码应急解冻")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var statusColor: Color {
        switch store.connectionStatus {
        case .connected: ScopePalette.connected
        case .frozen: ScopePalette.readout
        case .gatePending: Color(hex: "#F23844")
        case .offline: ScopePalette.muted
        }
    }
}

private extension PulseKeyStore {
    var requiresUnfreeze: Bool { connectionStatus == .frozen || !frozenTargets.isEmpty }
}

extension HardwareConnectionStatus {
    var scopeLabel: String {
        switch self {
        case .offline: "OFFLINE"
        case .connected: "ONLINE"
        case .frozen: "FROZEN"
        case .gatePending: "GATE"
        }
    }
}

struct ScopeDisplay: View {
    let store: PulseKeyStore
    let isVisible: Bool
    var minimumTraceHeight: CGFloat = 0

    var body: some View {
        ECGStripView(
            pulse: store.latestPulse,
            laneAgentIDs: store.laneAgentIDs,
            activeGate: store.activeGate,
            isVisible: isVisible,
            isHardwareOnline: store.connectionStatus == .connected || store.connectionStatus == .gatePending,
            onFocusJump: { store.triggerFocusJump(agentID: $0) },
            onGateLocalDecision: { store.resolveActiveGateLocally($0) },
            minimumTraceHeight: minimumTraceHeight
        )
        .modifier(ScopeBezel())
    }
}

// MARK: - Agents

private struct AgentsTabView: View {
    let store: PulseKeyStore
    @Binding var showProcessPicker: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button("+ ADD APP") { showProcessPicker = true }
                    .buttonStyle(ScopePushButtonStyle(active: showProcessPicker))
                    .help("添加要监控的应用或进程")
                    .popover(isPresented: $showProcessPicker, arrowEdge: .bottom) {
                        ProcessPickerPopover(store: store)
                    }

                Spacer()

                if store.preferences.enrolledAgents.isEmpty {
                    Text("NO MONITORED APPS")
                        .scopeLegend()
                        .foregroundStyle(ScopePalette.muted)
                        .help("尚未添加监控应用")
                }
            }
            .scopeSection()

            if !store.preferences.enrolledAgents.isEmpty {
                ScopeScroll(limit: 190) {
                    VStack(spacing: 1) {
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
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "terminal").foregroundStyle(ScopePalette.muted)
                }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)

            Toggle(isOn: Binding(get: { agent.isEnabled }, set: onToggle)) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: agent.displayName).font(ScopePalette.body).lineLimit(1)
                        if let status = liveStatus {
                            Text(status.state.rawValue.uppercased()).scopeLegend()
                                .foregroundStyle(stateColor)
                        }
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(ScopePalette.muted.opacity(0.65))
                            Rectangle().fill(stateColor)
                                .frame(width: geometry.size.width * activity)
                        }
                    }
                    .frame(height: 2)
                    .accessibilityHidden(true)
                }
            }
            .toggleStyle(ScopeRockerSwitch())
            .help("启用或暂停监控此应用")

            Menu {
                Button("Exclude", systemImage: "shield.slash", action: onMoveToExclusions)
                Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis").font(ScopePalette.readoutFont)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Manage \(agent.displayName)")
            .help("管理 \(agent.displayName)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(ScopePalette.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(ScopePalette.muted.opacity(0.55)).frame(height: 1) }
    }

    private var activity: Double {
        min(max((liveStatus?.totalCPUPercent ?? 0) / 100, 0), 1)
    }

    private var stateColor: Color {
        switch liveStatus?.state ?? .idle {
        case .idle, .frozen: ScopePalette.muted
        case .running: ScopePalette.ink
        case .waiting: ScopePalette.ink
        case .error: ScopePalette.alarm
        }
    }
}

// MARK: - Guard

private struct GuardTabView: View {
    let store: PulseKeyStore
    @State private var newRuleName = ""
    @State private var newRulePattern = ""
    @State private var regexError: String?
    @State private var newExclusionName = ""
    @State private var showExclusions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScopeScroll(limit: .infinity) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(
                        get: { store.preferences.unplugSoftFreezeEnabled },
                        set: { store.setUnplugSoftFreeze($0) }
                    )) {
                        Text("UNPLUG FREEZE").scopeLegend()
                    }
                    .toggleStyle(ScopeRockerSwitch())
                    .help("拔出 PulseKey 时软冻结受监控进程")
                    .scopeSection()

                    rules

                    DisclosureGroup(isExpanded: $showExclusions) {
                        exclusionList.padding(.top, 5)
                    } label: {
                        Text("EXCLUSIONS").scopeLegend()
                    }
                    .help("管理用户排除项，查看系统保护进程")
                    .scopeSection()
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button("EMERGENCY UNFREEZE") { store.requestEmergencyUnfreezeWithAuth() }
                    .buttonStyle(ScopePushButtonStyle())
                    .help("使用 Touch ID 或密码应急解冻")
            }
            .layoutPriority(1)
        }
    }

    private var rules: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("HIGH-RISK RULES").scopeLegend()
                .help("启用指定操作的硬件签核规则")

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                GridRow {
                    presetSwitch(.destructiveDelete, "DISK / FILE ERASE")
                    presetSwitch(.forcePush, "HISTORY REWRITE")
                }
                GridRow {
                    presetSwitch(.sensitiveCredentials, "CREDENTIAL ACCESS")
                    presetSwitch(.remoteScriptExec, "REMOTE SCRIPT")
                }
            }

            ForEach(store.preferences.customRules) { rule in
                HStack(spacing: 7) {
                    Toggle(isOn: Binding(
                        get: { rule.isEnabled },
                        set: { store.toggleCustomRule(rule.id, enabled: $0) }
                    )) {
                        HStack(spacing: 6) {
                            Text(verbatim: rule.name).font(ScopePalette.body).lineLimit(1)
                            Text(verbatim: rule.pattern)
                                .font(ScopePalette.readoutFont)
                                .foregroundStyle(ScopePalette.muted)
                                .lineLimit(1)
                        }
                    }
                    .toggleStyle(ScopeRockerSwitch())
                    .help(rule.pattern)

                    Button("–") { store.removeCustomRule(rule.id) }
                        .buttonStyle(ScopePushButtonStyle())
                        .help("移除规则 \(rule.name)")
                        .accessibilityLabel("Remove rule \(rule.name)")
                }
            }

            HStack(spacing: 6) {
                TextField("NAME", text: $newRuleName)
                    .textFieldStyle(.plain).scopeField().frame(width: 82)
                    .help("规则名")
                TextField("REGEX", text: $newRulePattern)
                    .textFieldStyle(.plain).scopeField()
                    .help("正则表达式")
                Button("ADD RULE") {
                    regexError = store.addCustomRule(name: newRuleName, pattern: newRulePattern)
                    if regexError == nil {
                        newRuleName = ""
                        newRulePattern = ""
                    }
                }
                .buttonStyle(ScopePushButtonStyle())
                .help("添加自定义高危规则")
            }

            if let regexError {
                Text(verbatim: regexError)
                    .font(ScopePalette.body)
                    .foregroundStyle(ScopePalette.alarm)
            }
        }
        .scopeSection()
    }

    private func presetSwitch(_ preset: PresetRuleID, _ title: String) -> some View {
        Toggle(isOn: Binding(
            get: { store.preferences.enabledPresetRuleIDs.contains(preset) },
            set: { store.togglePresetRule(preset, enabled: $0) }
        )) {
            Text(title).scopeLegend()
        }
        .toggleStyle(ScopeRockerSwitch())
        .help(preset.displayName)
    }

    private var exclusionList: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                TextField("PROCESS NAME", text: $newExclusionName)
                    .textFieldStyle(.plain).scopeField()
                    .help("要排除的进程名")
                Button("ADD") {
                    store.addUserExclusion(processName: newExclusionName)
                    newExclusionName = ""
                }
                .buttonStyle(ScopePushButtonStyle())
                .help("添加到排除列表")
            }

            ForEach(store.preferences.userExclusions) { item in
                HStack {
                    Text(verbatim: item.processName).font(ScopePalette.readoutFont)
                    Spacer()
                    Button("–") { store.removeUserExclusion(item.id) }
                        .buttonStyle(ScopePushButtonStyle())
                        .help("移除排除项 \(item.processName)")
                        .accessibilityLabel("Remove exclusion \(item.processName)")
                }
            }

            Text(verbatim: store.systemProtectedNames.joined(separator: ", "))
                .font(ScopePalette.readoutFont)
                .foregroundStyle(ScopePalette.muted)
                .help("系统保护进程")
        }
    }
}

// MARK: - Device

private struct HardwareTabView: View {
    let store: PulseKeyStore
    @State private var welcomeDraft: String
    @State private var welcomeSaveFailed = false

    init(store: PulseKeyStore) {
        self.store = store
        _welcomeDraft = State(initialValue: store.preferences.hardware.welcomeMessage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ScopeScroll(limit: .infinity) {
                VStack(spacing: 5) {
                    portControls
                    HStack(alignment: .top, spacing: 5) {
                        knobControls
                        switchControls
                    }
                    welcomeControls
                }
            }

            HStack(spacing: 6) {
                Text("SELF-TEST").scopeLegend()
                    .help("用模拟信号检查心电显示和闸门")
                Spacer(minLength: 4)
                Button("PEAK") { store.triggerPeakTest() }
                    .help("测试峰值")
                Button("2-LANE") { store.triggerDualLaneTest() }
                    .help("预览 HYD + SOL，持续 8 秒")
                Button("GATE") { store.triggerGateSelfTest() }
                    .help("测试高危闸门")
            }
            .buttonStyle(ScopePushButtonStyle())
            .scopeSection()
            .layoutPriority(1)
        }
    }

    private var knobControls: some View {
        let hardware = store.preferences.hardware
        return HStack(spacing: 8) {
            ScopeRotaryKnob(title: "BRIGHTNESS", unit: "%", value: hardware.brightness,
                            range: 10...100, step: 5, onChange: store.updateBrightness)
                .help("调节屏幕亮度。可上下拖动旋钮中心，沿边缘旋转，或使用方向键。")
            ScopeRotaryKnob(title: "HOLD TIME", unit: " MS", value: hardware.holdDurationMs,
                            range: 500...2500, step: 100, onChange: store.updateHoldDurationMs)
                .help("调节长按签核时长。可上下拖动旋钮中心，沿边缘旋转，或使用方向键。")
        }
        .scopeSection()
    }

    private var switchControls: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: Binding(
                get: { store.preferences.hardware.rgbEnabled },
                set: { store.updateRGBEnabled($0) }
            )) {
                Text("RGB LED").scopeLegend()
            }
            .help("开关 RGB 心跳灯")

            Toggle(isOn: Binding(
                get: { store.preferences.hardware.audioBeepEnabled },
                set: { store.updateAudioBeepEnabled($0) }
            )) {
                Text("BEEP").scopeLegend()
            }
            .help("开关心跳音效")

            Button("TEST") { store.previewHeartbeatSound() }
                .buttonStyle(ScopePushButtonStyle())
                .help("播放一次监护哔声")
        }
        .toggleStyle(ScopeRockerSwitch())
        .frame(width: 105, height: 96, alignment: .leading)
        .scopeSection()
    }

    private var welcomeControls: some View {
        let hasChanges = welcomeDraft != store.preferences.hardware.welcomeMessage
        return HStack(spacing: 6) {
            Text(welcomeSaveFailed ? "SAVE FAILED" : "BOOT MSG")
                .scopeLegend()
                .foregroundStyle(welcomeSaveFailed ? ScopePalette.alarm : ScopePalette.ink)
                .fixedSize()
                .help(welcomeSaveFailed ? "无法保存开机欢迎语" : "开机欢迎语")
            TextField("EMPTY = OFF", text: Binding(
                get: { welcomeDraft },
                set: {
                    welcomeDraft = ProtocolSanitizer.truncateASCII($0, maxChars: 48)
                    welcomeSaveFailed = false
                }
            ))
            .textFieldStyle(.plain)
            .scopeField()
            .accessibilityLabel("Boot message")
            .help("最多 48 个可打印 ASCII 字符。留空关闭欢迎屏。")
            .onSubmit {
                if hasChanges { saveWelcomeMessage() }
            }
            Button("SAVE", action: saveWelcomeMessage)
                .buttonStyle(ScopePushButtonStyle(active: hasChanges))
                .help("保存开机欢迎语")
                .disabled(!hasChanges)
        }
        .scopeSection()
    }

    private func saveWelcomeMessage() {
        welcomeSaveFailed = !store.updateWelcomeMessage(welcomeDraft)
    }

    private var portControls: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("PORT").scopeLegend().help("PulseKey 串口")
                if store.availablePorts.isEmpty {
                    Text(verbatim: store.connectedPortPath ?? "NO DEVICE")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .scopeField()
                } else {
                    Menu {
                        ForEach(store.availablePorts) { port in
                            Button {
                                store.connectPort(port.path)
                            } label: {
                                if port.path == store.connectedPortPath {
                                    Label(port.displayName, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: port.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: store.connectedPortPath ?? "SELECT DEVICE")
                                .font(ScopePalette.readoutFont)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 3)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .scopeField()
                    .accessibilityLabel("Select serial port")
                    .accessibilityValue(store.connectedPortPath ?? "No port selected")
                    .help("选择串口")
                }

                Button("SCAN") { store.refreshPorts() }
                    .buttonStyle(ScopePushButtonStyle())
                    .help("重新扫描串口")

                if store.connectedPortPath != nil {
                    Button("DISCONNECT") { store.disconnectPort() }
                        .buttonStyle(ScopePushButtonStyle())
                        .help("断开串口")
                }
            }

            if let mac = store.deviceMAC {
                HStack(spacing: 10) {
                    Text("MAC \(mac)")
                    if let fw = store.firmwareVersion { Text("FW \(fw)").lineLimit(1) }
                    if let fps = store.boardFPS { Text("\(fps) FPS").fixedSize() }
                }
                .font(ScopePalette.readoutFont)
                .foregroundStyle(ScopePalette.muted)
                .help("设备地址、固件版本和显示帧率")
            }
        }
        .scopeSection()
    }
}
