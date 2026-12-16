import SwiftUI

struct SpaceReclaimView: View {
    @Environment(\.macoViewport) private var viewport
    @ObservedObject private var model: SpaceReclaimViewModel
    private let onRoute: (SpaceReclaimRoute) -> Void
    init(model: SpaceReclaimViewModel? = nil, onRoute: @escaping (SpaceReclaimRoute) -> Void) {
        self.model = model ?? SpaceReclaimViewModel()
        self.onRoute = onRoute
    }
    var body: some View {
        DebugComponentBoundary("SpaceReclaimView") {
            VStack(alignment: .leading, spacing: 12) {
                MacoFlowLayout(spacing: 12) {
                    Picker(L10n.tr("分类"), selection: $model.category) {
                        Text(L10n.tr("全部分类")).tag(SpaceReclaimCategory?.none)
                        ForEach(SpaceReclaimCategory.allCases) { Text($0.title).tag(Optional($0)) }
                    }.frame(width: 220)
                    TextField(L10n.tr("搜索空间方案或数据类型"), text: $model.query)
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                }
                Table(model.rows, selection: $model.selectedID) {
                    TableColumn(L10n.tr("项目")) { row in Text(row.title).lineLimit(1).help(row.title) }.width(min: 140, ideal: 190)
                    TableColumn(L10n.tr("程序名称")) { row in Text(row.programs).lineLimit(1).help(row.programs) }.width(90)
                    TableColumn(L10n.tr("受影响目录")) { row in Text(row.directories).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(row.directories) }.width(min: 140, ideal: 260)
                    TableColumn(L10n.tr("处理方式")) { row in Text(row.method).lineLimit(1).help(row.method) }.width(110)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true)).macoTable()
                .frame(height: max(180, min(460, viewport.height * 0.42)))
                .overlay { if model.rows.isEmpty { Text(L10n.tr("没有匹配的空间方案")).foregroundStyle(.secondary) } }
                Text(L10n.format("%d 个空间方案", model.rows.count)).font(.caption).foregroundStyle(.secondary)
                if let row = model.selected {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(row.title).font(.headline)
                            Spacer()
                            if let url = row.documentation { Link(L10n.tr("文档与参考"), destination: url).font(.caption) }
                        }
                        if row.steps.count + row.caution.count + row.directories.count + row.programs.count > 180 {
                            ScrollView { details(row) }.frame(height: 80)
                        } else { details(row) }
                        HStack {
                            if let first = row.actions.first {
                                Button(first.title) { model.perform(first, onRoute: onRoute) }
                                    .help(model.title(for: first))
                            }
                            if row.actions.count > 1 {
                                Menu(L10n.tr("更多操作")) {
                                    ForEach(Array(row.actions.dropFirst().enumerated()), id: \.offset) { _, action in
                                        Button(model.title(for: action)) { model.perform(action, onRoute: onRoute) }
                                    }
                                }.fixedSize()
                            }
                            Spacer()
                        }
                    }
                    .macoCard(padding: 14)
                }
                if let feedback = model.feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
                if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
                Text(L10n.tr("方案目录不自动扫描或删除文件。打开管理入口和复制命令不代表已清理；实际释放空间需完成操作后核对，应用数据请先备份。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func details(_ row: SpaceReclaimPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.format("程序：%@", row.programs)).font(.caption).textSelection(.enabled)
            Text(L10n.format("受影响目录：%@", row.directories)).font(.caption).textSelection(.enabled)
            Text(row.steps).textSelection(.enabled)
            Label(row.caution, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

}
