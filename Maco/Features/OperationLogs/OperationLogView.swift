import SwiftUI

struct OperationLogView: View {
    @StateObject private var model: OperationLogViewModel
    init(model: OperationLogViewModel? = nil) { _model = StateObject(wrappedValue: model ?? OperationLogViewModel()) }
    var body: some View {
        DebugComponentBoundary("OperationLogView") {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        MacoPageHeader(title: "操作日志", subtitle: "按任务与事件筛选，查看和复制的日志均脱敏。") {
                            MacoFlowLayout(spacing: 8) {
                            Toggle(L10n.tr("自动刷新"), isOn: $model.automatic).toggleStyle(.checkbox)
                            Button(L10n.tr("刷新")) { Task { await model.refresh() } }.disabled(model.isLoading)
                            Button(L10n.tr("打开原始日志")) { model.revealFile() }
                        }
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { filters; Spacer(); search }
                            VStack(alignment: .leading, spacing: 8) { filters; search }
                        }
                        Table(model.rows, selection: $model.selectedID, sortOrder: $model.sortOrder) {
                            TableColumn(L10n.tr("时间"), value: \.sortDate) { row in
                                Text(row.timestamp?.formatted(date: .numeric, time: .standard) ?? "—").font(.caption).monospacedDigit()
                            }.width(145)
                            TableColumn(L10n.tr("级别")) { row in
                                Text(levelTitle(row.level)).foregroundStyle(row.level == .error ? Color.red : (row.level == .warning ? Color.orange : Color.secondary))
                            }.width(45)
                            TableColumn(L10n.tr("事件"), value: \.event) { row in Text(row.event).lineLimit(1).truncationMode(.middle).help(row.event) }.width(min: 130, ideal: 160)
                            TableColumn(L10n.tr("摘要")) { row in Text(row.summary).lineLimit(1).truncationMode(.middle).help(row.summary) }.width(min: 100, ideal: 180)
                        }
                        .tableStyle(.inset(alternatesRowBackgrounds: true)).macoTable()
                        .frame(height: max(180, geometry.size.height - (model.selected == nil ? 290 : 480)))
                        .contextMenu(forSelectionType: String.self) { ids in
                            if ids.count == 1, let id = ids.first, let entry = model.entries.first(where: { $0.id == id }) {
                                Button(L10n.tr("复制日志")) { model.selectedID = entry.id; model.copySelected() }
                            }
                        }
                        .overlay { if model.rows.isEmpty { Text(L10n.tr(model.isLoading ? "正在读取日志…" : "暂无匹配日志")).foregroundStyle(.secondary) } }
                        HStack {
                            Text(L10n.format("显示 %d / %d 条日志", model.rows.count, model.entries.count))
                            if let date = model.updatedAt { Text(L10n.format("更新于 %@", date.formatted(date: .omitted, time: .standard))) }
                            Spacer()
                            if model.isLoading { ProgressView().controlSize(.small) }
                        }.font(.caption).foregroundStyle(.secondary)
                        if !model.issues.isEmpty { Text(model.issues.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        if let entry = model.selected {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(entry.event).font(.callout.weight(.medium)).lineLimit(1)
                                    Text(entry.source + (entry.pid.map { " · PID \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button(L10n.tr(model.copied ? "已复制" : "复制日志")) { model.copySelected() }
                                }
                                ScrollView {
                                    Text(String(entry.raw.prefix(32 * 1024)))
                                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.frame(height: 110)
                                if entry.raw.count > 32 * 1024 { Text(L10n.tr("详情仅展示前 32 KB，复制可获取此条完整日志。")).font(.caption).foregroundStyle(.secondary) }
                            }.padding(10).background(MacoPalette.surface, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MacoPalette.border, lineWidth: 1))
                        }
                        Text(L10n.tr(model.truncated ? "仅加载最近日志（最多 2000 条）；更早记录请打开原始日志。搜索和筛选仅作用于已加载内容。" : "读取当前日志及上一份轮转日志；搜索和筛选仅作用于已加载内容。"))
                            .font(.caption).foregroundStyle(.secondary).help(model.url.path)
                    }
                    .padding(24).navigationTitle(L10n.tr("操作日志"))
                }
            }
            .task { await model.observe() }
        }
    }
    private var filters: some View {
        HStack(spacing: 8) {
            Picker(L10n.tr("事件"), selection: $model.event) {
                Text(L10n.tr("全部事件")).tag("")
                ForEach(model.events, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 200)
            Picker(L10n.tr("级别"), selection: $model.level) {
                Text(L10n.tr("全部级别")).tag(OperationLogLevel?.none)
                ForEach(OperationLogLevel.allCases) { Text(levelTitle($0)).tag(Optional($0)) }
            }.labelsHidden().frame(width: 90)
            Button(L10n.tr("重置")) { model.resetFilters() }
        }
    }
    private var search: some View {
        TextField(L10n.tr("搜索已加载日志"), text: $model.query).textFieldStyle(.roundedBorder).frame(width: 220)
    }
    private func levelTitle(_ level: OperationLogLevel) -> String {
        switch level {
        case .info: return L10n.tr("信息")
        case .warning: return L10n.tr("警告")
        case .error: return L10n.tr("错误")
        }
    }
}
