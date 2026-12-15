# 后台任务与辅助程序

Maco 将界面、任务编排和后台执行分开。SwiftUI / MVVM 展示状态和接收用户操作；迁移事务仍由 `MigrationEngine` actor 编排；耗时文件任务由应用内 XPC 辅助程序执行；退出 Maco 后仍需执行的定时任务由 `SMAppService` 管理的沙盒 LaunchAgent 执行。

## 执行边界

| 工作 | 执行位置 |
| --- | --- |
| 界面、授权、方案向导、状态、暂停/取消入口 | 主应用 MainActor |
| 迁移事务、检查点、回滚决策与原路径链接切换 | 主应用 MigrationEngine actor |
| 自动识别、容量扫描、视频壁纸扫描 | 按需 XPC 辅助进程 |
| 备份/复制/恢复、7z 自检/压缩/解包、缓存工具命令及白名单清理 | XPC 后台工作队列 |
| 内容哈希、原始基准清单、后续完整/剩余原件校验 | 独立 XPC 校验会话 |
| 备份/运行副本/恢复副本的落盘同步、已验证内置原件释放 | XPC 后台工作队列 |
| 系统监控采样 | 未开启登录服务时使用 XPC；开启后使用登录服务 |
| 主机、HTTP、DNS、TCP 实际探测 | XPC 或登录服务；网络监控现有展示/告警策略留在主应用 |
| 定时系统快照、磁盘空间检查、网络探测 | 登录后台服务；退出界面后继续 |

主界面的显示计时器、日历时钟和倒计时刷新不迁出，仅实际采样和任务执行交给辅助程序。网络监控已有的通知与 webhook 策略没有复制到登录服务；定时网络探测将结果保存在自动化页面中，不额外发送消息。登录后台服务不执行文件迁移或自动删除，也不提供任意 shell 接口。

## 共用接口和文件任务

`Infrastructure/BackgroundTasks` 提供 `MacoHelperXPC`、登录服务协议、连接封装、系统指标、探测实现、调度模型/存储以及调用者签名身份验证。`MigrationBackgroundWorker` / `MigrationBackgroundJobService` 替代原来仅以压缩命名的入口。7z 实现仍独立保留在 `MigrationArchiveTransfer`。

客户端与辅助程序必须属于同一用户，客户端签名须满足主应用标识及开发团队条件。任务使用有界 Codable 参数与类型化操作；返回进度、资源等待、完成/错误以及执行进程 PID。日志的 `background.started`、`background.completed` 与 `background.verification_*` 可以核对实际执行位置。暂停与取消控制传入工作线程，连接中断会取消该连接的文件任务。

同步任务仅接受 `syncBackup`、`syncData`、`syncRestore`，从迁移记录推导固定事务目录，不接受任意路径。原件清理还必须处于 completed、已记录 originalCleanupStarted、原路径链接属于本事务，且来源/目标卷与授权仍有效；它不负责决定是否可以删除。主应用在所有必要校验成功并提交检查点后才发出清理请求。

## 不可变校验会话

每次迁移、恢复或原件验证拥有独立连接。辅助程序首次完整读取基准，并在连接存活期间保留它；后续校验始终与这份基准比较。不能每次重读一个可能已改变的参考目录，否则原目录与副本同时变化时可能误判通过。

主应用仍需基准元数据计算容量和断点恢复。序列化基准只传输一次，采用二进制属性列表和最多 512 KiB 的分块，序列化大小上限 256 MiB；基准清单预算随总内存上限的四分之一分配，最多 512 MiB，显式较小限制仍生效；编码前后与主程序解码前后继续检查整体资源预算。传输完成后辅助程序释放序列化缓冲，保留原基准用于校验。主应用不再执行文件内容哈希。整个预算仍为协作式保护，不能当作操作系统的硬资源隔离。

I/O 节流跨读取块保留最多 50 毫秒调度信用，抵消 macOS 短计时器合并造成的过度等待；首次读取及暂停恢复后不预支信用。空闲时间不会累计无限突发额度，内存、系统压力、取消检查和完整内容校验仍继续执行。

校验只允许来源、备份、运行副本、保留原件、恢复暂存和原路径链接这些固定角色。每次工作重新检查书签、卷身份、目标苹果格式、目录白名单及链接所有权。非法路径、参考基准变化、进程中断或验证失败都会进入原有停止/回滚流程。连接关闭后不复用旧基准；重启恢复会重新建立并验证基准。

## 登录后台服务与调度

`MacoBackgroundAgent.app` 随主应用签名打包，由 `SMAppService.agent` 注册。Mach 服务名称使用独立后台任务 App Group 的子名称，主应用和登录服务均保留 App Sandbox；不新增全局 Mach 例外，也不安装 root 守护程序。用户可在自动化页面关闭服务，或在系统设置的登录项中禁止后台运行。

后台服务仅加入独立的 `<TeamID>.<MacoID>.background-tasks` 共享组，不加入日历组件共享组。任务配置和最近 100 次结果存放在此 App Group 的 `BackgroundTasks/schedules.json`。只有服务写入状态，界面通过受验证的 XPC 提交配置；格式或存储失败保留源文件并停止继续调度，不静默重建。日志写入同目录 `Logs/migration.log`，自动化页面复用现有操作日志视图查看。日志不记录探测地址、请求参数、凭证或文件内容。

第一批定时任务为系统状态快照、磁盘空间检查、网络探测。最多 32 个任务，间隔 1 分钟到 24 小时，新任务默认关闭；最多同时执行两个，运行中的任务不重复入队。下一次执行时间在开始前保存；休眠、退出或重启造成的逾期任务只补一次，不回放所有错过的周期。重启后需要用户登录且系统允许该后台项目，外置磁盘仍需保持连接。立即运行也会重置已启用任务的下一次时间。

现有网络监控在 Maco 运行时仍保留配置/告警计时，其实际探测已移到辅助进程。完全退出 Maco 后的独立检查由自动化页面中的已启用任务负责。DNS/ICMP 解析线程有并发上限，探测有超时，辅助进程连接错误不会被当作目标离线而触发网络告警。

参考：[Apple XPC](https://developer.apple.com/documentation/xpc)、[后台进程管理](https://developer.apple.com/documentation/appkit/managing-ongoing-background-processes-in-your-mac)、[SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)、[App Group 与 IPC](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.application-groups)。
