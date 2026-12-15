import Foundation

struct BackgroundScheduleStore {
    let directory: URL
    var file: URL { directory.appendingPathComponent("schedules.json") }
    func load() throws -> BackgroundScheduleState {
        guard FileManager.default.fileExists(atPath: file.path) else { return .init() }
        guard directory.resolvingSymlinksInPath().path == directory.path,
              file.resolvingSymlinksInPath().path == file.path,
              (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? Int.max <= 256 * 1024 else { throw BackgroundTaskError.invalidConfiguration }
        let data = try Data(contentsOf: file, options: [.uncached])
        guard data.count <= 256 * 1024 else { throw BackgroundTaskError.invalidConfiguration }
        let value = try JSONDecoder().decode(BackgroundScheduleState.self, from: data)
        try value.validate(); return value
    }
    func save(_ value: BackgroundScheduleState) throws {
        try value.validate()
        guard directory.resolvingSymlinksInPath().path == directory.path, file.resolvingSymlinksInPath().path == file.path else { throw BackgroundTaskError.invalidConfiguration }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(value)
        guard data.count <= 256 * 1024 else { throw BackgroundTaskError.invalidConfiguration }
        try data.write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
