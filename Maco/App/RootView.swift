import SwiftUI

struct RootView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject private var shortcuts = ShortcutSettings.shared
    @State private var cleanupInitialSection: String?
    @State private var showingSearch = false
    @Environment(\.openWindow) private var openWindow
    var overviewProvider: SystemOverviewProviding = LocalSystemOverviewProvider()
    var overviewMonitor: SystemMonitorViewModel?
    var networkStore: MonitorStore?
    var calendarModel: CalendarViewModel?
    var reminderModel: ReminderViewModel?

    private var searchShortcut: KeyboardShortcut? {
        shortcuts.bindings.values.contains { $0.key == "k" && $0.modifiers == .command }
            ? nil : KeyboardShortcut("k", modifiers: .command)
    }
    var body: some View {
        DebugComponentBoundary("RootView") {
            NavigationSplitView {
                sidebar.navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 252)
            } detail: {
                GeometryReader { geometry in
                    workspace.environment(\.macoViewport, geometry.size)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(MacoPalette.canvas)
                }
            }
            .navigationTitle(coordinator.selection?.workspaceTitle ?? "Maco")
            .toolbar {
                ToolbarItem {
                    Button { showingSearch = true } label: { Image(systemName: "magnifyingglass") }
                        .help(L10n.tr("搜索功能")).keyboardShortcut(searchShortcut)
                }
            }
            .sheet(isPresented: $showingSearch) {
                MacoFeatureSearch { coordinator.selection = $0; showingSearch = false }
            }
            .onOpenURL { url in
                guard let date = CalendarWidgetLink.date(from: url) else { return }
                coordinator.selection = CalendarWidgetLink.destination(from: url) == .gantt ? .gantt : .calendar
                (calendarModel ?? CalendarViewModel.shared).select(date)
                openWindow(id: "main")
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }.macoTheme()
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("M").font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white).frame(width: 33, height: 33)
                    .background(Color(red: 0.89, green: 0.63, blue: 0.34), in: RoundedRectangle(cornerRadius: 10))
                Text("maco").font(.system(size: 25, weight: .medium, design: .rounded))
                Spacer()
            }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 22)
            Button { showingSearch = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text(L10n.tr("搜索功能"))
                    Spacer(minLength: 0)
                    if searchShortcut != nil { Text("⌘ K").font(.caption.monospaced()) }
                }.font(.callout).foregroundStyle(MacoPalette.secondary)
                    .padding(10).background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(MacoPalette.border, lineWidth: 1))
            }.buttonStyle(.plain).padding(.horizontal, 14).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(MacoNavigationGroup.sidebar) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr(group.title)).font(.caption).foregroundStyle(MacoPalette.secondary)
                                .padding(.horizontal, 14).padding(.bottom, 3)
                            ForEach(group.sections) { navigationRow($0) }
                        }
                    }
                }.padding(.horizontal, 10).padding(.vertical, 6)
            }
            Divider().padding(.horizontal, 18).padding(.vertical, 12)
            VStack(spacing: 3) {
                navigationRow(.assistant)
                navigationRow(.logs)
                Button {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    sidebarLabel("设置", symbol: "gearshape", selected: false)
                }.buttonStyle(.plain)
            }.padding(.horizontal, 10).padding(.bottom, 12)
        }.background(MacoPalette.canvas)
    }
    private func navigationRow(_ section: AppSection) -> some View {
        Button { coordinator.selection = section } label: {
            sidebarLabel(section.workspaceTitle, symbol: section.symbol, selected: coordinator.selection == section || (section == .applications && [.developer, .files, .system].contains(coordinator.selection ?? .overview)))
        }.buttonStyle(.plain)
            .accessibilityAddTraits(coordinator.selection == section ? .isSelected : [])
    }
    private func sidebarLabel(_ title: String, symbol: String, selected: Bool) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 16)).frame(width: 21).accessibilityHidden(true)
            Text(L10n.tr(title)).font(.system(size: 13, weight: selected ? .medium : .regular)).lineLimit(1)
            Spacer(minLength: 0)
        }.foregroundStyle(selected ? MacoPalette.selectedInk : MacoPalette.ink)
            .padding(.horizontal, 13).padding(.vertical, 11)
            .background(selected ? MacoPalette.selected : .clear, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(RoundedRectangle(cornerRadius: 11))
    }
    @ViewBuilder private var workspace: some View {
        switch coordinator.selection {
        case .overview: OverviewView(provider: overviewProvider, monitor: overviewMonitor, navigate: { coordinator.selection = $0 })
        case .monitoring: SystemMonitoringView()
        case .automation: AutomationView()
        case .containers: ContainerManagementView()
        case .assistant: ScrollView { AIUsageDashboardView().padding(24) }
        case .migrationTasks: BackgroundMigrationTasksView()
        case .storage:
            StorageMigrationView(onOpenLogs: { coordinator.selection = .logs },
                onOpenSpacePlans: { cleanupInitialSection = "plans"; coordinator.selection = .cleanup })
        case .cleanup:
            SystemCleanupView(initialSection: cleanupInitialSection, onOpenLogs: { coordinator.selection = .logs },
                onOpenMigration: { cleanupInitialSection = nil; coordinator.selection = .storage })
        case .logs: OperationLogView()
        case .network: NetworkMonitoringView(store: networkStore)
        case .calendar:
            CalendarPanelView(model: calendarModel, reminders: reminderModel, onOpenGantt: { coordinator.selection = .gantt })
        case .gantt:
            CalendarGanttView(model: calendarModel, reminders: reminderModel, onOpenCalendar: { coordinator.selection = .calendar })
        case .applications, .developer, .files, .system:
            MacoToolsWorkspace(initialSection: coordinator.selection ?? .applications) { coordinator.selection = $0 }.id(coordinator.selection)
        case .privacy: MacoPrivacyWorkspace()
        case nil: MacoEmptyState(title: "请选择一个模块", symbol: "sidebar.left")
        }
    }
}

private struct MacoFeatureSearch: View {
    let select: (AppSection) -> Void
    @State private var query = ""
    @State private var focused: AppSection? = .overview
    @FocusState private var editing: Bool
    @Environment(\.dismiss) private var dismiss
    private var results: [AppSection] { AppSection.allCases.filter { $0.matches(query) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(MacoPalette.secondary)
                TextField(L10n.tr("搜索功能"), text: $query).textFieldStyle(.plain).focused($editing)
                    .onSubmit { if let value = focused ?? results.first { select(value) } }
                Button(L10n.tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(6)
            List(results, selection: $focused) { section in
                Button { select(section) } label: {
                    Label(section.workspaceTitle, systemImage: section.symbol).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                }.buttonStyle(.plain).tag(section)
            }.listStyle(.plain).macoTable()
            if results.isEmpty { Text(L10n.tr("没有匹配的功能")).foregroundStyle(MacoPalette.secondary) }
        }.padding(20).frame(width: 510, height: 430).macoTheme()
        .onAppear { editing = true }
        .onChange(of: query) { _ in focused = results.first }
    }
}

struct MacoToolsWorkspace: View {
    var initialSection: AppSection = .applications
    let navigate: (AppSection) -> Void
    @State private var selectedTool: AppSection?
    private struct PlanRow: Identifiable { let title: String; let scope: String; var id: String { title } }
    private var current: AppSection? { selectedTool ?? (initialSection == .applications ? nil : initialSection) }
    private func plans(_ tool: AppSection) -> [PlanRow] {
        switch tool {
        case .applications: return [.init(title: L10n.tr("应用与数据关联"), scope: L10n.tr("识别应用及其数据目录")), .init(title: L10n.tr("应用空间分析"), scope: L10n.tr("检视可迁移与可重建内容"))]
        case .developer: return [.init(title: L10n.tr("开发环境总览"), scope: "Xcode · Android · Node · Python"), .init(title: L10n.tr("工具路径检查"), scope: L10n.tr("查看环境与磁盘位置"))]
        case .files: return [.init(title: L10n.tr("大文件分析"), scope: L10n.tr("按目录检视空间分布")), .init(title: L10n.tr("重复文件检视"), scope: L10n.tr("先比较再确认处理"))]
        default: return [.init(title: L10n.tr("系统服务概况"), scope: L10n.tr("检视登录项与后台服务")), .init(title: L10n.tr("系统维护建议"), scope: L10n.tr("解释影响范围后再操作"))]
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let tool = current {
                    MacoPageHeader(title: tool.title, subtitle: "规划稿 · 尚未实现，不会扫描或更改数据。") {
                        Button(L10n.tr("返回工具总览")) { selectedTool = nil; if initialSection != .applications { navigate(.applications) } }
                    }
                    MacoNotice(text: "此页为规划设计，以下能力尚未实现。已支持的迁移、清理和监控可使用下方入口。", color: MacoPalette.warning)
                    Table(plans(tool)) {
                        TableColumn(L10n.tr("规划能力"), value: \.title)
                        TableColumn(L10n.tr("范围"), value: \.scope)
                        TableColumn(L10n.tr("状态")) { _ in MacoStatusBadge(title: L10n.tr("规划中"), color: MacoPalette.warning) }.width(100)
                    }.macoTable().frame(height: 190)
                    HStack {
                        Button(L10n.tr("磁盘管理")) { navigate(.storage) }
                        Button(L10n.tr("系统清理")) { navigate(.cleanup) }
                        Button(L10n.tr("系统监控")) { navigate(.monitoring) }
                    }
                } else {
                    MacoPageHeader("应用与开发", subtitle: "应用、开发环境、文件和系统工具集中管理。")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 20)], spacing: 20) {
                        ForEach([AppSection.applications, .developer, .files, .system]) { item in
                            VStack(alignment: .leading, spacing: 18) {
                                Image(systemName: item.symbol).font(.system(size: 27, weight: .light)).foregroundStyle(MacoPalette.accent)
                                Text(item.title).font(.title2.weight(.medium))
                                MacoStatusBadge(title: L10n.tr("规划中"), color: MacoPalette.warning)
                                Text(L10n.tr("此功能正在规划，数据迁移与开发目录管理可在磁盘管理中使用。"))
                                    .font(.callout).foregroundStyle(MacoPalette.secondary)
                                Button(L10n.tr("查看规划")) { selectedTool = item }
                            }.macoCard()
                        }
                    }
                }
            }.padding(24)
        }
    }
}

struct MacoPrivacyWorkspace: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                MacoPageHeader("隐私与安全", subtitle: "清楚了解文件、账号与后台服务的访问边界。")
                VStack(alignment: .leading, spacing: 20) {
                    boundary("文件与目录", detail: "迁移、校验、恢复及清理只使用已授权目录；操作前检视来源与目标。", symbol: "folder.badge.questionmark")
                    Divider()
                    boundary("账号与凭据", detail: "凭据保存在系统钥匙串，Web 令牌仅保存摘要；日志展示和复制均脱敏。", symbol: "key")
                    Divider()
                    boundary("后台服务", detail: "定时任务由登录后台服务执行；可在系统设置的登录项中关闭。", symbol: "clock.arrow.circlepath")
                    Divider()
                    boundary("Web 管理", detail: "管理员会话仅限本机；局域网 HTTP 为明文，敏感远程访问请使用 SSH 隧道。", symbol: "lock.shield")
                }.macoCard()
            }.padding(24)
        }
    }
    private func boundary(_ title: String, detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundStyle(MacoPalette.accent).frame(width: 30)
            VStack(alignment: .leading, spacing: 7) {
                Text(L10n.tr(title)).font(.headline)
                Text(L10n.tr(detail)).font(.callout).foregroundStyle(MacoPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("Maco 主窗口") {
    RootView(coordinator: AppCoordinator(), overviewProvider: PreviewFixtures.overview(),
             networkStore: PreviewFixtures.network(), calendarModel: PreviewFixtures.calendar(), reminderModel: PreviewFixtures.reminders())
        .frame(width: 1440, height: 1000)
}
#endif
