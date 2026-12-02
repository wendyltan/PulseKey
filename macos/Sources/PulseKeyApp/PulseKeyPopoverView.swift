import AppKit
import PulseKeyCore
import SwiftUI

private enum PulseKeyTab: String, CaseIterable {
    case live = "LIVE"
    case agents = "AGENTS"
    case guardRules = "GUARD"
    case hardware = "HW"
}

struct PulseKeyPopoverView: View {
    private static let chassisHeight: CGFloat = 640

    let store: PulseKeyStore
    let onPopOut: () -> Void
    @State private var selectedTab: PulseKeyTab = .live
    @State private var showProcessPicker = false
    @State private var isWindowVisible = false

    var body: some View {
        VStack(spacing: 8) {
            ScopeHeader(store: store) {
                Button(action: onPopOut) {
                    Image(systemName: "macwindow.on.rectangle")
                }
                .buttonStyle(ScopeKeyStyle())
                .help("弹出悬浮窗")
                .accessibilityLabel("弹出悬浮窗")

                Button { NSApplication.shared.terminate(nil) } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(ScopeKeyStyle())
                .help("退出 PulseKey")
                .accessibilityLabel("退出 PulseKey")
            }

            ScopeDisplay(store: store, isVisible: isWindowVisible)

            ScopeKeyBank(options: PulseKeyTab.allCases, selection: selectedTab,
                         onSelect: { selectedTab = $0 }) { tab in
                Text(tab.rawValue)
            }
            .accessibilityLabel("面板模式")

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
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .scopeWell(cornerRadius: 8)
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
        HStack(spacing: 8) {
            Text("PulseKey")
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .tracking(-0.65)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 5, height: 5)
                    .shadow(color: statusColor.opacity(0.5), radius: 3)
                Text(store.connectionStatus.badgeLabel)
                    .font(ScopePalette.silk)
                    .foregroundStyle(statusColor)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 2)

            if store.connectionStatus == .frozen || !store.frozenTargets.isEmpty {
                Button { store.requestEmergencyUnfreezeWithAuth() } label: {
                    Label("解冻", systemImage: "touchid")
                }
                .buttonStyle(ScopeKeyStyle(active: true, tint: ScopePalette.amber))
            }

            actions()
        }
    }

    private var statusColor: Color {
        switch store.connectionStatus {
        case .connected: ScopePalette.connected
        case .frozen: ScopePalette.amber
        case .gatePending: ScopePalette.alarm
        case .offline: ScopePalette.muted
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
    }
}

// MARK: - Agents

private struct AgentsTabView: View {
    let store: PulseKeyStore
    @Binding var showProcessPicker: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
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

            HStack {
                Button { showProcessPicker = true } label: {
                    Label("添加进程 / 应用", systemImage: "plus")
                }
                .buttonStyle(ScopeKeyStyle(active: store.preferences.enrolledAgents.isEmpty || showProcessPicker))
                .popover(isPresented: $showProcessPicker, arrowEdge: .bottom) {
                    ProcessPickerPopover(store: store)
                }

                Spacer()

                if store.preferences.enrolledAgents.isEmpty {
                    Text("未添加进程")
                        .font(ScopePalette.body)
                        .foregroundStyle(ScopePalette.muted)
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
                        Text(agent.displayName).lineLimit(1)
                        if let status = liveStatus {
                            Text(status.state.rawValue.uppercased())
                                .font(ScopePalette.silk)
                                .foregroundStyle(stateColor)
                        }
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(ScopePalette.edge.opacity(0.65))
                            Rectangle().fill(stateColor)
                                .frame(width: geometry.size.width * activity)
                        }
                    }
                    .frame(height: 2)
                    .accessibilityHidden(true)
                }
            }
            .toggleStyle(ScopeToggleStyle())

            Menu {
                Button("移入排除列表", systemImage: "shield.slash", action: onMoveToExclusions)
                Button("移除", systemImage: "trash", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis").font(ScopePalette.silk)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("管理 \(agent.displayName)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(ScopePalette.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(ScopePalette.edge.opacity(0.55)).frame(height: 1) }
    }

    private var activity: Double {
        min(max((liveStatus?.totalCPUPercent ?? 0) / 100, 0), 1)
    }

    private var stateColor: Color {
        switch liveStatus?.state ?? .idle {
        case .idle, .frozen: ScopePalette.muted
        case .running: ScopePalette.amber
        case .waiting: ScopePalette.amber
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
        ScopeScroll(limit: 285) {
            VStack(alignment: .leading, spacing: 7) {
                Toggle("拔出即软冻结 (SIGSTOP / SIGCONT)", isOn: Binding(
                    get: { store.preferences.unplugSoftFreezeEnabled },
                    set: { store.setUnplugSoftFreeze($0) }
                ))
                .toggleStyle(ScopeToggleStyle())

                Rectangle().fill(ScopePalette.edge).frame(height: 1)

                VStack(spacing: 1) {
                    ForEach(PresetRuleID.allCases) { preset in
                        Toggle(preset.displayName, isOn: Binding(
                            get: { store.preferences.enabledPresetRuleIDs.contains(preset) },
                            set: { store.togglePresetRule(preset, enabled: $0) }
                        ))
                        .toggleStyle(ScopeToggleStyle())
                    }

                    ForEach(store.preferences.customRules) { rule in
                        HStack(spacing: 8) {
                            Toggle(isOn: Binding(
                                get: { rule.isEnabled },
                                set: { store.toggleCustomRule(rule.id, enabled: $0) }
                            )) {
                                HStack(spacing: 6) {
                                    Text(rule.name).lineLimit(1)
                                    Text(rule.pattern)
                                        .font(ScopePalette.silk)
                                        .foregroundStyle(ScopePalette.muted)
                                        .lineLimit(1)
                                        .help(rule.pattern)
                                }
                            }
                            .toggleStyle(ScopeToggleStyle())

                            Button { store.removeCustomRule(rule.id) } label: {
                                Image(systemName: "minus")
                            }
                            .buttonStyle(ScopeKeyStyle())
                            .accessibilityLabel("移除规则 \(rule.name)")
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("规则名", text: $newRuleName).textFieldStyle(.plain)
                        .scopeField().frame(width: 82)
                    TextField("正则表达式", text: $newRulePattern).textFieldStyle(.plain)
                        .scopeField().font(.system(.body, design: .monospaced))
                    Button("添加规则") {
                        regexError = store.addCustomRule(name: newRuleName, pattern: newRulePattern)
                        if regexError == nil {
                            newRuleName = ""
                            newRulePattern = ""
                        }
                    }
                    .buttonStyle(ScopeKeyStyle())
                }

                if let regexError {
                    Text(regexError).font(ScopePalette.body).foregroundStyle(ScopePalette.alarm)
                }

                DisclosureGroup("安全排除列表", isExpanded: $showExclusions) {
                    exclusionList.padding(.top, 5)
                }
                .font(ScopePalette.body)

                Button { store.requestEmergencyUnfreezeWithAuth() } label: {
                    Label("Touch ID / 密码应急解冻", systemImage: "touchid")
                }
                .buttonStyle(ScopeKeyStyle(tint: ScopePalette.amber))
            }
            .padding(.trailing, 2)
        }
    }

    private var exclusionList: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                TextField("进程名", text: $newExclusionName).textFieldStyle(.plain).scopeField()
                Button("加入") {
                    store.addUserExclusion(processName: newExclusionName)
                    newExclusionName = ""
                }
                .buttonStyle(ScopeKeyStyle())
            }

            ForEach(store.preferences.userExclusions) { item in
                HStack {
                    Text(item.processName).font(ScopePalette.silk)
                    Spacer()
                    Button { store.removeUserExclusion(item.id) } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(ScopeKeyStyle())
                    .accessibilityLabel("移除排除项 \(item.processName)")
                }
            }

            Text(store.systemProtectedNames.joined(separator: ", "))
                .font(ScopePalette.silk)
                .foregroundStyle(ScopePalette.muted)
        }
    }
}

// MARK: - Hardware

private struct HardwareTabView: View {
    let store: PulseKeyStore
    @State private var welcomeDraft: String
    @State private var welcomeSaveFailed = false

    init(store: PulseKeyStore) {
        self.store = store
        _welcomeDraft = State(initialValue: store.preferences.hardware.welcomeMessage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ScopeScroll(limit: 262) { settings }
            Rectangle().fill(ScopePalette.edge).frame(height: 1)
            HStack(spacing: 6) {
                Text("自检")
                    .font(ScopePalette.silk)
                    .foregroundStyle(ScopePalette.muted)
                Spacer()
                Button("峰值") { store.triggerPeakTest() }
                    .help("测试峰值")
                    .accessibilityLabel("测试峰值")
                Button("双轨") { store.triggerDualLaneTest() }
                    .help("预览 HYD + SOL，持续 8 秒")
                    .accessibilityLabel("测试双轨心电")
                Button("闸门") { store.triggerGateSelfTest() }
                    .help("测试高危闸门")
                    .accessibilityLabel("测试高危闸门")
            }
            .buttonStyle(ScopeKeyStyle())
            .layoutPriority(1)
        }
    }

    private var settings: some View {
        let hardware = store.preferences.hardware
        return VStack(alignment: .leading, spacing: 6) {
            portControls

            if let mac = store.deviceMAC {
                HStack(spacing: 10) {
                    Text("MAC \(mac)")
                    if let fw = store.firmwareVersion { Text("FW \(fw)") }
                    if let fps = store.boardFPS { Text("\(fps) FPS") }
                }
                .font(ScopePalette.silk)
                .foregroundStyle(ScopePalette.muted)
            }

            ScopeFader(title: "屏幕亮度", unit: "%", value: hardware.brightness,
                       range: 10...100, step: 5, onChange: store.updateBrightness)

            ScopeFader(title: "长按签核时长", unit: " ms", value: hardware.holdDurationMs,
                       range: 500...2500, step: 100, onChange: store.updateHoldDurationMs)

            HStack(spacing: 14) {
                Toggle("RGB 心跳灯", isOn: Binding(
                    get: { store.preferences.hardware.rgbEnabled },
                    set: { store.updateRGBEnabled($0) }
                ))
                Toggle("心跳音效", isOn: Binding(
                    get: { store.preferences.hardware.audioBeepEnabled },
                    set: { store.updateAudioBeepEnabled($0) }
                ))
                Button("试听") { store.previewHeartbeatSound() }
                    .buttonStyle(ScopeKeyStyle())
                    .help("播放一次监护哔声")
            }
            .toggleStyle(ScopeToggleStyle())

            welcomeControls
        }
        .padding(.trailing, 2)
    }

    private var welcomeControls: some View {
        let hasChanges = welcomeDraft != store.preferences.hardware.welcomeMessage
        return HStack(spacing: 6) {
            Text(welcomeSaveFailed ? "欢迎语保存失败" : "开机欢迎语")
                .font(ScopePalette.body)
                .foregroundStyle(welcomeSaveFailed ? ScopePalette.alarm : ScopePalette.ink)
            TextField("留空关闭欢迎屏", text: Binding(
                get: { welcomeDraft },
                set: {
                    welcomeDraft = ProtocolSanitizer.truncateASCII($0, maxChars: 48)
                    welcomeSaveFailed = false
                }
            ))
            .textFieldStyle(.plain)
            .scopeField()
            .accessibilityLabel("开机欢迎语")
            .help("最多 48 个可打印 ASCII 字符。留空关闭欢迎屏。")
            .onSubmit {
                if hasChanges { saveWelcomeMessage() }
            }
            Button("保存", action: saveWelcomeMessage)
                .buttonStyle(ScopeKeyStyle(active: hasChanges))
                .disabled(!hasChanges)
        }
    }

    private func saveWelcomeMessage() {
        welcomeSaveFailed = !store.updateWelcomeMessage(welcomeDraft)
    }

    private var portControls: some View {
        HStack(spacing: 6) {
            Text("串口").font(ScopePalette.body)
            if store.availablePorts.isEmpty {
                Text(store.connectedPortPath ?? "未发现设备")
                    .font(ScopePalette.silk)
                    .foregroundStyle(ScopePalette.muted)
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
                                Text(port.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(store.connectedPortPath ?? "选择设备")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.down")
                    }
                    .font(ScopePalette.silk)
                    .scopeField()
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel("选择串口")
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button { store.refreshPorts() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(ScopeKeyStyle())
            .help("重新扫描串口")
            .accessibilityLabel("重新扫描串口")

            if store.connectedPortPath != nil {
                Button("断开") { store.disconnectPort() }.buttonStyle(ScopeKeyStyle())
            }
        }
    }
}
