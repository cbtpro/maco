# Maco 隐私政策 / Privacy Policy

更新日期 / Updated: 2026-12-16

Maco 是在 Mac 本机运行的系统管理工具。本政策适用于 Maco 主程序、日历小组件及随附的后台辅助程序。Maco 不要求注册开发者提供的账户，不包含广告或行为跟踪 SDK，也不向开发者运营的服务器自动上传文件、日历、诊断日志或账户余额。

## 本机数据与权限

- 磁盘、系统和网络监控：读取显示功能所需的容量、性能和网络连通信息。监控配置、容量历史、任务结果和操作日志保存在本机。日志可能包含文件路径、应用名称、进程标识和操作错误，请在自行分享前检查内容。
- 文件迁移、恢复与清理：在用户授权的目录或磁盘范围内执行用户选择的操作。目录授权通过 macOS 安全范围书签保存，并按需传递给已验证身份的辅助程序；书签不通过 Web 接口公开。迁移记录和目标目录由用户管理，卸载应用不会自动回滚迁移或删除外置盘数据。
- 日历与提醒事项：只有系统授权后才访问所选日历和提醒列表。小组件通过本机应用组读取显示所需的日程快照。Maco 不将这些内容上传给开发者；系统日历账户自身的同步由用户的系统账户设置决定。
- 开机启动和定时任务：需用户主动启用，可在 Maco 或 macOS 登录项设置中关闭。后台服务可能在退出主程序后继续执行已启用的任务。

## 账户连接与外部服务

AI 额度功能在用户连接账户后向对应的 OpenAI 或 DeepSeek 官方服务请求额度、用量或余额。必要的登录凭据或 API 凭据会发送给用户所连接的官方服务；返回结果缓存在本机，凭据保存在 macOS 钥匙串。使用浏览器导入功能时，仅提取 OpenAI 平台的相关本地存储，不导入浏览器密码库或其他网站的数据。第三方服务本身的数据处理适用其政策，用户可在相应连接页面断开账户，并在官方服务中管理或撤销凭据。

假日数据更新会请求公开数据源；网络探测、Webhook 通知和外部链接仅按用户配置或操作连接相应地址。接收方可能获得 IP 地址、请求参数以及用户配置的通知内容。请核对目标地址与通知模板。

## Web 管理与 AI 分享

Web 管理默认关闭。启用后可选择仅本机或局域网访问；只有持有有效会话或令牌的客户端才能在授权范围内访问。分享令牌可能允许读取系统状态、日志、额度和任务，以及执行用户明确授予的文件操作。含令牌的技能地址等同相应访问权限，请只交给可信工具，并通过 Maco 撤销不用的令牌。

局域网 HTTP 为明文传输；可使用用户自行配置的加密隧道保护连接。用户主动将数据交给其他 AI 工具或客户端后的处理适用接收方政策。容器管理通过本机容器工具运行，并检测引擎连接状态。系统权限或沙盒限制可能使连接不可用，界面会显示检测结果。

## 用户控制与联系

可在 macOS 隐私与安全性中调整系统权限，在 Maco 中关闭监控、后台服务或 Web 管理，撤销分享令牌及断开账户。迁移和清理会影响用户选择的数据，请阅读操作方案和结果；本政策不替代文件备份。

隐私问题请通过 [Maco 项目问题页面](https://github.com/cbtpro/maco/issues) 联系维护者。该页面是公开的，请不要提交密码、令牌、个人文件、未脱敏日志或其他私密信息。

---

Maco runs locally on your Mac, including its calendar widgets and background helpers. It does not require a developer-hosted account, include advertising or behavioral tracking SDKs, or automatically upload your files, calendar, diagnostic logs, or account balances to developer-operated servers.

System and storage information, migration records, configuration, task results, and logs are stored locally. Logs can contain paths, application names, process identifiers, and errors. File operations use directories you authorize through macOS. Calendar and reminder access requires system permission, and widgets read a local shared snapshot. Your system account providers may independently synchronize calendar data.

When you connect an OpenAI or DeepSeek account, necessary credentials and requests go to that provider's official service to retrieve usage or balances. Credentials are stored in macOS Keychain, and results are cached locally. Browser import extracts relevant OpenAI platform local storage, without importing browser password stores or other websites' data. Public holiday updates, network probes, and configured Webhooks contact their respective endpoints; recipients can receive your IP address, request parameters, and configured notification content. Third-party services apply their own privacy policies.

Login tasks and Web management require you to enable them. An enabled background service may run after the main app quits. Web management can listen locally or on your LAN, with authenticated sessions and scoped tokens. Sharing a token grants its permissions to the recipient. LAN HTTP is unencrypted; you may use your own encrypted tunnel. Container management uses local container tools and checks engine connectivity. System permissions or sandbox restrictions can make a connection unavailable; the interface reports the detected state.

You can adjust macOS privacy permissions, disable services, revoke Web tokens, and disconnect connected accounts. Migrated user files remain under your control: uninstalling Maco does not automatically restore or delete external data. For privacy questions, use the [public project issue page](https://github.com/cbtpro/maco/issues). Never post credentials, private files, or unredacted logs there.
