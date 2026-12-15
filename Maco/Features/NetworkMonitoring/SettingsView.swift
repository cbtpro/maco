import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store: MonitorStore

    init(store: MonitorStore? = nil) {
        self.store = store ?? MonitorStore.shared
    }

    @State private var section = "targets"

    // New target form
    @State private var newTargetName = ""
    @State private var newTargetAddress = ""
    @State private var newTargetType: TargetType = .host

    // Selection & editing
    @State private var selectedTargetIDs = Set<MonitorTarget.ID>()
    @State private var editingTarget: MonitorTarget?

    // Alert rule editing
    @State private var editingRule: AlertRule?
    @State private var showingAddRule = false

    // Webhook editing
    @State private var editingWebhook: WebhookConfig?
    @State private var showingAddWebhook = false

    // Template test
    @State private var templateTestState: TestState = .idle
    enum TestState { case idle, testing, success, failure }

    var body: some View {
        DebugComponentBoundary("SettingsView") {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(L10n.tr("网络监控设置")).font(.title3.weight(.medium))
                    Picker(L10n.tr("网络设置页面"), selection: $section) {
                        Text(L10n.tr("监控目标")).tag("targets")
                        Text(L10n.tr("告警规则")).tag("rules")
                        Text(L10n.tr("通知渠道")).tag("channels")
                        Text(L10n.tr("通用设置")).tag("general")
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 480)
                    if section == "targets" { addTargetSection; targetTableSection }
                    if section == "rules" { alertRulesSection }
                    if section == "channels" { webhookSection; messageTemplateSection }
                    if section == "general" { bottomSettingsBar }
                }.padding(24)
            }
            .navigationTitle(L10n.tr("设置"))
            .sheet(isPresented: Binding(
                get: { editingTarget != nil },
                set: { if !$0 { editingTarget = nil } }
            )) {
                if let target = editingTarget {
                    EditTargetSheet(
                        target: target,
                        store: store,
                        onSave: { updated in
                            store.updateTarget(updated)
                            editingTarget = nil
                        }
                    )
                }
            }
            .sheet(isPresented: $showingAddRule) {
                AlertRuleSheet(rule: nil, store: store) { rule in
                    store.addAlertRule(rule)
                }
            }
            .sheet(item: $editingRule) { rule in
                AlertRuleSheet(rule: rule, store: store) { updated in
                    store.updateAlertRule(updated)
                }
            }
            .sheet(isPresented: $showingAddWebhook) {
                WebhookSheet(webhook: nil, store: store) { webhook in
                    store.addWebhook(webhook)
                }
            }
            .sheet(item: $editingWebhook) { webhook in
                WebhookSheet(webhook: webhook, store: store) { updated in
                    store.updateWebhook(updated)
                }
            }
        }
    }
}

// MARK: - Add Target

private extension SettingsView {
    var addTargetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("新建监控目标"))
                .font(.headline)

            HStack(spacing: 10) {
                TextField(L10n.tr("名称"), text: $newTargetName)
                    .frame(width: 140)
                    .onSubmit { tryAddTarget() }

                TextField(L10n.tr("IP / 域名 / URL"), text: $newTargetAddress)
                    .onSubmit { tryAddTarget() }

                Picker("", selection: $newTargetType) {
                    ForEach(TargetType.allCases, id: \.self) { type in
                        Text(type.label).tag(type)
                    }
                }
                .frame(width: 90)

                Button(action: tryAddTarget) {
                    Label(L10n.tr("添加"), systemImage: "plus.circle.fill")
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!canAddTarget)
            }
        }
        .macoCard(padding: 16)
    }

    var canAddTarget: Bool {
        !newTargetName.trimmingCharacters(in: .whitespaces).isEmpty
        && !newTargetAddress.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func tryAddTarget() {
        guard canAddTarget else { return }
        let name = newTargetName.trimmingCharacters(in: .whitespaces)
        let address = newTargetAddress.trimmingCharacters(in: .whitespaces)
        store.addTarget(name: name, address: address, type: newTargetType)
        newTargetName = ""
        newTargetAddress = ""
    }
}

// MARK: - Target Table

private extension SettingsView {
    var targetTableSection: some View {
        VStack(spacing: 0) {
            if store.targets.isEmpty {
                MonitoringEmptyState(
                    L10n.tr("暂无监控目标"),
                    systemImage: "target",
                    description: Text(L10n.tr("在上方添加 IP、域名或 HTTP 地址来开始监控"))
                )
                .frame(height: 120)
            } else {
                targetTable
            }
            Divider()
        }
    }

    var targetTable: some View {
        Table(store.targets, selection: $selectedTargetIDs) {
            TableColumn(L10n.tr("启用")) { target in
                Toggle("", isOn: Binding(
                    get: { target.isEnabled },
                    set: { _ in store.toggleTargetEnabled(id: target.id) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
            }
            .width(40)

            TableColumn(L10n.tr("名称")) { target in
                Text(target.name)
                    .opacity(target.isEnabled ? 1.0 : 0.5)
            }
            .width(min: 100, max: 180)

            TableColumn(L10n.tr("地址")) { target in
                Text(target.address)
                    .foregroundStyle(.secondary)
            }

            TableColumn(L10n.tr("类型")) { target in
                Text(target.type.label)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            .width(60)

            TableColumn(L10n.tr("状态")) { target in
                StatusCell(target: target)
            }
            .width(min: 80, max: 130)

            TableColumn(L10n.tr("最近检测")) { target in
                Group {
                    if let date = target.lastChecked {
                        Text(date, style: .relative)
                    } else {
                        Text("--")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .width(min: 80, max: 120)
        }
        .contextMenu(forSelectionType: MonitorTarget.ID.self) { (selectedIDs: Set<MonitorTarget.ID>) in
            contextMenuContent(selectedIDs)
        } primaryAction: { (selectedIDs: Set<MonitorTarget.ID>) in
            if selectedIDs.count == 1, let id = selectedIDs.first,
               let target = store.targets.first(where: { $0.id == id }) {
                beginEdit(target)
            }
        }
        .macoTable().frame(height: 280)
    }

    @ViewBuilder
    func contextMenuContent(_ selectedIDs: Set<MonitorTarget.ID>) -> some View {
        if selectedIDs.count == 1, let id = selectedIDs.first,
           let target = store.targets.first(where: { $0.id == id }) {
            Button(L10n.tr("编辑…")) { beginEdit(target) }
            Button(L10n.tr("删除"), role: .destructive) { store.removeTarget(id: id) }
        } else if !selectedIDs.isEmpty {
            Button(L10n.tr("删除所选"), role: .destructive) {
                store.targets.removeAll { selectedIDs.contains($0.id) }
                store.saveSettings()
            }
        }
    }

    func beginEdit(_ target: MonitorTarget) {
        editingTarget = target
    }
}

// MARK: - Alert Rules Section

private extension SettingsView {
    var alertRulesSection: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "bell.badge")
                        .foregroundStyle(.blue)
                    Text(L10n.tr("告警规则"))
                        .font(.headline)
                    Spacer()
                    Button {
                        showingAddRule = true
                    } label: {
                        Label(L10n.tr("添加规则"), systemImage: "plus")
                    }
                    .controlSize(.small)
                }

                if store.alertRules.isEmpty {
                    Text(L10n.tr("暂无告警规则，点击「添加规则」创建"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 8) {
                        ForEach(store.alertRules) { rule in
                            AlertRuleRow(
                                rule: rule,
                                store: store,
                                onEdit: { editingRule = rule },
                                onDelete: { store.removeAlertRule(id: rule.id) },
                                onToggle: { updated in
                                    store.updateAlertRule(updated)
                                }
                            )
                        }
                    }
                }
            }
            .macoCard(padding: 16)
            Divider()
        }
    }
}

// MARK: - Webhook Section

private extension SettingsView {
    var webhookSection: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "link")
                        .foregroundStyle(.orange)
                    Text(L10n.tr("通知渠道 (Webhook)"))
                        .font(.headline)
                    Spacer()
                    Button {
                        showingAddWebhook = true
                    } label: {
                        Label(L10n.tr("添加渠道"), systemImage: "plus")
                    }
                    .controlSize(.small)
                }

                if store.webhooks.isEmpty {
                    Text(L10n.tr("暂无通知渠道，支持钉钉、飞书、企业微信 Webhook"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 8) {
                        ForEach(store.webhooks) { webhook in
                            WebhookRow(
                                webhook: webhook,
                                onEdit: { editingWebhook = webhook },
                                onDelete: { store.removeWebhook(id: webhook.id) },
                                onToggle: { updated in
                                    store.updateWebhook(updated)
                                }
                            )
                        }
                    }
                }
                Text(L10n.tr("Webhook URL 以本地偏好设置明文保存；启用渠道或点击测试会向对应服务发送数据。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .macoCard(padding: 16)
            Divider()
        }
    }
}

// MARK: - Message Template Section

private extension SettingsView {
    var messageTemplateSection: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "doc.text")
                        .foregroundStyle(.purple)
                    Text(L10n.tr("消息模板"))
                        .font(.headline)
                    Spacer()
                    Button {
                        store.messageTemplate = MonitorStore.defaultTemplate
                        store.saveSettings()
                    } label: {
                        Label(L10n.tr("恢复默认"), systemImage: "arrow.counterclockwise")
                    }
                    .controlSize(.small)
                }

                Text(L10n.tr("支持变量：{{目标名称}} {{目标地址}} {{状态}} {{延迟}} {{时间}}"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                TextEditor(text: $store.messageTemplate)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 80, maxHeight: 120)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    )
                    .onChange(of: store.messageTemplate) { _ in
                        store.saveSettings()
                    }

                HStack {
                    // Preview
                    if let firstTarget = store.targets.first {
                        Text(L10n.tr("预览："))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(store.renderTemplate(forTarget: firstTarget, status: L10n.tr("在线"), latency: 42))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(3)
                    }

                    Spacer()

                    // Test button
                    HStack(spacing: 6) {
                        switch templateTestState {
                        case .testing:
                            ProgressView()
                                .controlSize(.mini)
                        case .success:
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        case .failure:
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.red)
                        case .idle:
                            EmptyView()
                        }

                        Button {
                            Task {
                                templateTestState = .testing
                                guard let target = store.targets.first else {
                                    templateTestState = .failure
                                    return
                                }
                                let ok = await store.testTemplate(target: target)
                                templateTestState = ok ? .success : .failure
                                try? await Task.sleep(for: .seconds(3))
                                templateTestState = .idle
                            }
                        } label: {
                            Label(L10n.tr("测试"), systemImage: "paperplane")
                        }
                        .disabled(templateTestState == .testing || store.webhooks.filter { $0.isEnabled }.isEmpty)
                    }
                }

                if store.webhooks.filter({ $0.isEnabled }).isEmpty {
                    Text(L10n.tr("需要先添加并启用至少一个通知渠道"))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .macoCard(padding: 16)
            Divider()
        }
    }
}

// MARK: - Bottom Settings Bar

private extension SettingsView {
    var bottomSettingsBar: some View {
        VStack(spacing: 12) {
            Text(L10n.tr("开启监控或立即检测会访问配置的目标及 223.5.5.5；主机检测使用 ICMP，可能受网络限制。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 24) {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("间隔"))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $store.checkInterval) {
                        Text("10s").tag(TimeInterval(10))
                        Text("30s").tag(TimeInterval(30))
                        Text("1m").tag(TimeInterval(60))
                        Text("5m").tag(TimeInterval(300))
                        Text("10m").tag(TimeInterval(600))
                    }
                    .frame(width: 70)
                    .onChange(of: store.checkInterval) { _ in
                        store.restartTimer()
                        store.saveSettings()
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "gauge")
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("延迟阈值"))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $store.highLatencyThresholdMs) {
                        Text("100ms").tag(Double(100))
                        Text("200ms").tag(Double(200))
                        Text("500ms").tag(Double(500))
                        Text("1000ms").tag(Double(1000))
                    }
                    .frame(width: 80)
                    .onChange(of: store.highLatencyThresholdMs) { _ in
                        store.saveSettings()
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "bell")
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("通知节流"))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $store.notificationThrottleSec) {
                        Text("30s").tag(TimeInterval(30))
                        Text("1m").tag(TimeInterval(60))
                        Text("5m").tag(TimeInterval(300))
                        Text("10m").tag(TimeInterval(600))
                    }
                    .frame(width: 70)
                    .onChange(of: store.notificationThrottleSec) { _ in
                        store.saveSettings()
                    }
                }

                Spacer()
            }

            HStack(spacing: 24) {
                LaunchAtLoginSettings()

                Toggle(L10n.tr("定时监控"), isOn: Binding(
                    get: { store.isMonitoringEnabled },
                    set: { enabled in
                        if enabled {
                            store.startMonitoring()
                        } else {
                            store.stopMonitoring()
                        }
                    }
                ))
                .toggleStyle(.switch)

                Spacer()

                Button {
                    Task { await store.runChecks(force: true) }
                } label: {
                    Label(L10n.tr("立即检测"), systemImage: "arrow.clockwise")
                }
                .disabled(store.isChecking)

                if store.isChecking {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

// MARK: - Status Cell

private struct StatusCell: View {
    let target: MonitorTarget

    var body: some View {
        DebugComponentBoundary("StatusCell") {
            Group {
                if !target.isEnabled {
                    HStack(spacing: 4) {
                        Image(systemName: "pause.circle")
                            .foregroundStyle(.secondary)
                        Text(L10n.tr("已禁用"))
                            .foregroundStyle(.secondary)
                    }
                } else if target.isOnline == nil {
                    HStack(spacing: 4) {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(.gray)
                        Text(L10n.tr("未检测"))
                            .foregroundStyle(.secondary)
                    }
                } else if target.isOnline! {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        if let latency = target.latencyMs {
                            Text("\(String(format: "%.0f", latency))ms")
                                .monospacedDigit()
                        }
                    }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                        Text(L10n.tr("离线"))
                            .foregroundStyle(.red)
                    }
                }
            }
            .font(.caption)
        }
    }
}

// MARK: - Edit Target Sheet

struct EditTargetSheet: View {
    let target: MonitorTarget
    let onSave: (MonitorTarget) -> Void

    @State private var name: String
    @State private var address: String
    @State private var type: TargetType

    // Per-target config overrides
    @State private var hasIntervalOverride: Bool
    @State private var intervalOverride: TimeInterval
    @State private var hasLatencyOverride: Bool
    @State private var latencyOverrideMs: Double
    @State private var hasThrottleOverride: Bool
    @State private var throttleOverrideSec: TimeInterval
    @State private var hasTemplateOverride: Bool
    @State private var templateOverride: String
    @State private var templateTestState: TestState = .idle

    private let store: MonitorStore

    enum TestState { case idle, testing, success, failure }

    init(target: MonitorTarget, store: MonitorStore? = nil, onSave: @escaping (MonitorTarget) -> Void) {
        let resolvedStore = store ?? MonitorStore.shared
        self.target = target
        self.store = resolvedStore
        self.onSave = onSave
        _name = State(initialValue: target.name)
        _address = State(initialValue: target.address)
        _type = State(initialValue: target.type)

        _hasIntervalOverride = State(initialValue: target.checkIntervalOverride != nil)
        _intervalOverride = State(initialValue: target.checkIntervalOverride ?? 30)
        _hasLatencyOverride = State(initialValue: target.highLatencyThresholdOverrideMs != nil)
        _latencyOverrideMs = State(initialValue: target.highLatencyThresholdOverrideMs ?? 200)
        _hasThrottleOverride = State(initialValue: target.notificationThrottleOverrideSec != nil)
        _throttleOverrideSec = State(initialValue: target.notificationThrottleOverrideSec ?? 60)
        _hasTemplateOverride = State(initialValue: target.messageTemplateOverride != nil)
        _templateOverride = State(initialValue: target.messageTemplateOverride ?? resolvedStore.messageTemplate)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
        && !address.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        DebugComponentBoundary("EditTargetSheet") {
            ModalSheet(
                title: L10n.tr("编辑监控目标"),
                saveDisabled: !canSave,
                onSave: {
                    var updated = target
                    updated.name = name.trimmingCharacters(in: .whitespaces)
                    updated.address = address.trimmingCharacters(in: .whitespaces)
                    updated.type = type
                    updated.checkIntervalOverride = hasIntervalOverride ? intervalOverride : nil
                    updated.highLatencyThresholdOverrideMs = hasLatencyOverride ? latencyOverrideMs : nil
                    updated.notificationThrottleOverrideSec = hasThrottleOverride ? throttleOverrideSec : nil
                    updated.messageTemplateOverride = hasTemplateOverride ? templateOverride : nil
                    onSave(updated)
                }
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("名称"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(L10n.tr("名称"), text: $name)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("地址"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(L10n.tr("IP / 域名 / URL"), text: $address)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("类型"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker(L10n.tr("类型"), selection: $type) {
                            ForEach(TargetType.allCases, id: \.self) { t in
                                Text(t.label).tag(t)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Divider()

                // Per-target configuration overrides
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("独立配置"))
                        .font(.headline)
                    Text(L10n.tr("开启后可为此目标设置独立于全局的参数"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L10n.tr("检测间隔"), isOn: $hasIntervalOverride)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        if hasIntervalOverride {
                            Picker("", selection: $intervalOverride) {
                                Text("10s").tag(TimeInterval(10))
                                Text("30s").tag(TimeInterval(30))
                                Text("1m").tag(TimeInterval(60))
                                Text("5m").tag(TimeInterval(300))
                                Text("10m").tag(TimeInterval(600))
                            }
                            .pickerStyle(.segmented)
                        } else {
                            Text(L10n.format("跟随全局：%@", formatInterval(store.checkInterval)))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L10n.tr("延迟阈值"), isOn: $hasLatencyOverride)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        if hasLatencyOverride {
                            HStack {
                                Slider(value: $latencyOverrideMs, in: 50...2000, step: 50)
                                Text("\(Int(latencyOverrideMs))ms")
                                    .monospacedDigit()
                                    .frame(width: 60)
                            }
                        } else {
                            Text(L10n.format("跟随全局：%@ms", String(Int(store.highLatencyThresholdMs))))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L10n.tr("通知节流"), isOn: $hasThrottleOverride)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        if hasThrottleOverride {
                            Picker("", selection: $throttleOverrideSec) {
                                Text("30s").tag(TimeInterval(30))
                                Text("1m").tag(TimeInterval(60))
                                Text("5m").tag(TimeInterval(300))
                                Text("10m").tag(TimeInterval(600))
                            }
                            .pickerStyle(.segmented)
                        } else {
                            Text(L10n.format("跟随全局：%@", formatInterval(store.notificationThrottleSec)))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L10n.tr("消息模板"), isOn: $hasTemplateOverride)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        if hasTemplateOverride {
                            Text(L10n.tr("支持变量：{{目标名称}} {{目标地址}} {{状态}} {{延迟}} {{时间}}"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)

                            TextEditor(text: $templateOverride)
                                .font(.system(.body, design: .monospaced))
                                .frame(minHeight: 60, maxHeight: 100)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(.quaternary, lineWidth: 1)
                                )

                            HStack(spacing: 6) {
                                switch templateTestState {
                                case .testing:
                                    ProgressView()
                                        .controlSize(.mini)
                                case .success:
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                case .failure:
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.red)
                                case .idle:
                                    EmptyView()
                                }

                                Button {
                                    Task {
                                        templateTestState = .testing
                                        var testTarget = target
                                        testTarget.messageTemplateOverride = templateOverride
                                        let ok = await store.testTemplate(target: testTarget)
                                        templateTestState = ok ? .success : .failure
                                        try? await Task.sleep(for: .seconds(3))
                                        templateTestState = .idle
                                    }
                                } label: {
                                    Label(L10n.tr("测试模板"), systemImage: "paperplane")
                                }
                                .controlSize(.small)
                                .disabled(templateTestState == .testing || store.webhooks.filter { $0.isEnabled }.isEmpty)
                            }
                        } else {
                            Text(L10n.tr("跟随全局模板"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    private func formatInterval(_ interval: TimeInterval) -> String {
        if interval < 60 {
            return "\(Int(interval))s"
        } else {
            return "\(Int(interval / 60))m"
        }
    }
}

// MARK: - Alert Rule Row

private struct AlertRuleRow: View {
    let rule: AlertRule
    @ObservedObject var store: MonitorStore
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onToggle: (AlertRule) -> Void

    var body: some View {
        DebugComponentBoundary("AlertRuleRow") {
            HStack(spacing: 12) {
                Toggle("", isOn: Binding(
                    get: { rule.isEnabled },
                    set: { _ in
                        var updated = rule
                        updated.isEnabled = !rule.isEnabled
                        onToggle(updated)
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name)
                        .font(.subheadline)
                        .fontWeight(.medium)

                    HStack(spacing: 8) {
                        if rule.consecutiveFailures > 0 {
                            Text(L10n.format("连续失败 %@ 次", String(rule.consecutiveFailures)))
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.red.opacity(0.1), in: Capsule())
                        }
                        if let warn = rule.latencyWarningMs {
                            Text(L10n.format("延迟 ≥%@ms", String(Int(warn))))
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.yellow.opacity(0.1), in: Capsule())
                        }
                        if let crit = rule.latencyCriticalMs {
                            Text(L10n.format("严重 ≥%@ms", String(Int(crit))))
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.red.opacity(0.1), in: Capsule())
                        }
                    }
                }

                Spacer()

                if let targetId = rule.targetId {
                    if let target = store.targets.first(where: { $0.id == targetId }) {
                        Text(target.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.tr("已删除目标"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    Text(L10n.tr("所有目标"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - Webhook Row

private struct WebhookRow: View {
    let webhook: WebhookConfig
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onToggle: (WebhookConfig) -> Void

    var body: some View {
        DebugComponentBoundary("WebhookRow") {
            HStack(spacing: 12) {
                Toggle("", isOn: Binding(
                    get: { webhook.isEnabled },
                    set: { _ in
                        var updated = webhook
                        updated.isEnabled = !webhook.isEnabled
                        onToggle(updated)
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                VStack(alignment: .leading, spacing: 2) {
                    Text(webhook.name)
                        .font(.subheadline)
                        .fontWeight(.medium)
                    Text(webhook.type.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(URLComponents(string: webhook.url)?.host ?? L10n.tr("无效地址"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(maxWidth: 200)

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - Alert Rule Sheet

struct AlertRuleSheet: View {
    let rule: AlertRule?
    let onSave: (AlertRule) -> Void
    @ObservedObject private var store: MonitorStore

    @State private var name: String
    @State private var targetId: UUID?
    @State private var consecutiveFailures: Int
    @State private var hasLatencyWarning: Bool
    @State private var latencyWarningMs: Double
    @State private var hasLatencyCritical: Bool
    @State private var latencyCriticalMs: Double

    init(rule: AlertRule?, store: MonitorStore? = nil, onSave: @escaping (AlertRule) -> Void) {
        self.rule = rule
        self.store = store ?? MonitorStore.shared
        self.onSave = onSave
        _name = State(initialValue: rule?.name ?? "")
        _targetId = State(initialValue: rule?.targetId)
        _consecutiveFailures = State(initialValue: rule?.consecutiveFailures ?? 3)
        _hasLatencyWarning = State(initialValue: rule?.latencyWarningMs != nil)
        _latencyWarningMs = State(initialValue: rule?.latencyWarningMs ?? 200)
        _hasLatencyCritical = State(initialValue: rule?.latencyCriticalMs != nil)
        _latencyCriticalMs = State(initialValue: rule?.latencyCriticalMs ?? 500)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        DebugComponentBoundary("AlertRuleSheet") {
            ModalSheet(
                title: rule == nil ? L10n.tr("新建告警规则") : L10n.tr("编辑告警规则"),
                saveDisabled: !canSave,
                onSave: {
                    var newRule = rule ?? AlertRule(name: "")
                    newRule.name = name.trimmingCharacters(in: .whitespaces)
                    newRule.targetId = targetId
                    newRule.consecutiveFailures = consecutiveFailures
                    newRule.latencyWarningMs = hasLatencyWarning ? latencyWarningMs : nil
                    newRule.latencyCriticalMs = hasLatencyCritical ? latencyCriticalMs : nil
                    onSave(newRule)
                }
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("规则名称"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(L10n.tr("如：延迟告警"), text: $name)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("应用目标"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("", selection: $targetId) {
                            Text(L10n.tr("所有目标")).tag(UUID?.none)
                            ForEach(store.targets) { target in
                                Text(target.name).tag(UUID?.some(target.id))
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("连续失败次数"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Stepper("", value: $consecutiveFailures, in: 0...20)
                                .labelsHidden()
                            Text(L10n.format("%@ 次", String(consecutiveFailures)))
                                .monospacedDigit()
                        }
                        if consecutiveFailures == 0 {
                            Text(L10n.tr("设为 0 表示不启用连续失败检测"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(L10n.tr("延迟警告阈值"), isOn: $hasLatencyWarning)
                            .toggleStyle(.switch)
                        if hasLatencyWarning {
                            HStack {
                                Slider(value: $latencyWarningMs, in: 50...2000, step: 50)
                                Text("\(Int(latencyWarningMs))ms")
                                    .monospacedDigit()
                                    .frame(width: 60)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(L10n.tr("延迟严重阈值"), isOn: $hasLatencyCritical)
                            .toggleStyle(.switch)
                        if hasLatencyCritical {
                            HStack {
                                Slider(value: $latencyCriticalMs, in: 100...5000, step: 50)
                                Text("\(Int(latencyCriticalMs))ms")
                                    .monospacedDigit()
                                    .frame(width: 60)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Webhook Sheet

struct WebhookSheet: View {
    let webhook: WebhookConfig?
    let onSave: (WebhookConfig) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var type: WebhookType
    @State private var url: String
    @State private var testState: TestState = .idle
    @ObservedObject private var store: MonitorStore

    enum TestState { case idle, testing, success, failure }

    init(webhook: WebhookConfig?, store: MonitorStore? = nil, onSave: @escaping (WebhookConfig) -> Void) {
        self.webhook = webhook
        self.store = store ?? MonitorStore.shared
        self.onSave = onSave
        _name = State(initialValue: webhook?.name ?? "")
        _type = State(initialValue: webhook?.type ?? .dingtalk)
        _url = State(initialValue: webhook?.url ?? "")
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
        && !url.trimmingCharacters(in: .whitespaces).isEmpty
        && url.hasPrefix("https://")
    }

    private var canTestURL: Bool {
        !url.trimmingCharacters(in: .whitespaces).isEmpty
        && url.hasPrefix("https://")
    }

    var body: some View {
        DebugComponentBoundary("WebhookSheet") {
            ModalSheet(
                title: webhook == nil ? L10n.tr("新建通知渠道") : L10n.tr("编辑通知渠道"),
                buttons: {
                    HStack {
                        Button(L10n.tr("取消")) { dismiss() }
                            .keyboardShortcut(.cancelAction)

                        Spacer()

                        HStack(spacing: 6) {
                            switch testState {
                            case .testing:
                                ProgressView()
                                    .controlSize(.mini)
                            case .success:
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            case .failure:
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.red)
                            case .idle:
                                EmptyView()
                            }

                            Button {
                                Task {
                                    testState = .testing
                                    let ok = await store.testWebhookURL(url: url.trimmingCharacters(in: .whitespaces), type: type)
                                    testState = ok ? .success : .failure
                                    try? await Task.sleep(for: .seconds(3))
                                    testState = .idle
                                }
                            } label: {
                                Label(L10n.tr("测试"), systemImage: "paperplane")
                            }
                            .disabled(testState == .testing || !canTestURL)
                        }

                        Button(L10n.tr("保存")) {
                            var newWebhook = webhook ?? WebhookConfig(name: "", type: type, url: "")
                            newWebhook.name = name.trimmingCharacters(in: .whitespaces)
                            newWebhook.type = type
                             newWebhook.url = url.trimmingCharacters(in: .whitespaces)
                             onSave(newWebhook)
                             dismiss()
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                    }
                },
                content: {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("渠道名称"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField(L10n.tr("如：运维群钉钉"), text: $name)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("平台类型"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker(L10n.tr("类型"), selection: $type) {
                                ForEach(WebhookType.allCases, id: \.self) { t in
                                    Text(t.label).tag(t)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Webhook URL")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("https://...", text: $url)
                                .textFieldStyle(.roundedBorder)

                            Text(webhookHint)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            )
        }
    }

    private var webhookHint: String {
        switch type {
        case .dingtalk:
            return L10n.tr("钉钉群 → 设置 → 智能群助手 → 添加机器人 → 自定义 → 获取 Webhook URL")
        case .feishu:
            return L10n.tr("飞书群 → 设置 → 群机器人 → 添加机器人 → 自定义机器人 → 获取 Webhook URL")
        case .wechatWork:
            return L10n.tr("企业微信群 → 右上角 → 群机器人 → 添加 → 获取 Webhook URL")
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("网络设置") {
    SettingsView(store: PreviewFixtures.network())
        .frame(width: 820, height: 640)
}
#endif
