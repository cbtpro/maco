import Foundation

struct CSVFormatError: LocalizedError {
    let line: Int
    let column: Int
    let reason: String
    var errorDescription: String? { L10n.format("CSV 第 %d 行，第 %d 列：%@", line, column, reason) }
}

struct CSVRecord {
    let line: Int
    let fields: [String]
}

/// Strict comma-separated UTF-8 records with quoted commas, escaped quotes and multiline fields.
enum CSVDocument {
    static func read(_ data: Data) throws -> [CSVRecord] {
        guard var source = String(data: data, encoding: .utf8) else {
            throw CSVFormatError(line: 1, column: 1, reason: L10n.tr("文件必须使用 UTF-8 编码。"))
        }
        if source.first == "\u{FEFF}" { source.removeFirst() }
        guard !source.contains("\0") else { throw CSVFormatError(line: 1, column: 1, reason: L10n.tr("文件包含无效的空字符。")) }
        enum State { case start, plain, quoted, closed }
        var state = State.start
        let input = Array(source)
        var records: [CSVRecord] = [], fields: [String] = [], cell = ""
        var index = 0, line = 1, column = 1, recordLine = 1
        func finishCell() { fields.append(cell); cell = ""; state = .start }
        func finishRecord() {
            finishCell()
            if fields != [""] { records.append(.init(line: recordLine, fields: fields)) }
            fields = []
        }
        while index < input.count {
            let c = input[index]
            // Swift treats a CRLF pair as one extended grapheme cluster.
            let newline = c == "\n" || c == "\r" || c == "\r\n"
            if newline {
                if state == .quoted { cell.append(c) } else { finishRecord() }
                line += 1; column = 1
                if state != .quoted { recordLine = line }
            } else {
                switch state {
                case .start:
                    if c == "\"" { state = .quoted }
                    else if c == "," { finishCell() }
                    else { cell.append(c); state = .plain }
                case .plain:
                    if c == "," { finishCell() }
                    else if c == "\"" { throw CSVFormatError(line: line, column: column, reason: L10n.tr("未加引号的字段中出现双引号。")) }
                    else { cell.append(c) }
                case .quoted:
                    if c == "\"" { state = .closed } else { cell.append(c) }
                case .closed:
                    if c == "\"" { cell.append(c); state = .quoted }
                    else if c == "," { finishCell() }
                    else { throw CSVFormatError(line: line, column: column, reason: L10n.tr("结束引号后只能是逗号或换行。")) }
                }
                column += 1
            }
            index += 1
        }
        if state == .quoted { throw CSVFormatError(line: line, column: column, reason: L10n.tr("字段缺少结束双引号。")) }
        if state != .start || !cell.isEmpty || !fields.isEmpty { finishRecord() }
        return records
    }
    static func write(_ rows: [[String]]) -> Data {
        Data((rows.map { row in row.map { value in
            value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
                ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
        }.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n").utf8)
    }
}
