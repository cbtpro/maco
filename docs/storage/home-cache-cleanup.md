# 主目录缓存清理方法

系统清理 → 清理命令收录 37 项方法，支持分类、搜索、查看完整范围/注意事项，以及行内和右键复制。新增容器与虚拟机、应用内与手动管理分类。命令目录本身不执行任何清理；应用内与手动管理行只打开目录或执行只读检查，具体步骤见详情。

## 先区分缓存与应用数据

`.local` 不是统一缓存目录。`bin` 通常是命令行工具，`lib` 是已安装包，`share/uv/python` 是 Python 运行时，`share/opencode` 可能包含会话、认证和数据库；`share/containers/podman` 包含完整虚拟机。不能对整个 `.local` 执行删除。

Podman 的 `.raw` 虚拟磁盘可以是稀疏文件，逻辑大小与实际分配空间不同。使用 `podman system df` 检查虚拟机中的资源，再由 `podman system prune` 交互确认清理；它会删除停止的容器及其可写层，不应把其中的数据当作可恢复缓存。默认不附加 `--all`、`--volumes` 或 `--force`。压缩下载镜像在 provider 的 `cache` 目录中，与主虚拟磁盘分开；退出 Podman 后核对可重新下载的 `.raw.zst`，再手动移入废纸篓。释放虚拟机内部空间不保证宿主 `.raw` 文件立即缩小。

## 工具自带清理命令

| 工具/对象 | 命令 | 范围或限制 |
| --- | --- | --- |
| npm | `npm cache clean --force` | 当前配置的下载缓存，保留 node_modules |
| npx | `npm cache npx rm --force` | 需要支持该子命令的 npm 版本 |
| nvm | `nvm cache clear` | 下载/编译缓存，保留 Node 版本 |
| Yarn | `yarn cache clean` | Classic/现代版本范围不同，检查零安装项目 |
| pnpm | `pnpm store prune` | 当前 Store 未使用包；旧 Store 不一定覆盖 |
| Bun | `bun pm cache rm` | 下载缓存，部分项目可能需重新安装依赖 |
| uv 未使用缓存 | `uv cache prune` | 不清除已安装 Python/工具 |
| uv 全部缓存 | `uv cache clean` | 符号链接安装模式的环境可能依赖缓存 |
| pip | `python3 -m pip cache purge` | 当前 Python 的下载/wheel 缓存 |
| Conda | `conda clean --tarballs` | 仅下载压缩包，保留环境，支持 `--dry-run` |
| CocoaPods | `pod cache clean --all` | 先 `pod cache list`；命令不再次询问 |
| Dart Pub | `dart pub cache clean` | 全局依赖缓存，工具可能需要重新激活 |
| Hugging Face | `hf cache prune` | 未引用版本，先 `--dry-run`，旧版本检查帮助 |
| Go 构建缓存 | `go clean -cache` | `GOCACHE` 指向的位置 |
| Go 依赖缓存 | `go clean -modcache` | `GOMODCACHE` 指向的位置 |
| Maven 项目依赖 | `mvn dependency:purge-local-repository -DactTransitively=false -DreResolve=false` | 仅项目直接依赖版本，读取 settings.xml，不清空整个仓库 |
| Maven 构建产物 | `mvn clean` | 当前项目，受插件配置影响 |
| Flutter 构建产物 | `flutter clean` | 当前项目，不删除 SDK |
| Cargo 构建产物 | `cargo clean` | 当前项目/配置的 target-dir |
| Homebrew | `brew cleanup` | 先 `brew cleanup -n`，旧版本也可能删除 |
| Docker 构建缓存 | `docker builder prune` | 先检查当前 context，交互确认 |
| Docker 未使用资源 | `docker system df && docker system prune` | 停止容器也删除，保留卷，不强制 |
| Podman 未使用资源 | `podman system df && podman system prune` | 先检查连接，需要运行中的虚拟机，交互确认 |
| Playwright | `npx --no-install playwright uninstall` | 当前已安装项目的浏览器，不加 `--all` |
| Cypress | `npx --no-install cypress cache clear` | 已安装项目；先 cache list，后续需 install |
| Xcode 不可用模拟器 | `xcrun simctl delete unavailable` | 先 list devices unavailable，设备内数据会删除 |

Xcode DerivedData 沿用现有白名单目录清理，退出 Xcode/构建后执行；视频壁纸使用单独的文件预览和 DELETE 确认命令，见[视频壁纸说明](video-wallpapers.md)。所有命令均需先核对实际版本、配置路径与进行中的任务；不因目录名带 cache 就推断其全部内容可删除。

## 应用内与手动管理

| 对象 | 方法 |
| --- | --- |
| JetBrains IDE | File → Invalidate Caches → Invalidate and Restart；保留 Local History 等可选项，勿整个删除 JetBrains 缓存根目录 |
| JetBrains Toolbox | 在工具设置管理旧版本/回退备份；删除备份将失去相应回退能力 |
| Chrome、Edge | 设置 → 清除浏览数据，仅选缓存图片和文件，不选 Cookie/密码/历史 |
| 微信、飞书 | 设置 → 存储管理/缓存清理，先预览，不删除聊天数据库或应用容器 |
| Gradle | 自动过期清理优先；需要手动操作时停止所有相关进程，核对自定义 GRADLE_USER_HOME，再将可重建缓存移入废纸篓，保留配置/凭据/JDK |
| Podman 下载缓存 | 只处理 provider/cache 下核对过的下载压缩镜像，不删除主 `.raw`、配置或卷 |
| uv Python | `uv python list --only-installed` 只读检查；确认无环境/工具依赖后再使用 `uv python uninstall` 指定版本 |

Xcode DeviceSupport、运行时、Archives、Android AVD、VS Code 扩展、模型、工具版本与虚拟环境属于需保留或手动卸载的数据；优先通过 Xcode/Android Studio/扩展管理器/模型工具管理，或使用 Maco 支持的迁移方案。`Application Support`、`Containers`、`.codex`、`.workbuddy`、`.unsloth` 等不提供整目录缓存删除命令。已迁移到外置盘的缓存不重复计为内置盘可释放容量。

## 参考

- [uv 缓存](https://docs.astral.sh/uv/concepts/cache/)与[存储类型](https://docs.astral.sh/uv/reference/storage/)
- [Podman system prune](https://docs.podman.io/en/latest/markdown/podman-system-prune.1.html)
- [JetBrains 缓存失效](https://www.jetbrains.com/help/idea/invalidate-caches.html)
- [Gradle 缓存管理](https://docs.gradle.org/current/userguide/directory_layout.html)
- [Maven 依赖清理](https://maven.apache.org/plugins/maven-dependency-plugin/usage.html)
- [Docker 清理](https://docs.docker.com/reference/cli/docker/system/prune/)

2026-12-06 开发验证使用低优先级 `du -x` 只读统计，不跟随外置迁移链接、不读取文件内容。机器专属目录明细和原始结果放在外置验证目录，不随仓库提交。一次扫描不是持续监控，也不等同于新增主目录全盘扫描 UI。

表格内容由用户可编辑 CSV 加载，首次生成默认副本，格式错误先备份再恢复；维护方法见[自定义 CSV](cleanup-csv.md)。

两张静态表均维护程序名称与受影响目录，支持按程序或路径搜索；详情可选择复制完整信息。目录说明不等同于实时扫描结果，工具配置、环境变量、项目输出与远程引擎可能改变实际位置。
