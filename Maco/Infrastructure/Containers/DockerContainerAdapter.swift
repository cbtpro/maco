import CryptoKit
import Darwin
import Foundation

protocol ContainerEngineAdapting: Sendable {
    func environments() async throws -> [ContainerEnvironment]
    func snapshot(_ environment: ContainerEnvironment, metrics: Bool) async throws -> ContainerSnapshot
    func logs(_ environment: ContainerEnvironment, id: String) async throws -> ContainerLog
    func space(_ environment: ContainerEnvironment) async throws -> ContainerSpaceReport
    func cleanupPreview(_ environment: ContainerEnvironment) async throws -> ContainerCleanupPreview
    func lifecycle(_ environment: ContainerEnvironment, action: ContainerRequest.Lifecycle, id: String) async throws
}

struct DockerContainerAdapter: ContainerEngineAdapting {
    private static let imageProbe = BoundedFileProbe<ContainerDiskImage>()
    private static let configurationProbe = BoundedFileProbe<Data>()
    var runner: BoundedProcessRunning = BoundedProcessRunner()
    var executable: @Sendable () throws -> URL = DockerContainerAdapter.locateCLI
    var home = UserDirectories.home
    static func locateCLI() throws -> URL {
        var roots = [URL(fileURLWithPath: "/Applications"), UserDirectories.home.appendingPathComponent("Applications")]
        roots += (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []).map { $0.appendingPathComponent("Applications") }
        let candidates = [URL(fileURLWithPath: "/usr/local/bin/docker"), URL(fileURLWithPath: "/opt/homebrew/bin/docker")]
            + roots.flatMap { [$0.appendingPathComponent("Docker.app/Contents/Resources/bin/docker"), $0.appendingPathComponent("OrbStack.app/Contents/MacOS/xbin/docker")] }
        var permissionDenied = false
        for value in candidates {
            let path = value.resolvingSymlinksInPath()
            guard FileManager.default.isExecutableFile(atPath: path.path) else { continue }
            guard let handle = try? FileHandle(forReadingFrom: path) else { permissionDenied = true; continue }
            let magic = try? handle.read(upToCount: 4); try? handle.close()
            if let magic, [[0xcf,0xfa,0xed,0xfe],[0xca,0xfe,0xba,0xbe],[0xca,0xfe,0xba,0xbf],[0xfe,0xed,0xfa,0xcf]].contains(Array(magic)) { return path }
        }
        if permissionDenied { throw ContainerFailure("已发现 Docker 客户端，但读取权限不足，请授权客户端所在目录后重试。") }
        throw ContainerFailure("未找到 Docker 客户端，请安装或打开 Docker Desktop / OrbStack 后重试。")
    }
    private func call(_ arguments: [String], timeout: TimeInterval = 6, tail: Bool = false, limit: Int = 2 * 1024 * 1024) async throws -> BoundedProcessOutput {
        let tool = try executable(), runner = runner
        var environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "DOCKER_CLI_HINTS": "false"]
        environment["DOCKER_CONFIG"] = home.appendingPathComponent(".docker").path
        let result = try await Task.detached(priority: .utility) { try runner.run(executable: tool, arguments: arguments, environment: environment, timeout: timeout, maximumBytes: limit, keepTail: tail) }.value
        guard result.status == 0 else {
            let message = ContainerDecoding.safeMessage(result.stderr.isEmpty ? result.stdout : result.stderr)
            throw ContainerFailure(message.isEmpty ? "容器引擎请求失败，请确认引擎正在运行。" : message)
        }
        return result
    }
    func environments() async throws -> [ContainerEnvironment] {
        struct Context: Decodable { let Name: String; let DockerEndpoint: String; let Current: Bool; let Description: String?; let Error: String? }
        let values = try ContainerDecoding.lines(Context.self, await call(["context", "ls", "--format", "{{json .}}"], timeout: 3).stdout)
        guard values.count <= 64 else { throw ContainerFailure("容器连接数量超过上限。") }
        return values.filter { !$0.Name.isEmpty && $0.Name.utf8.count <= 128 && !$0.Name.hasPrefix("-") && $0.Name.rangeOfCharacter(from: .controlCharacters) == nil }.map { value in
            let id = SHA256.hash(data: Data((value.Name + "\n" + value.DockerEndpoint).utf8)).map { String(format: "%02x", $0) }.joined()
            let local = value.DockerEndpoint.hasPrefix("unix:///")
            let kind = value.Name == "orbstack" || value.DockerEndpoint.contains(".orbstack/") ? "OrbStack" : (value.Name == "desktop-linux" || value.Description?.contains("Docker Desktop") == true ? "Docker Desktop" : "Docker")
            var endpoint = URLComponents(string: value.DockerEndpoint)
            endpoint?.password = nil; endpoint?.query = nil
            return .init(id: id, name: value.Name, kind: kind, endpoint: endpoint?.string ?? "连接地址不可显示", isCurrent: value.Current, isLocal: local,
                message: local ? (value.Error?.isEmpty == false ? "连接配置有错误，请在容器工具中检查。" : nil) : "远程连接仅识别，第一版暂不连接或执行操作。")
        }
    }
    private func prefix(_ environment: ContainerEnvironment) throws -> [String] {
        guard environment.isLocal else { throw ContainerFailure("此版本只连接本地容器引擎。") }
        return ["--host", environment.endpoint]
    }
    static let listFormat = #"{"id":{{json .ID}},"name":{{json .Names}},"image":{{json .Image}},"state":{{json .State}},"status":{{json .Status}},"project":{{json (.Label "com.docker.compose.project")}},"service":{{json (.Label "com.docker.compose.service")}},"ports":{{json .Ports}}}"#
    static let inspectFormat = #"{"id":{{json .Id}},"imageID":{{json .Image}},"health":{{with (index .State "Health")}}{{json .Status}}{{else}}null{{end}},"exitCode":{{json .State.ExitCode}},"restartCount":{{json .RestartCount}},"oomKilled":{{json .State.OOMKilled}},"mounts":{{json .Mounts}}}"#
    func snapshot(_ environment: ContainerEnvironment, metrics: Bool) async throws -> ContainerSnapshot {
        let prefix = try prefix(environment)
        struct Row: Decodable { let id: String; let name: String; let image: String; let state: String; let status: String; let project: String; let service: String; let ports: String }
        let rows = try ContainerDecoding.lines(Row.self, await call(prefix + ["ps", "--all", "--no-trunc", "--format", Self.listFormat]).stdout)
        var values = rows.map { ContainerInstance(id: $0.id, name: $0.name, image: $0.image, state: $0.state, status: $0.status, project: $0.project, service: $0.service, ports: $0.ports) }
        guard values.allSatisfy({ ContainerDecoding.validID($0.id) }), values.count <= 1000 else { throw ContainerFailure("容器列表格式无效或超过 1000 项。") }
        var warnings: [String] = []
        let truncated = values.count > 200
        if truncated { values = Array(values.prefix(200)); warnings.append("仅展示前 200 个容器，请使用容器工具管理更多对象。") }
        if !values.isEmpty {
            struct Mount: Decodable { let type: String; let Name: String?; let Source: String; let Destination: String; let RW: Bool; enum CodingKeys: String, CodingKey { case type = "Type"; case Name, Source, Destination, RW } }
            struct Detail: Decodable { let id: String; let imageID: String; let health: String?; let exitCode: Int; let restartCount: Int; let oomKilled: Bool; let mounts: [Mount] }
            do {
            let details = try ContainerDecoding.lines(Detail.self, await call(prefix + ["container", "inspect", "--format", Self.inspectFormat] + values.map(\.id)).stdout)
            let grouped = Dictionary(details.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in values.indices {
                if let detail = grouped[values[index].id] {
                    values[index].imageID = detail.imageID; values[index].health = detail.health; values[index].exitCode = detail.exitCode
                    values[index].restartCount = detail.restartCount; values[index].oomKilled = detail.oomKilled
                    values[index].mounts = Array(detail.mounts.prefix(64)).map { .init(type: $0.type, name: $0.Name, source: $0.Source, destination: $0.Destination, readOnly: !$0.RW) }
                }
            }
            } catch { warnings.append("容器详情暂不可用或状态已变化，基础列表仍可查看，请刷新重试。") }
        }
        var samples: [ContainerMetric] = []
        let running = values.filter { $0.state == "running" }
        if metrics && !running.isEmpty {
            do {
                struct Stats: Decodable { let ID: String; let CPUPerc: String; let MemUsage: String; let MemPerc: String; let NetIO: String; let BlockIO: String; let PIDs: String }
                let rows = try ContainerDecoding.lines(Stats.self, await call(prefix + ["stats", "--no-stream", "--no-trunc", "--format", "{{json .}}"] + running.map(\.id), timeout: 5).stdout)
                samples = rows.compactMap { row in
                    guard let value = running.first(where: { $0.id == row.ID || $0.id.hasPrefix(row.ID) && row.ID.count >= 12 }) else { return nil }
                    let memory = row.MemUsage.components(separatedBy: "/")
                    return .init(id: value.id, cpuPercent: ContainerDecoding.percent(row.CPUPerc), memoryBytes: memory.first.flatMap(ContainerDecoding.size), memoryLimit: memory.count == 2 ? ContainerDecoding.size(memory[1]) : nil, memoryPercent: ContainerDecoding.percent(row.MemPerc), networkIO: row.NetIO, blockIO: row.BlockIO, pids: row.PIDs)
                }
            } catch { warnings.append("资源采样暂不可用，容器状态仍可查看。") }
        }
        return .init(updatedAt: Date(), containers: values, metrics: samples, warnings: warnings, truncated: truncated)
    }
    func logs(_ environment: ContainerEnvironment, id: String) async throws -> ContainerLog {
        guard ContainerDecoding.validID(id) else { throw ContainerFailure("容器 ID 无效。") }
        let result = try await call(prefix(environment) + ["logs", "--timestamps", "--tail", "1000", id], tail: true, limit: 256 * 1024)
        let data = result.stdout + result.stderr
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #"\u001B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        return .init(containerID: id, text: text, updatedAt: Date(), truncated: result.truncated)
    }
    func space(_ environment: ContainerEnvironment) async throws -> ContainerSpaceReport {
        struct Row: Decodable { let type: String; let TotalCount: String; let Active: String; let Size: String; let Reclaimable: String; enum CodingKeys: String, CodingKey { case type = "Type"; case TotalCount, Active, Size, Reclaimable } }
        let rows = try ContainerDecoding.lines(Row.self, await call(prefix(environment) + ["system", "df", "--format", "{{json .}}"], timeout: 12).stdout)
        var categories = rows.map { ContainerSpaceCategory(id: $0.type, name: $0.type, totalCount: Int($0.TotalCount) ?? 0, activeCount: Int($0.Active) ?? 0, bytes: ContainerDecoding.size($0.Size), reclaimableBytes: ContainerDecoding.size($0.Reclaimable)) }
        // df omits some empty/non-counted volumes; retention count uses the complete volume list.
        let volumeOutput = try await call(prefix(environment) + ["volume", "ls", "--quiet"])
        let volumeCount = volumeOutput.stdout.split(separator: 10).filter { !$0.isEmpty }.count
        if let index = categories.firstIndex(where: { $0.id == "Local Volumes" }) { categories[index].totalCount = volumeCount }
        let home = home
        let image = environment.kind == "Docker Desktop" ? Self.imageProbe.read(home.path, timeout: 0.35, loader: { Self.dockerDiskImage(home: home) }) : nil
        return .init(updatedAt: Date(), categories: categories, diskImage: image, notices: ["引擎可回收空间是估算值，共享镜像层不能重复相加；引擎释放空间不等于 Mac 立即释放相同空间。", image == nil ? "当前未读取到宿主磁盘映像，实际占盘暂不可用。" : "磁盘映像逻辑大小与实际占盘分开展示，均不等于引擎内数据总和。"])
    }
    static func dockerDiskImage(home: URL) -> ContainerDiskImage? {
        func inspect(_ directory: URL) -> ContainerDiskImage? {
            for name in ["Docker.raw", "Docker.qcow2"] {
                let path = directory.appendingPathComponent(name).resolvingSymlinksInPath()
                var status = stat()
                if stat(path.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG {
                    return .init(path: path.path, logicalBytes: status.st_size, allocatedBytes: Int64(status.st_blocks) * 512)
                }
            }
            return nil
        }
        // Metadata and symlinks normally suffice; do not first open another application's private data.
        if let image = inspect(home.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data")) { return image }
        let settings = home.appendingPathComponent("Library/Group Containers/group.com.docker/settings-store.json")
        let data = configurationProbe.read(settings.path, timeout: 0.15) {
            let fd = open(settings.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? handle.close() }
            var status = stat()
            guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= 2 * 1024 * 1024 else { return nil }
            return try? handle.read(upToCount: 2 * 1024 * 1024)
        }
        if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["dataFolder", "DataFolder", "diskImageLocation"] {
                if let path = object[key] as? String, path.hasPrefix("/"), !path.contains("\0") {
                    let directory = URL(fileURLWithPath: path)
                    for folder in [directory, directory.appendingPathComponent("vms/0/data"), directory.appendingPathComponent("data")] {
                        if let image = inspect(folder) { return image }
                    }
                }
            }
        }
        return nil
    }
    func cleanupPreview(_ environment: ContainerEnvironment) async throws -> ContainerCleanupPreview {
        let snapshot = try await snapshot(environment, metrics: false), report = try await space(environment)
        struct Image: Decodable { let ID: String; let Repository: String; let Tag: String }
        let images = snapshot.truncated || snapshot.containers.contains(where: { $0.imageID.isEmpty }) ? [] : try ContainerDecoding.lines(Image.self, await call(prefix(environment) + ["image", "ls", "--no-trunc", "--format", "{{json .}}"]).stdout)
        let used = Set(snapshot.containers.map(\.imageID))
        var seen = Set<String>()
        var candidates = images.filter { !used.contains($0.ID) && seen.insert($0.ID).inserted }.prefix(300).map {
            ContainerCleanupCandidate(id: $0.ID, category: "image", name: $0.Repository + ":" + $0.Tag, reason: "当前没有容器引用；删除后再次使用需要重新拉取。")
        }
        candidates += snapshot.containers.filter { ["exited", "created", "dead"].contains($0.state) }.map {
            .init(id: $0.id, category: "container", name: $0.name, project: $0.project, reason: "当前未运行；删除会丢失容器可写层，停止状态不代表数据无用。")
        }
        return .init(updatedAt: Date(), candidates: candidates, categories: report.categories,
            retainedVolumeCount: report.categories.first(where: { $0.id == "Local Volumes" })?.totalCount ?? 0,
            notices: report.notices + ["本版仅预览，不执行删除；所有数据卷保留。候选项基于检查时的引用关系，实际执行前必须重新检查。"])
    }
    func lifecycle(_ environment: ContainerEnvironment, action: ContainerRequest.Lifecycle, id: String) async throws {
        guard ContainerDecoding.validID(id) else { throw ContainerFailure("容器 ID 无效。") }
        let options = action == .start ? [] : ["--time", "10"]
        _ = try await call(prefix(environment) + ["container", action.rawValue] + options + [id], timeout: 25, limit: 64 * 1024)
    }
}
