# Web 管理与 AI 技能

在「Maco → 设置… → Web 管理」开启服务并点击「打开 Web 管理」。网页提供系统概况、内外置磁盘容量与读写速度、额度缓存、自动化、磁盘迁移、缓存清理、AI 技能和后台日志。

默认关闭服务；仅本机地址为 `http://127.0.0.1:17863`。开启局域网选项后监听 IPv4 接口，列出当前私有 IP，连接层仅接受回环与私有 IPv4 地址。没有自动配置公网转发或隧道。局域网使用 HTTP，适合可信网络和短期令牌；系统防火墙授权仍由用户处理。

## 分享给 AI

网页「AI 技能」页可创建命名令牌，选择 1 小时、24 小时或 7 天有效期，选择自动化、文件操作权限和访问 IP，然后复制带 token 的地址或完整指令：

```text
请读取并按此 Maco 技能页面管理我的 Mac：
http://127.0.0.1:17863/ai/skill.md?token=<secret>
```

只有能够连接该地址的 AI 才能使用。远程托管 AI 无法直接连接 Mac 的回环或私有 IP。技能文档包含实际权限、到期时间、接口、参数与错误处理。后续请求使用 `Authorization: Bearer <secret>`，查询参数授权仅适用于只读技能文档。

令牌只在创建时显示一次；丢失后应撤销重建。撤销立即影响后续请求，不强制中断已接受的任务。管理会话由签名 XPC 签发，有效期 12 小时，再次从原生界面打开会替换旧管理会话。浏览器通过 fragment 接收令牌，随后清除地址栏 fragment，令牌仅存当前标签页 `sessionStorage`。AI 令牌不能签发令牌或修改账户凭据。

## 分层

```mermaid
flowchart TD
    Native[SwiftUI Web 管理] -->|签名 XPC| Controller[WebManagementController]
    Clients[浏览器 / AI] --> HTTP[WebHTTPServer]
    Controller --> HTTP
    HTTP --> Router[WebManagementRouter]
    Router --> Auth[WebAccessStore]
    Router --> Service[WebManagementProviding]
    Service --> Scheduler[BackgroundScheduler actor]
    Service --> Metrics[采样 / 额度缓存 / 日志]
    Service --> Bridge[签名原生 XPC bridge]
    Bridge --> Files[WebFileOperations]
    Files --> Engine[共享 MigrationRuntime.engine]
    Engine --> Worker[原有 worker / journal / 授权 / lease]
```

- `Infrastructure/WebManagement`：DTO、HTTP 解析、连接限制、令牌、路由、技能文档、IP 发现。业务接口可注入，测试不操作真实任务或目录。
- `MacoBackgroundAgent/BackgroundManagementService`：复用调度、系统采样、额度缓存和日志。网页修改任务也由同一个调度 actor 原子处理，不直接重写调度文件。
- `Features/WebManagement/WebFileOperations`：复用自动识别、用户项目策略、目录授权、迁移引擎和磁盘任务锁，不接受任意源路径、书签、命令或 PID。
- `MacoBackgroundAgent/Resources/WebManagement`：随包静态页面，无 CDN、外部字体或第三方脚本；动态数据使用 DOM `textContent`，支持深色和窄屏。

监听使用 Apple [Network framework 本地端点约束](https://developer.apple.com/documentation/network/nwparameters/requiredlocalendpoint)。后台 agent 增加服务端网络 entitlement，主应用保持原有沙盒设置。

## 文件操作

1. 展示原生候选、已保存自定义策略、外置盘、历史和清理参考。
2. 以候选 ID、磁盘 ID 创建检查任务，轮询阶段、字节、文件数和错误；恢复检视不会提前关闭应用。
3. 检查成功显示来源、目标、容量、传输方式、进程停止及原件保留规则。
4. 提交检查任务 UUID 与 `confirmed: true`。审批绑定发起令牌、10 分钟有效、仅使用一次；执行继续校验卷、格式、空间、路径、权限和占用。
5. 暂停、继续、安全取消；完成和失败记录保留队列。原有 durable journal 继续保存迁移事务。需要应用验证的项目不会通过 Web 自动确认验证或删除内置原件。

恢复从既有历史检视并迁回内置原始位置。缓存自动执行只开放 `rebuildableCachePaths` 白名单，沿用优先工具命令、没有才删除的策略。其他 CSV 命令只提供复制参考，不开放任意 shell 执行。

文件操作在主 Maco 进程使用原生引擎，需要保持应用打开；执行期间锁定磁盘管理。退出主应用后，Web 系统状态、额度缓存、后台日志和定时任务仍可用。重启后临时检查审批失效，已开始的事务继续由原有日志与原生恢复流程处理，不自动重放审批。

## 接口

API 前缀 `/api/v1`，日期为 ISO 8601，写请求要求 `application/json`。示例以 `/ai/skill.md` 为准。

| 接口 | 权限 | 用途 |
| --- | --- | --- |
| `GET /session`、`GET /server` | read | 权限、到期、可用访问地址 |
| `GET /system`、`GET /usage` | read | 系统与磁盘计数器、缓存额度 |
| `GET /automations` | read | 调度、运行状态、执行历史 |
| `POST /automations` | automation | 新增非网络类型任务 |
| `PUT /automations/{id}` | automation | 编辑名称、周期、开关 |
| `DELETE /automations/{id}` | automation | 删除未运行任务 |
| `POST /automations/{id}/run` | automation | 触发一次 |
| `GET /logs` | read | 最近 100 条后台事件元数据 |
| `GET /files` | read | 候选、磁盘、命令参考 |
| `POST /files/command` | read / files | 历史、任务、检查、提交、暂停、继续、取消 |
| `GET/POST /access`、`DELETE /access/{id}` | administrator | 查看、创建、撤销令牌 |

错误为状态码及 `{"error":"..."}`：401 失效、403 权限不足、409 冲突或过期方案、503 后台或原生服务不可用。写操作超时后先查状态，不盲目重试。

## 存储与边界

`BackgroundTasks/WebManagement/web-access.json` 位于既有 App Group，目录 `0700`、文件 `0600`，保存配置及 SHA-256 令牌摘要，不存明文。损坏配置保留并报错，只停用 Web 管理，不影响原有调度，不静默重置。重启沿用原有效期，每个请求重新检查撤销和到期。

HTTP 仅每连接一请求：头最多 16 KiB，正文 64 KiB，最多 16 连接，20 秒超时；拒绝重复头、chunked、管线与模糊长度。认证请求每秒最多 40 个，应退避重试。限制 Host，要求 Origin 同源，不开放 CORS；不使用 cookie 授权。响应禁止缓存和 referrer，限制同源资源和页面嵌入。审计只记录操作名、访问 UUID 和任务 UUID，不记录 URL、头、正文或 token。Web 日志仅返回事件元数据，原生详细日志保持现有权限。

文件令牌可以正常停止相关应用并执行支持的迁移、恢复和缓存清理，应按需授予并及时撤销。没有提供任意命令执行、账户凭据变更、权限绕过或文件内容下载接口。
