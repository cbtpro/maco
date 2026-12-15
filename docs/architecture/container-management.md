# 容器管理第一版

入口是 Maco 侧栏「容器管理」，Web 管理页面也提供同名入口。实现范围为 Docker Desktop / OrbStack 本地连接识别、容器与项目表格、批量启停重启、日志、资源监控、空间分析和清理预览。

## 分层与后台

`ContainerManagementView` / `ContainerViewModel` 使用 MVVM，依赖 `ContainerProviding`。`ContainerHelperClient` 通过带签名要求的 XPC 调用独立的 `MacoContainerHelper`。辅助程序同时嵌入主应用与登录后台 agent，退出主应用后 Web 仍能读取容器和处理容器任务。

辅助程序校验宿主 bundle、团队签名和同一用户，使用固定的 `ContainerRequest` 枚举。`ContainerWorker` 负责检查、缓存与任务编排，`ContainerEngineAdapting` 是后续适配其他引擎的边界；当前由 `DockerContainerAdapter` 实现 Docker 兼容连接。

`BoundedFileProbe` 将可能阻塞于隐私检查或文件系统的元数据／配置探测放到最多两个受限工作线程，合并同路径请求并限制调用方等待；迁移扫描也复用此模块。磁盘映像优先读取常规路径及链接元数据，配置不可读时保留不可用提示，不占住容器查询通道。任务页独立每 2 秒读取结果，空间页的手动分析不与资源采样竞争。

底层 `BoundedProcessRunner` 是可复用的固定可执行文件／参数进程组件，限制超时、总输出和子进程生命周期，连续排空 stdout/stderr，避免管道阻塞和不受控内存增长。容器适配器仅查找已知位置的 Mach-O Docker 客户端，不执行 shell、配置脚本或 HTTP 传入的命令。

## 环境与数据

通过 `docker context ls --format` 识别连接，展示本地／远程和引擎类型。第一版远程 Context 仅展示，不建立远程连接。实际调用使用所选本地 Unix socket 的显式 `--host`，不执行 `context use`，不修改终端默认连接，也不继承 `DOCKER_HOST` 覆盖值。环境 ID 包含名称与端点摘要，变更端点需要重新选择。

容器表显示名称、Compose 项目／服务、状态、健康检查、CPU、内存、端口、镜像和诊断。项目操作使用检视时的完整容器集合，执行前核对成员，避免只对过滤后的一部分服务操作。CPU 是 Docker 的多核百分比，可能超过 100%。页面每 5 秒采样，离开页面停止轮询；缓存短期复用，资源采样失败不隐藏基础列表。

只使用字段受限的 inspect 模板读取退出码、OOM、重启次数和挂载；不读取容器环境变量。日志显示最近 1000 行、至多 256 KiB，支持搜索、复制、导出及自动刷新开关；日志内容可能含业务敏感信息。

## 操作与恢复

只开放 start、stop、restart。每次确认包含具体连接、容器名称与数量，最多 50 个容器。项目成员变化或连接变化必须重新检视。请求包含 operationID，重复相同请求返回原任务，冲突复用被拒绝。

辅助程序接受后先落盘，再逐容器执行；停止／重启优先使用 10 秒正常退出超时，每个客户端请求有独立超时。原生和 Web 共用 App Group 的任务记录与文件锁，同一时间只执行一组生命周期操作。完成、失败及每项错误保留最近 20 个任务。锁在操作期间持有，进程退出后自动释放；中断记录标为 interrupted，不自动重放，需检查实际状态后重新发起。

任务文件 `ContainerManagement/jobs.json` 原子写入，目录 0700、文件 0600，限制大小；损坏文件不会静默覆盖。后台审计仅记录动作、环境摘要、访问 UUID、任务 UUID 和数量，不记录原始日志正文或凭据。

## 空间与清理

分别展示镜像、容器可写层、数据卷、构建缓存的数量、引擎用量和预计可回收量。Docker Desktop 映像额外读取逻辑大小及 `st_blocks` 实际占盘，支持已配置位置及路径链接。其他引擎未找到映像时明确显示不可用，不按逻辑大小推算实际占用。

共享层不能重复求和；引擎内部释放不保证 Mac 立即释放相同空间。清理预览列出未被容器引用的镜像、停止容器及缓存分类；所有数据卷保留。读取不完整时不判断未引用镜像。本版没有 prune、删除或清理执行 API。磁盘映像迁移继续使用引擎官方路径设置。

## Web 与 AI

接口：`POST /api/v1/containers/query`，请求与响应使用同一 DTO，日期为 ISO 8601。允许的 action：environments、snapshot、logs、space、cleanupPreview、lifecycle、jobs。完整参数示例由 `/ai/skill.md` 提供。

新增 `containersRead` 和 `containersManage` 权限。读取容器与日志需要前者，启停／重启需要后者（签发时包含读取）；原生打开的 administrator 会话可管理。旧分享令牌的 read/files/automation 不自动获得容器访问权，网页 AI 技能页可分别勾选容器读取与生命周期管理。请求 owner 由服务器绑定真实令牌，客户端不能伪造。不会向 Web 暴露 Docker socket、原始 Engine API 或任意终端执行。

## 验证与后续

测试覆盖进程限制、JSON 解码、单位与稀疏文件、固定参数、连接绑定、数据卷保留、项目成员、幂等、并发锁、中断恢复、MVVM 迟到响应和 Web 权限。真实验证仅使用带 Maco 验证标记、无宿主挂载／端口的隔离容器，保留所有已有容器与卷。

后续：Podman machine、Apple container、引擎安装与资源配置、数据库专属备份、完整 Compose 创建／重建、镜像拉取、终端及经批准的清理执行。

参考：[Docker contexts](https://docs.docker.com/engine/manage-resources/contexts/)、[Docker stats](https://docs.docker.com/reference/cli/docker/container/stats/)、[Docker Mac 磁盘说明](https://docs.docker.com/desktop/troubleshoot-and-support/faqs/macfaqs/)。
