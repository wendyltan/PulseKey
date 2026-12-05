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
    private static let chassisHeight: CGFloat = 672

    let store: PulseKeyStore
    let onPopOut: () -> Void
    @State private var selectedTab: PulseKeyTab = .live
    @State private var showProcessPicker = false
    @State private var isWindowVisible = false

    var body: some View {
        VStack(spacing: 9) {
            ScopeHeader(store: store) {
                Button("FLOAT", action: onPopOut)
                    .buttonStyle(ScopePushButtonStyle())
                    .help("弹出悬浮窗")

                if !store.requiresUnfreeze {
                    Button("PWR") { NSApplication.shared.terminate(nil) }
                        .buttonStyle(ScopePushButtonStyle(dark: true))
                        .help("退出 PulseKey")
                }
            }
            .layoutPriority(1)

            VStack(spacing: 6) {
                ScopeDisplay(store: store, isVisible: isWindowVisible)

                ScopeKeyBank(options: PulseKeyTab.allCases, selection: selectedTab,
                             onSelect: { selectedTab = $0 }) { tab in
                    Text(tab.rawValue).help(tab.help)
                }
                .accessibilityLabel("Console mode")
            }
            .modifier(ScopeBezel())
            .layoutPriority(1)

            ScopeVent(banks: 4)
                .padding(.horizontal, 7)
                .layoutPriority(1)

            Group {
                switch selectedTab {
                case .live:
                    VStack(spacing: 8) {
                        LiveConsoleView(store: store, isVisible: isWindowVisible)
                        HStack(spacing: 7) {
                            ScopeVent().padding(.trailing, 6)
                            Button("JUMP FOCUS") { store.triggerFocusJump() }
                                .help("跳转到优先处理的应用")
                        }
                        .buttonStyle(ScopePushButtonStyle())
                        .layoutPriority(1)
                    }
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
        HStack(spacing: 10) {
            ScopeNameplate()
            Text("UNIT PK-01")
                .font(ScopePalette.microLegend)
                .tracking(0.6)
                .foregroundStyle(ScopePalette.muted)
                .shadow(color: ScopePalette.ivory.opacity(0.75), radius: 0, y: 0.5)
                .fixedSize()
                .accessibilityHidden(true)
            Spacer(minLength: 4)

            HStack(spacing: 6) {
                ScopePilotLamp(signal: statusSignal)
                Text(store.connectionStatus.scopeLabel).scopeLegend()
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            .help("PulseKey 硬件连接状态")

            HStack(spacing: 7) {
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

    private var statusSignal: ScopeSignal {
        switch store.connectionStatus {
        case .connected: .green
        case .frozen: .amber
        case .gatePending: .red
        case .offline: .off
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
    var traceHeight: CGFloat = 198

    var body: some View {
        ECGStripView(
            pulse: store.latestPulse,
            laneAgentIDs: store.laneAgentIDs,
            laneModelLabels: store.laneModelLabels,
            activeGate: store.activeGate,
            isVisible: isVisible,
            isHardwareOnline: store.connectionStatus == .connected || store.connectionStatus == .gatePending,
            onFocusJump: { store.triggerFocusJump(agentID: $0) },
            onGateLocalDecision: { store.resolveActiveGateLocally($0) },
            // The gate's taller deny button adds 5 points to the CRT footer.
            minimumTraceHeight: traceHeight - (store.activeGate == nil ? 0 : 5)
        )
        .padding(6)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(.linearGradient(colors: [ScopePalette.shadow, Color(hex: "#322217"),
                                              Color(hex: "#735438")],
                                      startPoint: .top, endPoint: .bottom))
        }
    }
}

// MARK: - Agents

private struct AgentsTabView: View {
    let store: PulseKeyStore
    @Binding var showProcessPicker: Bool

    var body: some View {
        let agents = store.preferences.enrolledAgents
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("MONITORED CHANNELS (\(agents.count))").scopeLegend()
                Spacer()
                Button("+ ADD APP") { showProcessPicker = true }
                    .buttonStyle(ScopePushButtonStyle(active: showProcessPicker))
                    .help("添加要监控的应用或进程")
                    .popover(isPresented: $showProcessPicker, arrowEdge: .bottom) {
                        ProcessPickerPopover(store: store)
                    }
            }

            Group {
                if agents.isEmpty {
                    VStack(spacing: 7) {
                        Text("NO CHANNELS PATCHED").scopeLegend()
                        Text("Use + ADD APP to select an app to monitor.")
                            .font(ScopePalette.stencil)
                            .foregroundStyle(ScopePalette.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(agents) { agent in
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
                        .padding(5)
                    }
                }
            }
            .background {
                let tray = RoundedRectangle(cornerRadius: 5)
                tray.fill(.linearGradient(colors: [Color(hex: "#AC9D81"), ScopePalette.panel],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay {
                        tray.strokeBorder(.linearGradient(colors: [ScopePalette.muted, ScopePalette.puttyLight],
                                                          startPoint: .top, endPoint: .bottom))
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
        let signal = stateSignal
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
                        Text(verbatim: agent.displayName)
                            .scopeListTitle()
                            .layoutPriority(1)
                        Spacer(minLength: 3)
                        ScopePilotLamp(signal: signal, diameter: 11)
                        Text(statusLabel)
                            .font(ScopePalette.keyLegend)
                            .foregroundStyle(ScopePalette.muted)
                            .fixedSize()
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(signal.color.opacity(0.28))
                            Capsule().fill(signal.color)
                                .frame(width: geometry.size.width * activity)
                        }
                    }
                    .frame(height: 3)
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
        .padding(.vertical, 4)
        .background {
            let strip = RoundedRectangle(cornerRadius: 3)
            strip.fill(.linearGradient(colors: [Color(hex: "#E1D6BD"), ScopePalette.panel],
                                       startPoint: .top, endPoint: .bottom))
                .shadow(color: ScopePalette.shadow.opacity(0.5), radius: 0.6, y: 1)
        }
    }

    private var activity: Double {
        min(max((liveStatus?.totalCPUPercent ?? 0) / 100, 0), 1)
    }

    private var statusLabel: String {
        guard agent.isEnabled else { return "PAUSED" }
        return liveStatus?.state.rawValue.uppercased() ?? "OFFLINE"
    }

    private var stateSignal: ScopeSignal {
        guard agent.isEnabled else { return .amber }
        return switch liveStatus?.state {
        case .running: .green
        case .waiting, .frozen: .amber
        case .error: .red
        case .idle, nil: .off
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
    private enum Drawer: String, CaseIterable {
        case rules = "CUSTOM RULES"
        case exclusions = "EXCLUSIONS"
    }

    @State private var drawer: Drawer = .rules

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 12) {
                Toggle(isOn: Binding(
                    get: { store.preferences.unplugSoftFreezeEnabled },
                    set: { store.setUnplugSoftFreeze($0) }
                )) {
                    Text("UNPLUG FREEZE").scopeLegend().fixedSize()
                }
                .toggleStyle(ScopeRockerSwitch())
                .fixedSize(horizontal: true, vertical: false)
                .help("拔出 PulseKey 时软冻结受监控进程")

                Spacer(minLength: 6)
                Button("EMERGENCY UNFREEZE") { store.requestEmergencyUnfreezeWithAuth() }
                    .buttonStyle(ScopePushButtonStyle(active: store.requiresUnfreeze))
                    .help("使用 Touch ID 或密码应急解冻")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .scopePanel()
            .layoutPriority(1)

            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    presetSwitch(.destructiveDelete, "DISK ERASE")
                    presetSwitch(.forcePush, "HISTORY REWRITE")
                }
                Rectangle().fill(ScopePalette.muted.opacity(0.35)).frame(height: 1)
                HStack(spacing: 16) {
                    presetSwitch(.sensitiveCredentials, "CREDENTIALS")
                    presetSwitch(.remoteScriptExec, "REMOTE SCRIPT")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 2)
            .scopePanel()
            .layoutPriority(1)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("High-risk rules")

            VStack(spacing: 4) {
                ScopeKeyBank(options: Drawer.allCases, selection: drawer, tall: false,
                             onSelect: { drawer = $0 }) { section in
                    Text(section.rawValue)
                }
                .layoutPriority(1)

                if drawer == .rules {
                    ruleDrawer
                } else {
                    exclusionDrawer
                }
            }
        }
    }

    private var ruleDrawer: some View {
        VStack(spacing: 3) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if store.preferences.customRules.isEmpty {
                        Text("NO CUSTOM RULES")
                            .font(ScopePalette.readoutFont)
                            .foregroundStyle(ScopePalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                    }
                    customRuleRows
                }
            }
            ruleEntry
                .layoutPriority(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .scopePanel()
    }

    private var customRuleRows: some View {
        ForEach(store.preferences.customRules) { rule in
            HStack(spacing: 7) {
                Toggle(isOn: Binding(
                    get: { rule.isEnabled },
                    set: { store.toggleCustomRule(rule.id, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: rule.name).scopeListTitle()
                        Text(verbatim: rule.pattern)
                            .font(ScopePalette.readoutFont)
                            .foregroundStyle(ScopePalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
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
    }

    private var ruleEntry: some View {
        VStack(alignment: .leading, spacing: 3) {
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
                    .scopeListTitle()
                    .foregroundStyle(ScopePalette.alarm)
                    .help(regexError)
            }
        }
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

    private var exclusionDrawer: some View {
        VStack(spacing: 3) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.preferences.userExclusions) { item in
                        HStack {
                            Text(verbatim: item.processName)
                                .scopeListTitle()
                            Spacer()
                            Button("–") { store.removeUserExclusion(item.id) }
                                .buttonStyle(ScopePushButtonStyle())
                                .help("移除排除项 \(item.processName)")
                                .accessibilityLabel("Remove exclusion \(item.processName)")
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("SYSTEM PROTECTED").scopeLegend().fixedSize()
                        Text(verbatim: store.systemProtectedNames.joined(separator: ", "))
                            .font(ScopePalette.readoutFont)
                            .foregroundStyle(ScopePalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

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
            .layoutPriority(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .scopePanel()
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
        VStack(spacing: 7) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    VStack(spacing: 5) {
                        portControls
                        switchControls
                    }
                    .padding(.horizontal, 8)
                    .frame(width: geometry.size.width * 0.46, height: geometry.size.height)

                    Rectangle()
                        .fill(ScopePalette.muted.opacity(0.45))
                        .frame(width: 1)
                        .padding(.vertical, 8)

                    knobControls
                        .padding(.horizontal, 8)
                }
            }
            .scopePanel()

            welcomeControls
                .layoutPriority(1)

            HStack(spacing: 7) {
                ScopeVent()
                Text("SELF-TEST").scopeLegend().fixedSize()
                    .padding(.leading, 7)
                    .help("用模拟信号检查心电显示和闸门")
                Button("PEAK") { store.triggerPeakTest() }
                    .help("测试峰值")
                Button("2-LANE") { store.triggerDualLaneTest() }
                    .help("预览 HYD + SOL，持续 8 秒")
                Button("GATE") { store.triggerGateSelfTest() }
                    .help("测试高危闸门")
            }
            .buttonStyle(ScopePushButtonStyle())
            .layoutPriority(1)
        }
        .onChange(of: store.preferences.hardware.welcomeMessage) { _, message in
            welcomeDraft = message
            welcomeSaveFailed = false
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
    }

    private var switchControls: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Toggle(isOn: Binding(
                get: { store.preferences.hardware.rgbEnabled },
                set: { store.updateRGBEnabled($0) }
            )) {
                Text("RGB LED").scopeLegend()
            }
            .help("开关 RGB 心跳灯")
            Spacer(minLength: 3)

            Toggle(isOn: Binding(
                get: { store.preferences.hardware.audioBeepEnabled },
                set: { store.updateAudioBeepEnabled($0) }
            )) {
                Text("BEEP").scopeLegend()
            }
            .help("开关心跳音效")
            Spacer(minLength: 3)

            Button { store.previewHeartbeatSound() } label: {
                Text("TEST").padding(.horizontal, 2)
            }
            .buttonStyle(ScopePushButtonStyle(tall: true))
            .padding(.bottom, 7)
            .help("播放一次监护哔声")
        }
        .toggleStyle(ScopeRockerSwitch(large: true, stacked: true))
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
    }

    private func saveWelcomeMessage() {
        welcomeSaveFailed = !store.updateWelcomeMessage(welcomeDraft)
    }

    private var portControls: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text("PORT").scopeLegend().fixedSize().help("PulseKey 串口")
                Spacer(minLength: 0)
                Button("SCAN") { store.refreshPorts() }
                    .help("重新扫描串口")
                if store.connectedPortPath != nil {
                    Button("DISCONNECT") { store.disconnectPort() }
                        .help("断开串口")
                }
            }
            .buttonStyle(ScopePushButtonStyle())

            VStack(alignment: .leading, spacing: 1) {
                if store.availablePorts.isEmpty && store.connectedPortPath == nil {
                    Text("NO SERIAL PORT\nTRY DATA CABLE / DIRECT USB")
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help("Screen power only confirms 5V. Try a data-capable USB cable, another port, or direct Mac connection, then click SCAN.")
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
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .fixedSize()
                        }
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select serial port")
                    .accessibilityValue(store.connectedPortPath ?? "No port selected")
                    .help(store.connectedPortPath ?? "选择串口")
                }

                if let mac = store.deviceMAC {
                    Text("MAC \(mac)")
                    HStack(spacing: 5) {
                        if let fw = store.firmwareVersion { Text("FW \(fw)").lineLimit(1) }
                        Spacer(minLength: 0)
                        if let fps = store.boardFPS { Text("FPS \(fps)").fixedSize() }
                    }
                }
            }
            .font(ScopePalette.readoutFont)
            .foregroundStyle(ScopePalette.readout)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(height: 49, alignment: .topLeading)
            .scopeWell(cornerRadius: 4)
        }
    }
}
