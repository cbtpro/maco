# 文件系统公共基础层

`Maco/Infrastructure/FileSystem` 是应用内部的公共基础层，由主应用和迁移辅助进程编译同一份源码；卷信息与磁盘采样也供登录后台服务使用。该目录依赖 Foundation / Darwin，设备读写统计使用系统 IOKit，不依赖功能页面、迁移模型、应用适配规则或 SwiftUI。当前按目录组织，没有新增需要独立签名或分发的框架。

## 职责与接口

| 能力 | 接口 | 调用约定 |
| --- | --- | --- |
| 容量查询 | `DiskSpaceProviding` / `LocalVolumeInspector.space(at:)` | 可单独读取总容量和可用空间；不要求磁盘符合迁移条件 |
| 卷属性查询 | `VolumeInspecting` / `LocalVolumeInspector.volume(at:)` | 返回卷 ID、格式、内置/外置、本地/远程、可写性、链接支持及空间信息 |
| 已挂载卷 | `LocalVolumeInspector.mountedDisks(localOnly:)` | 返回可完整读取属性的可见卷；可先排除远程卷，再由功能筛选 |
| 概况存储卷 | `StorageVolumesProviding` / `LocalVolumeInspector.storageVolumes()` | 返回可见的本地卷名称、挂载位置、内置/外置、只读标记、格式和容量；不要求链接支持、可写性或 Apple 格式，单卷容量读取失败仍保留条目 |
| 设备读写计数 | `DiskIOProviding` / `LocalDiskIOReader` | 从挂载设备的 I/O Registry 父链定位 `IOBlockStorageDriver`，读取累计字节数和注册表设备 ID；APFS 卷追溯到后端整盘，不能唯一归属的多设备路径返回不可用 |
| 文件系统格式 | `DiskFileSystem` | 读取格式、展示名称、识别 Apple 原生格式；不决定某项功能能否操作该卷 |
| 同盘移动 | `DirectoryOperating` / `LocalDirectoryOperations` | 文件或目录同盘原子改名；目标必须不存在，包括不能占用悬空链接的位置；跨盘返回 `EXDEV` |
| 路径链接 | `DirectoryLinks` | 创建、校验和移除指定目标的链接；移除使用 `unlink`，不会递归删除替换后的目录 |
| 目录授权 | `DirectoryLocation` / `DirectoryAccessProviding` | 复用安全作用域书签；访问结束调用释放闭包，重复释放不会重复扣减授权计数 |
| 落盘同步 | `FileSystemDurability` | 文件/目录 `fsync`；调用方安排事务同步顺序和错误恢复 |

低层操作不会打开授权界面、遍历海量文件或默默申请权限。`DirectoryAccessRelease` 同时在闭包释放时平衡权限，避免未来调用方遗漏显式释放。预览和隔离测试宿主仍拒绝真实安全作用域访问。

## 业务层保留的规则

迁移功能继续负责源目录白名单、Apple 格式要求、外置目标条件、应用退出、资源限额、备份、逐文件校验、跨盘复制、原路径切换、暂停恢复和失败回滚。缓存清理继续决定可重建数据范围、命令优先策略和永久删除确认。

公共移动接口只负责同盘改名。跨盘应用数据搬移通过 `MigrationEngine` 的完整事务执行，不能将 `FileManager.moveItem` 的复制/删除回退当成已验证迁移。公共层也不提供不带业务确认和白名单的递归清理入口。

系统调用错误由基础层原样上抛，功能层负责翻译成适合用户的说明。容量查询可以独立于完整卷属性读取，避免概览页因卷 ID 或链接能力缺失而丢失可显示的空间信息。

## 现有接入点

- 概览：`LocalSystemOverviewProvider` 注入 `StorageVolumesProviding`；`OverviewViewModel` 监听挂载、卸载和重命名通知自动刷新。`StorageVolume.used` / `usedFraction` 保留未知值并处理零容量，界面按卷展示，不累加可能共享空间的 APFS 卷。
- 系统监控：`SystemMetricsSampler` 在辅助进程中采集 `StorageVolume` 列表，由 `BackgroundSystemSnapshot` 传回；与概览共用 `StorageVolumeCard`，每次采样替换完整列表以移除已弹出的磁盘。快照的可选列表字段兼容旧版快照与定时任务历史。

读写速度由客户端比较相邻 `DiskIOCounter`，使用字节差除以 `systemUptime` 差；不使用累计字节除以开机时长，也不依赖可能校时的墙上时间。首次采样、设备 ID 改变、计数器回退、后台进程重启、采样失败与离开监控页面均重新建立基线，避免伪造零速或异常尖峰。没有实际字节变化的有效采样才显示 `0 B/s`。多个卷若属于同一设备，会显示同一设备的整盘速度，界面标明包含该磁盘的所有卷。可选计数字段兼容旧快照，单盘不可采集不会阻断 CPU、内存或其他磁盘。

系统计数定义见 Apple 的 [读取字节计数](https://developer.apple.com/documentation/iokit/kioblockstoragedriverstatisticsbytesreadkey)、[写入字节计数](https://developer.apple.com/documentation/iokit/kioblockstoragedriverstatisticsbyteswrittenkey)；采集不启动 `iostat`、不递归扫描目录，也不执行测速写入。

`SystemMonitorViewModel` 在主界面维护每盘的 `DiskIOTrend`，仅复用已有采样结果；按单调时间保留最近 300 秒、每盘最多 180 点，磁盘卸载时移除对应历史。采样失败、计数回退或暂停时切分线段，不插入零值；设备或后台进程身份改变时清空旧历史。`DiskIOChart` 使用 [Swift Charts 的多序列折线](https://developer.apple.com/documentation/charts/linemark)，每盘独立纵轴，以实线/虚线区分读写，并通过 `ChartProxy` 支持悬停/拖动检视。趋势不写入后台快照或定时任务历史。
- 磁盘管理：`MigrationDiskDiscovery` 使用公共挂载卷发现，再应用迁移规则。
- 迁移、恢复和回滚：`MigrationEngine` 注入 `VolumeInspecting`、`DirectoryAccessProviding` 和 `DirectoryOperating`。
- 7z 中断恢复：辅助进程使用公共同盘改名保留中断副本。
- 原路径切换：`SymbolicLinkMigrationRedirector` 调用 `DirectoryLinks`。
- 日志事务记录及副本同步：`MigrationDurability` 保留清单遍历，底层同步调用 `FileSystemDurability`。

`MigrationLocation`、`MigrationVolume` 等旧名称暂用类型别名兼容既有调用与测试；`LocalMigrationVolumes`、`SecurityScopedMigrationAccess` 仅保留迁移错误提示适配。`DirectoryLocation` 保持 `path`、`bookmark` 的 Codable 字段，既有任务记录和目录授权无需迁移或重新授予。

## 新功能接入示例

```swift
struct FolderAction {
    var volumes: VolumeInspecting = LocalVolumeInspector()
    var directories: DirectoryOperating = LocalDirectoryOperations()

    func inspect(_ url: URL) throws -> DiskVolume {
        try volumes.volume(at: url)
    }

    // 调用方先完成目录授权、业务校验和操作记录。
    func rename(_ source: URL, to destination: URL) throws {
        try directories.moveWithinVolume(from: source, to: destination)
    }
}
```

新增页面只负责展示和转发意图，ViewModel / 业务服务通过上述协议调用公共层。测试可注入协议实现，真实系统调用的回归使用 UUID 临时目录，避免修改用户数据。
