# 2026-12-12 Apple 开发数据直接拷贝界面验证

## 入口与范围

用户安装并指定 `/Volumes/WD_BLACK/Applications/Maco.app`，实际版本 `20261212.1`，严格深度签名通过。确认没有进行中的迁移后启动该路径的安装版。专用 Computer Use 工具未提供，使用系统已授权的辅助功能读取 Maco 可见控件并执行 AXPress，未用维护命令或脚本引擎代替软件迁移动作。

操作证据位于 `/Volumes/WD_BLACK/.maco-codex-validation/2026-12-12/ui-migration/`。最初通过坐标尝试打开按钮时误打开用户缓存的目录编辑框，已取消，没有保存修改；随后采用原生 AXDescription 精确匹配可见按钮，完成迁移向导。

## 已核对与开始

- 来源 `/Users/pe7er/Library/Developer`，47.51 GB 逻辑容量、46.51 GB 占盘、377,565 个文件。
- 只选择 Apple 开发数据；WD_BLACK 为 APFS，可用约1.49TB。
- 完成基础检查，传输页显示“直接迁移（低负载）（推荐）”，7z未选择；性能测试因系统繁忙采用默认安全策略，不阻止迁移。
- 最终页确认独立外置备份、原件同盘改名、建立软链接、Xcode/模拟器验证后单独清理。确认框选中后，通过“开始迁移”控件发起。
- 新任务 UUID `545036E1-87E2-4E38-B104-140CBD092613`，journal中 `transferMethod=direct`。
- Maco PID13513，迁移helper PID13521。03:25:55Z由软件对SimulatorTrampoline及CoreSimulatorService正常发送SIGTERM，03:25:56Z完成停止；03:25:57Z开始源基线校验。

## 内存与记录

独立只读观察器每5秒采样主程序与helper的physical footprint，记录 `memory.jsonl`；进度和终态记录 `status.jsonl`。Maco原有2GiB内存上限未改变。正式任务由软件执行，观察器不复制、重命名或删除应用数据。

当前仍在源校验阶段。03:30:02Z已处理15.28GB/63,945个文件，合计约149.8MiB，至此采样峰值262.5MiB。尚未证明完整迁移成功，原路径尚未切换；后续结果需继续补充。

### 源基线完成并进入正式拷贝

03:39:54Z helper记录 `manifest.index_completed`：539,363条、47,505,526,602字节，SQLite页缓存8MiB，索引在本任务外置 `manifests/2C57B0B8-01B0-4ACA-BCAA-EB6273E764A3.sqlite`。03:39:55Z开始直接复制；没有再次生成元数据清单或传回整份清单。

03:50:33Z正式复制已写入30.28GB/301,248个文件，合计内存约140.4MiB；至此采样峰值仍为262.5MiB，尚未出现内存超限或权限错误，原目录未切换。

实测系统 `kern.memorystatus_vm_pressure_level=2`（warning），`vm.loadavg={4.27,5.05,5.16}`。现有安全策略在内存警告下将I/O软上限降至64MiB/s、CPU目标降至半核，所以当前约50–65MB/s的持续吞吐不等于卡死。没有取消内存保护或擅自提高资源预算。

### 首次任务失败、原因与修复

04:00:16Z备份校验在约10.47GB处发现属性不一致，任务545036E1安全回滚，`originalRemoved=false`，来源仍为真实内置目录。不是内存超限；观察到的主程序/helper合计峰值262.5MiB。

失败路径为 `Xcode/UserData/IB Support/Simulator Devices/6F3D2A6A-A8F0-4BDB-9051-E79DC57BE148/data/Media/PhotoData/MISC/PreviewWellImage.jpg`。`lstat`确认这是符号链接，指向源目录内的绝对路径图片。源链接的 `com.apple.assetsd.thumbnailCameraPreviewImageAssetID` 属性36字节，SHA256 `97a9db4fea86a6f8ba2d6c3e471d523236789a85ac3df78dba19108472c7ca77` 与落盘基线一致；备份链接的 `listxattr(XATTR_NOFOLLOW)` 返回0。说明源数据未变，现有 `copyfile(COPYFILE_METADATA|COPYFILE_NOFOLLOW)` 没有保留链接本身的属性。

修复 MigrationFileCopier：在链接元数据复制后，显式使用 NOFOLLOW 的 list/get/setxattr 复制链接自身属性；保留1MiB名称列表、16MiB单属性上限，不跟随链接目标，不重写OS管理的provenance。失败日志/结果包含路径、属性与errno。严格属性校验继续保留，没有通过忽略assetsd属性绕过失败。

新增回归先在旧代码上复现相同属性缺失，修复后验证绝对链接、相对链接、断开链接、续传修复属性和APFS克隆；链接指向的外部文件及其属性保持不变。最终418项完整回归全部通过，Release构建及深度严格签名通过。

确认所有任务终态后正常退出Maco，更新用户指定的 `/Volumes/WD_BLACK/Applications/Maco.app` 为 `20261212.2`。安装前后journal SHA256不变，原版备份在验证目录。新主进程PID19311，helper PID19344；重新从界面选择相同来源、WD_BLACK和直接迁移，开始重新检查方案。新DMG位于 `build/releases/Maco-1.0-20261212.2-arm64.dmg`。

### 第二次任务的权限错误与锁屏状态

在20261212.2中，通过同一向导核对直接拷贝并确认后创建任务 `46759304-B9D4-4CB3-824C-46B0624B2EEC`。约04:15:09Z在源基线读取10.02GB/11,157个文件时发生裸POSIX错误 `Operation not permitted`；04:15:11Z已安全回滚，未创建运行链接或删除内置原件。该次尚未进入复制阶段，不能声称真实数据上的链接属性修复已完整验证。

只读检查其部分落盘清单：已提交20,480条，未提交区间位于Xcode的IB Support模拟设备内的Library/UserNotifications附近。此范围只是线索，不是已确认的失败文件。系统权限错误日志没有提供相应文件路径，不能据此归因于硬盘格式或笼统宣称已解决权限。

系统日志显示12:12:53左右有loginwindow会话相关活动；随后读取CG会话状态确认 `CGSSessionScreenIsLocked=1`。锁屏与本次失败的因果关系尚未证实；专用Computer Use解锁能力未提供，因此请求用户手动解锁后继续GUI验证。

增强诊断：MigrationManifest新增按文件位置元数据、文件内容、扩展属性区分的失败上下文，xattr错误额外记录属性名、系统调用和errno；取消仍按CancellationError传播，不将校验或读取错误静默忽略。419项完整回归通过，Release20261212.3及严格深度签名通过，安装更新用户指定的外置Applications路径。没有在锁屏后盲目再发起迁移。

### 用户解锁后的第三次界面验证

用户回复“继续”后，实测会话已解锁；安装版为20261212.3，主PID22677/helper22710，没有未结束迁移。从Maco磁盘管理重新核对Apple开发数据、47.51GB、APFS WD_BLACK可用约1.44TB及直接拷贝选择；逐步检视并确认后通过“开始迁移”发起任务 `2A7F00C2-FFBF-42EE-9475-943E309320C5`。

只读观察器继续记录内存与系统日志。`watch-diagnostics.py` / `status-diagnostics.jsonl`跟踪本UUID；`memory-append`每5秒采样；另外每5秒检测会话锁定，若锁屏则调用Maco可见“暂停迁移”按钮一次，不解锁系统、不更改锁屏设置、不自动恢复用户的暂停。该保护属于本次界面操作观察器，不能声称已实现为Maco产品内置功能。

04:38:20Z源校验已读取35.72GB/319,381个文件，合计约141.7MiB；已通过上次锁屏时约10GB的失败区间，暂未出现权限错误。此时尚未复制或切换源路径，仍不能报告迁移成功。

04:41分左右完成第三次完整源基线并进入复制（以原始日志确切时间为准，04:41:50Z已处于backingUp）。解锁状态下已通过完整源数据读取，没有再出现第二次任务的权限错误；这不等于已确认先前具体受限文件或根因。

04:42:51Z复制已写入约752MB/6,749个文件。随后使用只读NOFOLLOW检查上次失败的PreviewWellImage.jpg：新备份链接现含同名36字节属性，SHA256与源链接、原基线均为 `97a9db4fea86a6f8ba2d6c3e471d523236789a85ac3df78dba19108472c7ca77`。符号链接属性修复已在真实Maco复制产物上验证，检查未修改源或目标数据。全量迁移仍在进行，不能报告完成。


### 第三次任务终态与锁屏等待修复

第三次任务在复制约5.29GB/33,000余文件后再次遇到EPERM并安全回滚，`originalRemoved=false`。观察时Mac再次锁屏，外部AX观察器在锁屏后无法访问“暂停迁移”按钮，因此该观察器没有成功暂停任务。来源仍是内置真实目录，未切换链接或删除原件。锁屏与读取受限存在时间相关性，尚不能据此断言所有权限错误都由锁屏造成。

20261212.4将等待放入共享MigrationWorkBudget，主程序与辅助进程在有限工作单元之间检查当前GUI会话。已知锁定时等待，继续检查取消与内存/温度安全上限，解锁后清除CPU债务及累计I/O信用再继续。EPERM/EACCES仅在确认实际经历锁定等待后重试同一失败系统调用；普通权限错误仍停止。内容摘要使用有界pread和显式偏移，避免重试整文件造成重复摘要或进度。复制错误增加源/目标日志，读取目录、位置元数据、链接等操作补充路径上下文。

会话探针使用只读CGSessionCopyCurrentDictionary；锁屏字段为可选系统字段，未知/无GUI时返回未知的正常I/O路径，不能声称覆盖所有系统环境。锁屏等待有单元测试，实际安装版辅助进程的锁屏/解锁续传仍待真实界面验证；不能以模拟测试替代迁移成功结论。

20261212.4最终425项完整回归全部通过（session-lock-reviewed-tests.log），Release构建和严格深度签名通过。确认23份迁移记录均终态后正常退出主程序和helper，将已安装外置路径更新为20261212.4；23份journal安装前后哈希相同。旧安装版保存在验证目录Maco-before-session-wait-20261212.3.app。主程序PID29130/helper29135仅正常启动，没有通过命令启动迁移。系统仍处锁屏，已请求用户手动解锁；新一轮真实迁移尚未开始。新安装包build/releases/Maco-1.0-20261212.4-arm64.dmg已生成。

安装包通过hdiutil校验、只读挂载检查版本及严格深度签名，挂载已卸载。等待人工解锁期间停止本次内存采样与权限错误日志观察器。

### 20261212.4解锁后的第四次界面验证

用户明确回复已解锁并要求继续。实测会话unlocked，安装版20261212.4、主PID29130/helper29135，没有运行中的旧任务。通过Maco磁盘管理，只选择Apple开发数据；基础检查完成47,505,526,602字节/377,565文件、46.51GB占盘，WD_BLACK为APFS可用约1.43TB。向导确认直接迁移（7z未选）、16阶段和应用验证后单独清理规则。通过AXPress勾选授权确认并点击“开始迁移”，生成任务1FAB0F03-B93A-4D00-9B4B-5DF17C335AFB，journal中的transferMethod=direct、originalRemoved=false。内存只读采样记录memory-session-wait.jsonl，状态观察为status-session-wait.jsonl；脚本仅观察，不进行数据迁移。

第四次任务05:24:37Z开始源基线，05:39:00Z完成539,363条/47,505,526,602字节的落盘索引（33D1FB88-C29A-4ACE-AFEE-BFB926AFF2F7.sqlite），随后进入copyBackup。内存当前采样峰值262.9MiB。辅助进程29135日志记录05:32:19Z附近resource.session_locked、05:32:22Z resource.session_unlocked（waitSeconds=2.8242762916670472）；这次短暂会话锁定由产品内部等待并恢复，未回滚。完整长时间锁屏/重启续传仍不能据此视为已验证。

05:55分左右文件数据写完47,505,526,602字节/377,565文件，随后继续目录属性与同步收尾；05:57:02Z进入备份逐文件校验。只读抽查同一PreviewWellImage.jpg，36字节assetsd属性与源哈希一致。06:11分左右备份全量内容/权限/扩展属性校验通过，进入阶段3同步备份。至此真正通过了此前首次任务的备份校验失败阶段；观察峰值262.9MiB、稳定约131MiB。仍未切换源路径，尚不能视为完整迁移成功。

06:12分左右完成备份同步并开始源数据全量复核（index4）；06:26:29Z已进入copying/index5“创建外置运行副本（优先APFS克隆）”，说明备份全量校验、同步和源全量复核均已通过。稳定采样内存约123MiB，峰值仍262.9MiB；源路径尚未切换。

06:32:20Z helper记录copy.clones：375,817个常规文件、47,505,526,602字节全部克隆到data；另有1,748个链接使总非目录条目为377,565。06:33:50Z附近进入运行副本全量校验（index6）。06:45:47Z主机再次锁屏，helper29135记录resource.session_locked；主程序持续每秒输出waiting=true，校验保持37,739,185,882字节/325,991文件。至少到06:47:01Z任务仍copying、message=null、originalRemoved=false，来源仍为内置真实目录，合计采样内存约124MiB、至此峰值262.9MiB；没有重复此前的锁屏后EPERM回滚。已异步请求用户手动解锁，实际解锁后续传尚待继续验证。只读状态和内存观察器继续记录此进行中的任务，不调用界面解锁或修改系统锁屏设置。

06:47:30Z系统解锁，helper记录resource.session_unlocked，waitSeconds=102.91833133333421；同一任务、同一阶段从37,739,185,882字节继续，06:47:49Z已推进至38,769,645,736字节，没有重扫或回滚。约06:50分运行副本全量校验通过，进入index7同步运行副本。这证实了安装版辅助进程在约103秒实际锁屏等待后恢复当前校验，并最终通过该阶段；不等同于验证退出或重启恢复。采样内存约125MiB、峰值262.9MiB。

07:05:15Z切换前源数据全量复核通过，Maco记录source.rename，将~/Library/Developer同盘改名至~/Library/.maco-original-1FAB0F03-B93A-4D00-9B4B-5DF17C335AFB；同秒记录link.installed，将原路径链接到本UUID/data。只读lstat/readlink确认原路径确为链接，内置保留原件仍是真实目录。随后进入verifying/index10校验保留原件；还需原路径校验与最终备份校验，不能提前报告完整迁移完成。采样峰值仍262.9MiB。

07:20分之前保留内置原件的全量校验通过，进入index11，通过原路径~/Library/Developer读取外置数据做全量校验，07:20:32Z已通过2,682,795,401字节。未发生授权、路径链接访问或内存错误；之后还有最终备份校验，仍未完成应用验证。

07:28:33Z原路径全量校验（index11）期间再次锁屏，helper记录resource.session_locked；任务保持verifying、waiting=true，进度稳定在26,627,324,261字节/257,968文件，未回滚。已再次请求人工解锁，现有源链接和内置保留原件继续保留。

07:31:07Z再次解锁，helper记录waitSeconds=154.46272658333328；同一原路径校验从26,627,324,261字节继续。07:37:03Z进入index12最终备份校验，说明通过~/Library/Developer软链接访问外置运行副本的全量内容/属性校验已通过。到07:38:04Z最终备份已复核4,017,215,397字节，内存约127MiB、采样峰值仍262.9MiB，尚待最终终态。

### 第四次任务终态与结果页修复

07:51:25Z任务进入completed，sourceBytes=47,505,526,602、377,565文件，awaitingApplicationValidation=true、originalRemoved=false。所有备份、运行副本、切换前源数据、保留原件、原路径及最终备份的完整校验通过；原路径保持指向本UUID/data，data与backup为真实外置目录，内置保留原件仍存在。扫描本次主程序/helper日志未发现failed/failure/memory_limit/rollback事件。1,836次只读内存采样的合计physical-footprint峰值262.9MiB。技术文件迁移完成，Xcode项目构建/模拟器业务验证与内置原件清理尚未代为执行，内置空间尚未因此释放。

真实结果页显示“迁移操作未完成”，并提供不可用的重新检查，属于把正常应用验证门槛显示成失败的UI问题。修复MigrationExecutionResult区分等待应用验证与实际失败（含批次携带同一提示的情况）；等待状态显示明确标题与下一步，结果页提供打开应用、显式确认框和清理按钮，不再重新迁移已安装的链接。普通错误和中断清理仍作为需处理的问题。历史记录增加只读“查看迁移结果”，打开结果不触发迁移、验证确认或删除。

最终427项完整回归通过，Release20261212.5及深度严格签名通过。所有24份迁移记录安装前后哈希相同，已更新用户指定外置Applications路径；旧20261212.4保留在验证目录。从新版实际界面打开历史第一条的正确UUID结果，确认显示“文件迁移已验证，等待应用验证”；首次读取确认框为0、清理按钮disabled、没有重新检查入口。没有调用确认验证或清理动作。新版界面截图session-v5-result.png，安装包build/releases/Maco-1.0-20261212.5-arm64.dmg通过校验及只读挂载签名验证，SHA256=ef6b0c3f7a7cebd400e8043699b72d55fae4e15b78022859e8326576eb4afd1a。

### 模拟器业务验证失败与系统授权修复

用户随后在Xcode创建iPhone15ProMax/iOS17.4和iPhone17Pro/iOS26时遇到“Device was allocated but was stuck in creation state”。CoreSimulator.log在16:01/16:04明确记录外置data/CoreSimulator/Devices下复制sample content失败，Cocoa513、POSIX1 EPERM。目录BSD权限和UID正常。只读TCC查询显示Xcode已获AllFiles授权，独立CoreSimulator服务没有；没有据此放宽chmod、修改SIP或更改整个磁盘所有权设置。

通过系统设置FDA“添加”后遇到系统TouchID/密码验证，用户本人完成并回复已完成系统验证。先选择服务可执行文件，产生client_type1路径授权，但正常重启服务后创建仍失败。系统TCC日志明确按client_type0、com.apple.CoreSimulator.CoreSimulatorService及完整.xpc包检查。随后通过系统设置添加完整包：/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/XPCServices/com.apple.CoreSimulator.CoreSimulatorService.xpc，确认该标识auth_value2。只读查询权限，未编辑TCC数据库。参考同类问题：https://stackoverflow.com/questions/72105355/the-operation-couldn-t-be-completed-device-was-allocated-but-was-stuck-in-crea 。

确认没有Booted设备后，对当前用户的CoreSimulatorService正常SIGTERM并由simctl重新启动。随后创建专用Maco测试设备D528E87B-C864-459B-B424-DDD240423107（iPhone17Pro/iOS26）成功，bootstatus约32秒Finished，设备截图simulator-26-permission-fixed.png显示主屏幕。额外验证用户同样失败的iOS17.4创建：0B969979-380F-4E0F-B596-59EAA9A087EC成功。两个dataPath均位于本次UUID外置data/CoreSimulator/Devices下。测试结束通过simctl仅关闭/删除这两个已核对名称和UUID的专用测试设备，没有删除已有模拟器。

这是系统服务权限修复，Maco仍为20261212.5，无需再次下载安装，也未重新迁移。尚未代用户确认Xcode项目构建或清理内置原件；确认页从磁盘管理/记录与恢复/查看迁移结果可再次打开。

### 内置原件清理失败：Finder元数据再生成

用户随后已在Maco中确认清理；16:50:45开始removeOriginal，16:50:48删除约8,858,646,437字节/7,365文件后遇到ENOTEMPTY（Directory not empty）。journal保留originalCleanupStarted=true、originalRemoved=false；外置data与backup仍在，原路径继续链接data，剩余原件仍在隐藏原件目录。当前运行的是~/Applications/Maco.app（20261212.5），与此前外置安装位置不同。

只读检查删除时间附近的目录，Xcode/iOS DeviceSupport/iPhone16,2 18.7.8 (22H352)/Symbols/System/Library仅剩.DS_Store，其mtime为08:50:47.358Z，落在删除期间；.copying_lock和Info.plist均为6月旧时间，不能据此误判成Xcode正在重新下载符号文件。临时目录模拟在rmdir前生成.DS_Store，旧代码准确复现POSIX66，cleanup-finder-red.log记录红测失败。

修复清理例程：对ENOTEMPTY只读取最多9个剩余名称；仅当剩余条目是当前用户、同盘、常规.DS_Store时作最多3次清理重试，处理元数据已自行消失的竞态。新应用文件或名为.DS_Store的符号链接均停止并保留，不跟随链接，不使用无限重试或强制递归删除。错误包含确切目录与剩余条目，保留内存、会话锁定和取消检查。

清理失败保存真实错误与阶段图进度；已确认的应用验证不再次要求确认。结果页单独展示“内置原件清理未完成”与“继续清理内置原件”，不重新迁移。新增回归覆盖Finder晚写、持续再生成、自行移除、新应用数据保护、符号链接保护，以及部分清理失败后的进度持久化与续清理。真实数据重试结果待后续补充。


### 清理续作前置检查与 20261212.7 更新

20261212.6真实界面续清理在首条进度前被占用检查停止：CoreSimulatorService仍打开外置运行数据，旧MacoBackgroundAgent因应用更新后仍持有已替换可执行文件，读取进程路径返回ENOENT。没有删除更多原件，没有把未知进程加入白名单。正常重启自身登录后台服务，确认进程路径匹配当前已安装bundle。20261212.7对Apple开发数据的确认清理复用正常停止开发任务流程；ViewModel从已选记录初始化执行上下文，首条进度前失败也保留具体结果和继续入口。

完整435项回归通过（cleanup-quiescence-tests.log），Release20261212.7构建与深度严格签名通过。主程序正常退出后使用新bundle整体替换（不覆盖合并旧Debug文件），同步更新~/Applications/Maco.app与/Volumes/WD_BLACK/Applications/Maco.app，24份journal哈希保持不变。再次正常重启自身登录后台服务后，通过Computer Use打开HOME安装版本、定位1FAB记录并点击继续清理内置原件。

2026-12-12 17:12:45本次界面续作启动，17:13:03正常停止开发任务完成，进入四阶段重新校验。执行前内置可用空间107,655,045,120字节，证据cleanup-retry-v7-before.json。只读日志与内存采样记录cleanup-retry-v7-observation.jsonl。最终清理结果及空间差待完成后补充。


### 20261212.7 实际续清理成功

17:18:26进入剩余原件验证，17:22:32进入当前运行数据检查，17:27:51后进入释放空间；17:29:24 operation.finished success=true、journal originalRemoved=true、awaitingApplicationValidation=false、message=null。Computer Use读取实际结果页：迁移完成，未完成0个，四个阶段全部已完成，无继续清理按钮。

本次通过Maco辅助进程删除剩余370,200个文件、逻辑字节38,646,880,165；未使用命令行替代数据删除。只读确认内置隐藏原件目录不存在，~/Library/Developer仍链接正确UUID/data且可读，外置data与独立backup的Xcode、CoreSimulator目录均存在。本次前后内置可用空间从107,655,045,120增加至142,205,878,272字节，净增加34,550,833,152字节（约34.55GB）。这是实际可用空间差，与逻辑删除字节分开报告，不包含上次失败前已删除的8.86GB逻辑数据。完整断言结果cleanup-retry-v7-after.json，采样器已随成功自动结束。

本次续作采样RSS峰值主程序151.6MiB、辅助进程191.2MiB。安装包build/releases/Maco-1.0-20261212.7-arm64.dmg完成hdiutil校验、只读挂载深度严格签名检查、四个bundle版本核对及卸载；SHA256=ce2dfdfad049d4922e344321814cb315fe4e1a261a638db628d7e70aa5a0b6df。已安装HOME与外置两个副本均为20261212.7，无需用户再次安装才能使用此次修复。
