# 迁移残留核对（只读，未删除）

最新失败：Apple Developer 的 CoreSimulator 与 IB Support 模拟器文件被系统拒绝读取。

| UUID | 状态 | 原件已删除 | 来源 | 目标子目录 |
| --- | --- | --- | --- | --- |
| 4E7A049D-F4CA-4662-8DDB-B476D5EB70CD | completed | True | /Users/pe7er/Library/Android | .DS_Store, archives, backup, data |
| 8D50ADB6-8624-4BB7-BA6C-953B823F7079 | rolledBack | False | /Users/pe7er/Library/Developer | .DS_Store |
| 29FBB681-ABB4-4DD8-883E-2CCCA56B97CC | completed | True | /Users/pe7er/.android | .DS_Store, archives, backup, data |
| C948F4B4-F4D6-4175-B85C-D3704E950DC0 | completed | True | /Users/pe7er/Library/Huawei | .DS_Store, archives, backup, data |
| 2EF67ADD-B6E2-4CF4-A2D2-191120F417B5 | completed | True | /Users/pe7er/.nvm | .DS_Store, archives, backup, data |
| 2A34A3C7-12F5-446B-8244-B60A03B1D1CE | rolledBack | False | /Users/pe7er/Library/Developer | .DS_Store |
| 982A166D-F3AB-4D0D-A3E6-B8B68F2C1207 | rolledBack | False | /Users/pe7er/Library/Android | .DS_Store, backup |
| CB34E9C7-AA47-42E2-AFE0-B3F92110A545 | rolledBack | False | /Users/pe7er/Library/Developer | .DS_Store, backup |
| FDF377F5-7B3F-472C-9BED-26E2A83EC387 | completed | True | /Users/pe7er/.vscode | .DS_Store, archives, backup, data |
| 39C4F9E6-B5AA-43E0-B92A-CAA75BE033F4 | rolledBack | False | /Users/pe7er/Library/Developer | .DS_Store, backup |
| 2D054484-B22D-4B7F-9C80-607DF08EF043 | completed | True | /Users/pe7er/.npm | .DS_Store, archives, backup, data |
| D4F17D76-E39C-4293-9D75-EDD240FBFB87 | completed | True | /Users/pe7er/.cache | .DS_Store, archives, backup, data |
| 20159DE8-E4D9-4D9A-BEF1-37FD782ED717 | rolledBack | False | /Users/pe7er/Library/Android |  |

## 修复与验证状态

- 日志：8D50ADB6 的基线校验在 2026-12-10T02:21:23Z 完成；tar 在 04:15:48Z 因模拟器 CoreSpotlight / locationd / Health 等路径 Operation not permitted 失败。不能把 helper 能读取直接当作 tar 子进程也有读取权限。
- 加入仅迁移预检启用的普通文件打开检查（O_NOFOLLOW，并核对 inode/device），发现阶段仍只读取元数据；拒绝访问会记录具体路径。该检查防止可预判错误，但不能保证消除 tar 子进程的系统保护限制。
- 新增“清理失败任务残留”入口：仅回收已 rolledBack、originalRemoved=false、来源为真实当前用户目录、没有原件或恢复暂存、磁盘身份匹配且事务子项在允许列表中的任务。Trash 失败保留数据与记录。历史 JSON 归档到 ArchivedFailures，重建 JSON5 映射；成功迁移、来源链接、未知子项、保留原件均不处理。
- maco-read-access-final-tests.log：105 项测试，0 失败；覆盖读取权限拒绝、回收成功、回收失败保留记录、暂存原件拒绝回收。maco-residue-build.log：签名 Debug 构建成功。
- 当前尚未更新运行中的 Maco，也没有执行真实回收、配置归档或重试迁移。本次环境的本机 UI 工具不可用，声明的 computer-use SKILL.md 路径实际不存在；未改用脚本迁移或删除用户文件。需通过 Maco 实际执行后记录结果。

## 压缩路径调整（待真实迁移验证）

确认先前失败文件可以被当前会话直接读取，且旧日志已记录相同任务的内容基线校验成功。不能将错误武断归因为普通目录授权缺失。

创建压缩流统一使用 `--format=pax --no-mac-metadata --xattrs --acls`，避免再次使用 copyfile 的 AppleDouble 元数据处理路径。实体 AppleDouble 文件继续使用已有编码方案，仍由清单逐字节验证资源叉和扩展属性；解压保留 `--mac-metadata` 以兼容旧档案。本改动是待实机确认的权限修复候选，测试成功不代表已经证明生产错误根因。

参考：[bsdtar 手册](https://manpages.debian.org/unstable/libarchive-tools/bsdtar.1.en.html) 与 [libarchive 参数实现](https://github.com/libarchive/libarchive/blob/master/tar/bsdtar.c)。

`maco-pax-permission-final-tests.log`：74 项迁移测试通过；包括真实 7z、资源叉、ACL、扩展属性、实体 AppleDouble、恢复和取消。`maco-pax-permission-final-build.log`：签名 Debug 构建成功并严格深度验证通过。待更新包：`/Volumes/WD_BLACK/.maco-codex-validation/2026-12-05/Maco-PAX-Permission-Fix.zip`。

本机界面工具仍缺失，computer-use 技能目录为空；未通过终端替代 Maco 进行迁移或实际回收，未覆盖运行中应用。待恢复界面连接后，先确认空闲并正常更新，再在 Maco 内执行残留清理、检查 Apple 开发数据方案并验证压缩迁移。若仍失败，应保留具体路径及子进程状态继续定位，不把本候选改动宣称为已经解决真实迁移失败。

## 14:33 后重新核对

最后仍在内置盘的项目为 `~/Library/Developer`。Huawei、Android、.android、npm、nvm、VS Code、用户缓存均为指向已完成任务 data 目录的外置链接。journal 未发现进行中的任务。

6 个 rolledBack UUID 目录占盘合计约 41.04 GB（38.22 GiB）：39C4F9E6 约 8.52 GB、982A166D 约 21.44 GB、CB34E9C7 约 11.08 GB，其余几乎为空。此为只读统计，不是已释放空间。Android 的旧失败任务来源如今为指向另一已完成任务的链接，不能只凭“来源不是实体目录”就删；需核对成功任务引用后处理。所有成功目录及备份仍保留，未执行真实清理或迁移。本机界面工具与技能文件仍缺失。

## 重启后实际重试（15:44 起）

新增仅 Debug 可用的 Maco 本机维护入口：`Maco --migration-maintenance retry|clean <既有回滚任务UUID>`。不接受任意路径或命令；读取现有私有 journal 与书签，调用同一个 MigrationEngine.prepare/migrate/cleanFailedResidue，保留占用、授权、磁盘、清单校验和回滚检查。未用脚本复制或删除用户目录。事件写入 maintenance.started / maintenance.finished / maintenance.failed。普通启动和 Release 构建不执行维护命令。

实际安装更新、严格签名验证后第一次重试在压缩自检中停留。对 helper 4917 的 1 秒采样确认 MigrationWorkBudget.check 在非严重压力下反复把 deadline 更新为 now+0.05，形成无限等待。修改为非严重压力下降低 CPU/IO 预算，严重内存或温度压力仍停止。32 项资源控制测试通过，签名 Debug 构建通过。

停止尚处于自检阶段的第一次尝试（没有移动来源），更新后重新由 Maco 发起 retry。新进程 5967 于 07:47:58Z 通过压缩组件自检，并进入 measure（完整容量与文件读取检查）。当前还不能宣称迁移完成或空间释放。

07:48:54Z（本地15:48:54）完整容量与读取检查成功：47,501,057,048 字节、377,524 文件。新任务 B5994CA7-605A-4367-8F1B-9BCC1E7A483F 已进入准备阶段；停止开发任务后于07:49:12Z启动源内容基线校验。07:51:11Z已读约7.85GB，waiting=false，原件尚未移动。进程5967持续运行；这不是迁移完成记录。旧失败残留尚未执行回收，不能记录为空间已释放。

## 16:22–16:27：按用户要求先清理失败数据

向本次压缩任务所属 7zz 子进程发送正常退出请求后，Maco 自行完成回滚；B5994CA7 记录为 rolledBack、originalRemoved=false，未完成分包由原有失败清理逻辑删除。没有再发起迁移。

新增维护批量清理复用 MigrationEngine。第一轮由 Maco 回收/归档 25 个失败任务，保留 7 个失效书签/父目录已迁移的旧记录。补齐已验证成功父项目的授权复用与路径映射检查后，第二轮回收/归档其余 7 个失败记录，另回收自检中断留下的空 UUID 目录 E10C1274。活跃 journal 中 rolledBack 记录为 0，ArchivedFailures 保留 32 份诊断记录；不是永久删除历史。

实际核对：Maco-Migrations 仅剩 Android、.android、Huawei、npm、nvm、VSCode、用户缓存的 7 个成功 UUID 目录及 directory-map.json5；这些原路径均为存在的外置链接。~/Library/Developer 仍为存在的真实内置目录。成功项目和内置原件未删除。

大块失败副本已通过 FileManager.trashItem 移至 /Volumes/WD_BLACK/.Trashes/501：
- 39C4F9E6-B5AA-43E0-B92A-CAA75BE033F4：8,323,124 KiB
- 982A166D-F3AB-4D0D-A3E6-B8B68F2C1207：20,937,204 KiB
- CB34E9C7-AA47-42E2-AFE0-B3F92110A545：10,820,116 KiB
合计约 41.04 GB（38.22 GiB），仍占用外置盘空间，未永久删除，也未清空其他废纸篓内容。要释放该部分空间须另行确认永久删除范围。

maco-clean-all-final-tests.log：76 项迁移测试通过（包含成功迁移接管旧失败任务、已迁移父目录的旧子项目、Trash 失败保留数据等）；maco-clean-all-final-build.log 签名构建成功，安装后严格深度签名校验通过。清理实际由已安装 Maco 的维护入口执行，两轮日志 maintenance.finished 分别为 cleaned=25/skipped=7 与 cleaned=7/skipped=0/empty=1。

## 按用户明确要求改为直接拷贝（16:37 起）

用户要求重新迁移 Apple 开发数据并明确禁用 7z。Debug 维护入口新增 retry-direct；可从 ArchivedFailures 读取指定已安全回滚的 journal UUID，只复用原来源、目标及目录授权，创建 transferMethod=direct 的全新请求，重新 prepare/migrate，不修改归档记录或复用失败清单。

maco-direct-retry-tests.log：76 项迁移测试通过（含归档记录按 UUID 读取）；maco-direct-retry-build.log 签名 Debug 构建成功。确认无进行中任务、来源 ~/Library/Developer 为真实目录后更新安装并通过严格签名校验。Maco 进程12950于08:37:42Z实际执行 retry-direct B5994CA7，日志 maintenance.transfer_method 明确为 direct，直接进入 measure，未运行 7z 自检或创建压缩包。

此时处于迁移前容量/文件读取检查，尚未复制完成、切换原路径或删除内置原件。此前回收至外置废纸篓的约41GB仍未永久删除。

08:38:38Z 创建直接拷贝新任务 4B9E3EA1-495E-4C2D-8C6E-CDEBC2CA69F9；journal 中 transferMethod=direct、originalRemoved=false。08:38:56Z进入源内容校验，08:39:09Z已读取约0.92GB，waiting=false。未发现 tar/7zz 工作进程。任务继续由安装后的 Maco 进程12950在后台执行，尚未完成。

## 只读后台迁移查看界面

直接拷贝任务 4B9E3EA1 于 08:54:54Z 因“迁移内存达到安全上限”结束，已回滚并保留原件，不能再报告正在迁移。本次仅开发查看界面，没有自动重试或清理该任务。

新增主窗口侧栏“后台迁移任务”与独立 --view-background-migrations 查看模式：每2秒读取 journal 和有限日志尾部，显示实际阶段计数、总进度、方法、容量、原路径/目标、原件状态、结果原因及阶段列表。完成、失败任务继续显示；实时记录超过15秒未更新或发布进程不存在时不标记运行中。没有迁移操作按钮，也不解析/消费授权书签来访问项目文件。

410 项完整回归通过（maco-background-view-final-tests.log），签名 Debug 构建及严格深度签名通过（maco-background-view-final-build.log），项目/中英文 strings 与 git diff --check 通过。原生测试渲染验证列表、详情、失败原因和滚动布局。安装前确认活动任务为空，正常停止旧 Maco 后更新应用；当前已通过安装版 Maco --view-background-migrations 启动独立查看窗口（PID18405），没有启动 XPC 迁移 helper。

对全部50份活动与归档 journal 的 SHA-256 比较确认启动查看窗口前后内容完全一致；没有启动、恢复、暂停、取消或清理任务。只读架构说明见 docs/architecture/background-migration-viewer.md。

## Computer Use 请求与失败分析（只读分析，未重试）

用户明确要求通过 Computer Use 操作软件界面。本会话工具清单中没有 Computer Use/CUA 入口，对应技能目录仍没有 SKILL.md；Plugin Management 搜索 Computer Use 没有返回匹配的可连接入口。没有将 CLI 维护入口再次当作界面操作，没有发起迁移，也没有修改配置或清理数据。

本次核实的直接拷贝时序：08:52:37Z（16:52:37）源基线验证完成；08:52:42Z进入 backingUp；08:54:54Z（16:54:54）触发2 GiB内存预算，安全回滚，originalRemoved=false。最后备份进度上报为0字节，不能由此推断没有创建任何暂存目录。当前没有未结束迁移。

辅助进程日志 ~/Library/Logs/Maco/migration.log 中 PID12956 的 manifest.completed：08:52:32Z生成539,322条完整清单、估算287,853,752字节；08:53:41Z再次生成539,322条元数据清单、估算254,027,180字节。每份分别小于512MiB清单预算，并不代表整个迁移同时驻留的清单和临时对象都低于2GiB。

代码确认：MigrationVerificationService 保留baseline并编码PropertyList，MigrationVerificationWorker在主进程下载完整编码Data再解码为另一份Manifest；MigrationBackgroundJobService的copyBackup再次读取全部元数据；MigrationFileCopier又创建排序路径数组和文件数组。MigrationWorkBudget.systemSample以helper phys_footprint加主程序resident_size计账。缺少失败瞬间各项内存采样，所以这些是有证据的内存峰值风险点，尚不能单凭日志断言唯一根因或具体哪份分配超过上限。

建议实施顺序：
1. 增加内存拒绝日志：helper与主程序各自footprint、阶段、清单条数/估算/序列化大小、拷贝队列长度、预算上限。统一采样口径，避免UI开销和迁移工作内存混为不可解释的“关闭其他窗口”。
2. 清单改成外置盘/事务目录中的可恢复索引（如SQLite），按页生成、拷贝与校验；XPC只传进度、摘要和游标，不传回整份清单。保证父目录先创建、符号链接边界、逐文件摘要与扩展属性校验仍成立。
3. 复用同一份基线，去除copyBackup第二次全量清单与全量排序数组；有界工作队列和缓冲，阶段完成及时释放序列化临时数据。先压低峰值，再根据实测调整预算，不能直接取消内存保护。
4. 用至少约60万条目的独立临时夹具做内存峰值、回滚、暂停/重启续传、实时界面测试，通过后再经Computer Use在真实界面重试。

Apple开发数据另外需要兼容性策略：DerivedData、Archives可按Xcode官方位置设置分项配置；CoreSimulator不能仅以文件复制/符号链接校验通过作为应用可用证明。该建议不等于这次内存错误是系统禁止迁移导致。

## 落盘基线内存修复与安装（2026-12-10）

按用户授权实施 SQLite 清单：外置事务目录生成索引，每2048条提交，封存后发布小引用；XPC 不再传整份 PropertyList。拷贝、压缩列表、同步与解包重命名流式处理并复用基线，最多四个工作线程，不建立完整排序路径数组。重启续传先验证来源，再复用同一份封存索引。目录创建与元数据恢复保持父先子后、子先父后顺序；逐文件内容、属性、链接以及恢复保护继续保留。

保留默认2GiB及系统临界压力保护，主程序/helper统一 physical footprint 统计。超限日志新增 workerBytes/clientBytes/usedBytes/limitBytes。macOS Foundation将 `/private/var` 简写为 `/var`，SQLite NOFOLLOW 不接受该中间链接；使用 realpath 的物理路径打开已检查索引，未禁用 NOFOLLOW。

最终完整回归413项、0失败（manifest-tests.log）。614,400条压力测试采样 footprint 起点50,088,512字节、峰值58,935,936字节，增量8,847,424字节，引用359字节，包含四线程穷尽游标；这是测试进程指标，不是真实开发目录迁移的峰值。覆盖已封存基线重开、来源变化拒绝续传、引用身份检查及已有拷贝/压缩/回滚用例。签名Debug构建成功，工程/中英文strings语法和 git diff --check 通过。

确认18份活动历史均为终态且无运行中 Maco/helper 后，备份旧应用到验证目录 Maco-before-disk-manifest.app，安装更新 `/Users/pe7er/Applications/Maco.app`，严格深度签名通过。主可执行文件、Debug动态库、helper SHA-256与构建产物一致。已正常启动安装版（PID26551，helper26557）。50份活动及归档journal前后SHA-256完全一致，`~/Library/Developer`仍是内置真实目录。

磁盘管理页新增独立“Xcode 官方路径设置指南”，中英本地化，分别说明DerivedData/Archives设置、旧数据处理、应用验证与恢复默认路径，链接Apple官方文档。另见 xcode-official-locations.md 与 ../architecture/disk-backed-migration-manifest.md。

Computer Use/CUA工具仍未提供，插件能力搜索也未返回对应入口。因此真实界面迁移验证仍未完成，没有用维护CLI、脚本或其他入口冒充Computer Use执行迁移，没有重试或删除Apple开发数据。
