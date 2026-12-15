import Foundation

struct CleanupCSVTable {
    let headers: [String]
    let records: [CSVRecord]
    init(_ data: Data, required: [String]) throws {
        let rows = try CSVDocument.read(data)
        guard let first = rows.first else { throw CSVFormatError(line: 1, column: 1, reason: L10n.tr("CSV 缺少表头。")) }
        headers = first.fields
        guard Set(headers).count == headers.count, Set(headers) == Set(required) else {
            throw CSVFormatError(line: first.line, column: 1, reason: L10n.format("表头不匹配，应包含：%@", required.joined(separator: ",")))
        }
        records = Array(rows.dropFirst())
        guard records.count <= 5_000 else { throw CSVFormatError(line: first.line, column: 1, reason: L10n.tr("条目数不能超过 5000。")) }
        for row in records where row.fields.count != headers.count {
            throw CSVFormatError(line: row.line, column: 1, reason: L10n.tr("字段数量与表头不一致。"))
        }
    }
    func value(_ key: String, _ row: CSVRecord) -> String { row.fields[headers.firstIndex(of: key)!] }
    func error(_ key: String, _ row: CSVRecord, _ message: String) -> CSVFormatError { .init(line: row.line, column: headers.firstIndex(of: key)! + 1, reason: message) }
    func required(_ key: String, _ row: CSVRecord) throws -> String {
        let text = value(key, row)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw error(key, row, L10n.format("字段 %@ 不能为空。", key)) }
        return text
    }
    func text(_ key: String, _ row: CSVRecord) throws -> String {
        let original = try required(key, row), english = value(key + "_en", row)
        return L10n.languageIdentifier.hasPrefix("zh") || english.isEmpty ? original : english
    }
    func documentation(_ row: CSVRecord) throws -> URL? {
        let text = value("documentation", row)
        guard !text.isEmpty else { return nil }
        guard let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw error("documentation", row, L10n.tr("文档链接必须是有效的 HTTP 或 HTTPS 地址。"))
        }
        return url
    }
    func id(_ row: CSVRecord, seen: inout Set<String>) throws -> String {
        let id = try required("id", row)
        guard id.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,79}$", options: .regularExpression) != nil, seen.insert(id).inserted else {
            throw error("id", row, L10n.tr("ID 必须唯一，仅可使用字母、数字、点、下划线和短横线。"))
        }
        return id
    }
}

enum CleanupCSVCodec {
    static let commandHeaders = ["id", "category", "title", "title_en", "scope", "scope_en", "command", "effect", "effect_en", "caution", "caution_en", "documentation", "directories", "directories_en", "programs"]
    static let planHeaders = ["id", "category", "title", "title_en", "method", "method_en", "steps", "steps_en", "caution", "caution_en", "actions", "documentation", "directories", "directories_en", "programs"]
    /// Upgrade the exact prior schema in memory; callers validate and back up before committing it.
    static func addingImpactColumns(_ data: Data, defaults: Data, name: String) throws -> Data? {
        let required = name == "commands" ? commandHeaders : planHeaders
        let added = ["directories", "directories_en", "programs"]
        let legacy = required.filter { !added.contains($0) }
        guard let first = try CSVDocument.read(data).first, Set(first.fields) == Set(legacy), first.fields.count == legacy.count else { return nil }
        let source = try CleanupCSVTable(data, required: legacy)
        let template = try CleanupCSVTable(defaults, required: required)
        let byID = Dictionary(uniqueKeysWithValues: template.records.map { (template.value("id", $0), $0) })
        let rows: [[String]] = source.records.map { row in
            let known = byID[source.value("id", row)]
            let unchanged = known.map { reference in legacy.allSatisfy { source.value($0, row) == template.value($0, reference) } } ?? false
            let fields: [String]
            if unchanged, let known { fields = added.map { template.value($0, known) } }
            else { fields = ["自定义条目，请填写实际受影响目录", "Custom entry: fill in the actual affected directories", "请填写程序名称 / Specify programs"] }
            return row.fields + fields
        }
        return CSVDocument.write([source.headers + added] + rows)
    }
    static func commands(_ data: Data) throws -> [CleanupCommand] {
        let table = try CleanupCSVTable(data, required: commandHeaders)
        var seen = Set<String>()
        let categories: [String: CleanupCommandCategory] = ["packages": .packages, "builds": .builds, "tools": .tools, "systemResources": .systemResources, "containers": .containers, "applications": .applications]
        return try table.records.map { row in
            guard let category = categories[table.value("category", row)] else { throw table.error("category", row, L10n.tr("未知分类，请使用文档中列出的分类值。")) }
            let command: String
            do { command = try expand(try table.required("command", row)) }
            catch { throw table.error("command", row, error.localizedDescription) }
            return .init(id: try table.id(row, seen: &seen), title: try table.text("title", row), category: category,
                         scope: try table.text("scope", row), command: command, effect: try table.text("effect", row),
                         caution: try table.text("caution", row), documentation: try table.documentation(row), directories: try table.text("directories", row), programs: try table.required("programs", row))
        }
    }
    static func expand(_ template: String) throws -> String {
        if template == "{{wallpaper_cleanup}}" { return WallpaperCacheCatalog.command() }
        if template == "{{xcode_cleanup}}" {
            let path = MigrationCatalog.sourcePaths(for: .xcodeDerivedData).first ?? UserDirectories.home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
            let quoted = ShellArgument.quote(path.path)
            return "[ ! -L " + quoted + " ] && [ -d " + quoted + " ] && /usr/bin/find " + quoted + " -mindepth 1 -maxdepth 1 -exec /bin/rm -rf -- {} +"
        }
        let pattern = try NSRegularExpression(pattern: #"\{\{home:([^{}]+)\}\}"#)
        var result = template
        for match in pattern.matches(in: template, range: NSRange(template.startIndex..., in: template)).reversed() {
            let relative = String(template[Range(match.range(at: 1), in: template)!])
            guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { throw CSVFormatError(line: 1, column: 1, reason: L10n.tr("home 占位符必须是主目录内的相对路径。")) }
            let path = ShellArgument.quote(UserDirectories.home.appendingPathComponent(relative).path)
            result.replaceSubrange(Range(match.range, in: result)!, with: path)
        }
        guard !result.contains("{{") else { throw CSVFormatError(line: 1, column: 1, reason: L10n.tr("未知命令占位符。")) }
        return result
    }
    static func plans(_ data: Data) throws -> [SpaceReclaimPlan] {
        let table = try CleanupCSVTable(data, required: planHeaders)
        var seen = Set<String>()
        let categories: [String: SpaceReclaimCategory] = ["files": .files, "development": .development, "applications": .applications, "system": .system]
        return try table.records.map { row in
            guard let category = categories[table.value("category", row)] else { throw table.error("category", row, L10n.tr("未知分类，请使用文档中列出的分类值。")) }
            let actions: [SpaceReclaimAction]
            do { actions = try decodeActions(table.required("actions", row)) }
            catch { throw table.error("actions", row, L10n.tr("actions 必须是有效的 JSON 动作数组，且动作类型与参数必须有效。")) }
            return .init(id: try table.id(row, seen: &seen), category: category, title: try table.text("title", row), method: try table.text("method", row), steps: try table.text("steps", row), caution: try table.text("caution", row), actions: actions, documentation: try table.documentation(row), directories: try table.text("directories", row), programs: try table.required("programs", row))
        }
    }
    private struct Action: Decodable { let type: String; let value: String? }
    static func decodeActions(_ text: String) throws -> [SpaceReclaimAction] {
        let values = try JSONDecoder().decode([Action].self, from: Data(text.utf8))
        guard !values.isEmpty, values.count <= 12 else { throw CocoaError(.fileReadCorruptFile) }
        return try values.map { action in
            let value = action.value ?? ""
            switch action.type {
            case "folder" where !value.isEmpty && !value.split(separator: "/").contains(".."): return .folder(value)
            case "application" where value.range(of: #"^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil: return .application(value)
            case "inspect" where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: return .inspect(value)
            case "command" where value.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,79}$", options: .regularExpression) != nil: return .route(.command(value))
            case "storageSettings" where value.isEmpty: return .storageSettings
            case "migration" where value.isEmpty: return .route(.migration)
            case "caches" where value.isEmpty: return .route(.caches)
            case "wallpapers" where value.isEmpty: return .route(.wallpapers)
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
    }
    static func bundled(_ name: String) throws -> Data {
        guard let url = Bundle.main.url(forResource: name, withExtension: "csv", subdirectory: "CleanupDefaults") ?? Bundle.main.url(forResource: name, withExtension: "csv") else { throw CocoaError(.fileNoSuchFile) }
        return try Data(contentsOf: url)
    }
}
