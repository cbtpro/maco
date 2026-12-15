import Darwin
import Foundation

enum OperationLogLevel: String, CaseIterable, Identifiable {
    case info, warning, error
    var id: Self { self }
}

struct OperationLogEntry: Identifiable, Equatable {
    let id: String
    let timestamp: Date?
    let event: String
    let level: OperationLogLevel
    let summary: String
    let raw: String
    let source: String
    let pid: Int?
    var sortDate: Date { timestamp ?? .distantPast }
}

struct OperationLogSnapshot {
    var entries: [OperationLogEntry] = []
    var truncated = false
    var issues: [String] = []
}

protocol OperationLogReading {
    func read() throws -> OperationLogSnapshot
}

/// Reads bounded tails without holding the writer's lock. Partial final writes are retried next refresh.
struct OperationLogReader: OperationLogReading {
    let url: URL
    var maximumBytesPerFile = 512 * 1024
    var maximumEntries = 2000

    func read() throws -> OperationLogSnapshot {
        guard maximumBytesPerFile > 0, maximumBytesPerFile <= 2 * 1024 * 1024,
              maximumEntries > 0, maximumEntries <= 10_000 else { throw POSIXError(.EINVAL) }
        var snapshot = OperationLogSnapshot()
        var seen = Set<String>()
        for source in [url.appendingPathExtension("1"), url] {
            do {
                let result = try readFile(source)
                snapshot.truncated = snapshot.truncated || result.truncated
                snapshot.entries += result.entries.filter { seen.insert($0.id).inserted }
            } catch { snapshot.issues.append(source.lastPathComponent + ": " + error.localizedDescription) }
        }
        snapshot.entries = snapshot.entries.enumerated().sorted {
            $0.element.sortDate == $1.element.sortDate ? $0.offset > $1.offset : $0.element.sortDate > $1.element.sortDate
        }.map(\.element)
        if snapshot.entries.count > maximumEntries {
            snapshot.truncated = true
            snapshot.entries = Array(snapshot.entries.prefix(maximumEntries))
        }
        return snapshot
    }

    private func readFile(_ source: URL) throws -> OperationLogSnapshot {
        guard source.isFileURL else { throw POSIXError(.EINVAL) }
        guard let tail = try SecurePrivateFile(directory: source.deletingLastPathComponent()).readTail(source.lastPathComponent, maximumBytes: maximumBytesPerFile) else { return .init() }
        let data = tail.data, start = tail.offset, status = tail.metadata
        var result = OperationLogSnapshot(truncated: start > 0)
        let lines = data.split(separator: 10, omittingEmptySubsequences: false)
        let formatter = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // Limit parsed objects before JSON decoding (not just after collecting the whole tail).
        let end = max(0, lines.count - 1) // last component is empty or an incomplete concurrent write
        let first = max(start > 0 ? 1 : 0, end - maximumEntries)
        if first > (start > 0 ? 1 : 0) { result.truncated = true }
        var offset = start
        for (index, line) in lines.enumerated() {
            defer { offset += UInt64(line.count + 1) }
            if index < first || index >= end { continue }
            if line.isEmpty { continue }
            let raw = SecurityAudit.text(String(decoding: line, as: UTF8.self), maximumBytes: 64 * 1024)
            let id = "\(status.st_dev):\(status.st_ino):\(offset)"
            guard let original = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  case let object = SecurityAudit.fields(original),
                  let event = object["event"] as? String else {
                result.entries.append(.init(id: id, timestamp: nil, event: "unparsed", level: .warning,
                    summary: String(raw.prefix(256)), raw: raw, source: source.lastPathComponent, pid: nil))
                continue
            }
            let timestamp = (object["timestamp"] as? String).flatMap { formatter.date(from: $0) ?? fractional.date(from: $0) }
            let level: OperationLogLevel = event.contains(".failed") || event.hasSuffix(".error") || (object["success"] as? Bool) == false
                ? .error : (event.contains("warning") || event.contains("recovery") ? .warning : .info)
            let summary = ["message", "stage", "source", "detail", "target"].compactMap { object[$0] as? String }.first ?? {
                let fields = object.filter { !["event", "timestamp", "pid"].contains($0.key) }
                return (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            }()
            result.entries.append(.init(id: id, timestamp: timestamp, event: event, level: level,
                summary: String(summary.prefix(512)), raw: String(data: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? raw, source: source.lastPathComponent,
                pid: (object["pid"] as? NSNumber)?.intValue))
        }
        return result
    }
}
