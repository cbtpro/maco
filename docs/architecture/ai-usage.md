# 额度查询与后台架构

主界面的 `AIUsageViewModel` 只负责展示、刷新及配置交互。`MacoAIUsageHelper.xpc` 独立于迁移辅助进程，负责本机账号额度、网络余额请求、钥匙串凭据和缓存事务。UI 与登录后台服务各自嵌入同一 Bundle ID 的签名辅助进程，保持钥匙串所有者一致；主程序与后台服务继续使用 App Sandbox。

## 数据来源

| 服务 | 只读来源 | 所需配置 | 显示内容 |
| --- | --- | --- | --- |
| ChatGPT 订阅 | 本机官方 Codex `app-server` 的 `account/rateLimits/read` | 已登录 ChatGPT 的 Codex CLI | 实际订阅档位、服务返回的窗口、剩余比例与重置时间 |
| OpenAI API | `GET https://api.openai.com/v1/dashboard/billing/credit_grants` | 用户在 Maco 内完成官网登录后自动获取的 Dashboard 会话与组织 | 返回的 `total_available`，使用 Decimal 保留金额精度 |
| DeepSeek | `GET https://api.deepseek.com/user/balance` | 用户提供的 API Key | 各币种总余额、赠送余额、充值余额 |

OpenAI 的余额端点不是公开稳定 API。第三方实现可参考 [Copilot Desktop Monitor 的 OpenAI 配置说明](https://github.com/yeestrada/Copilot_Desktop_Monitor#openai-api-setup)及 [Coding Tool Quota Checker](https://github.com/johnnykang/coding-tool-quota-checker#openai-credits)。它们不能作为接口可用性的保证。普通 `sk-`／`sk-proj-` 或管理员 Key 不适用于此端点。[官方 Costs API](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs)报告已用费用，不能替代剩余余额。[订阅赠送权益](https://developers.openai.com/api/docs/guides/chatgpt-api-credits)也必须在正确组织中实际领取、到账，不能直接换算为剩余额度。

用户点击卡片中的「登录 OpenAI」，在 Maco 独立 WebKit 窗口中打开官方账单页面。`WKUserScript` 仅在 `platform.openai.com` 顶层页面运行，观察成功的 GET `credit_grants` 请求中的会话及组织头；不读取登录表单、密码、验证码、请求体或无关请求的鉴权头。原请求、响应与网站登录流程保持原样。Native bridge 进一步校验来源协议、主机、端口、主框架、活动 WebView、端点与会话格式。浏览器弹窗支持 HTTPS 身份服务登录；展示真实来源，不忽略 TLS 错误，也不绕过网站验证。

主界面把自动取得的候选会话交给 helper，helper 先验证真实余额，成功后才原子替换连接并更新共享缓存；失败保持原有凭据和缓存。连接成功自动关闭登录窗口。WebKit 登录数据仅属于 Maco（macOS 14 起使用独立的数据存储标识），不访问系统浏览器资料。账号设置可重新登录、清除网页登录后切换账号，或者断开连接并清理该网页登录数据。

401／403 显示登录失效或账单权限错误，404／410 显示端点变更，429 提示稍后重试；HTML、缺失余额字段或其他无效响应不会作为零余额。普通「Sign in with ChatGPT」的身份权限不授予 API 账单资源，因此不把身份 OAuth token 当作 Dashboard 余额会话。登录服务可能拒绝内嵌浏览器，实际兼容性以官网为准；Maco 不伪装浏览器来绕过限制，也不自动完成 MFA 或 CAPTCHA。

## 凭据与进程边界

- 凭据通过签名校验的 XPC 送入专用 helper 的钥匙串项目，余额 API 请求使用固定 HTTPS 主机、GET 方法、禁止重定向，不共享 Cookie 或 URL 缓存。响应体和 URL 均不会包含密钥。
- 主界面不回读新凭据，登录后台服务只接收查询结果，不负责网页登录。旧版 UI 所持 DeepSeek Key 成功移交后，记录升级标记并移除旧条目，避免断开后旧凭据重新生效。
- helper 验证宿主必须是同一团队的主程序或登录服务；登录服务仅导出只读查询协议，登录连接、配置及断开操作仅允许主程序。不修改迁移 helper 的标识或既有系统授权。
- 共享 App Group 的 `AIUsage` 下为每个服务存储一个结果文件和锁文件。缓存包含额度快照、上次尝试时间、错误代码和无秘密的配置版本号，不包含令牌、Cookie 或账号标识。
- 每个服务的 `flock` 跨进程互斥，覆盖查询和凭据更换，避免两个辅助进程互相覆盖。更换凭据会清除该服务的旧余额；查询失败保留同一凭据的上次成功值和原更新时间。文件原子写入、权限 0600；损坏缓存保留原件并报错。

## 调度与展示

自动化新增三类独立任务，复用既有的启用开关、周期、并发上限、重启恢复和执行历史。后台调度器通过 helper 执行查询，记录目标服务、更新时间及失败原因，不复制凭据或完整财务响应到任务历史。

未配置凭据的任务明确报错，不调用模型探测余额。界面打开时读取共享缓存，并在没有近期查询时刷新；页面每五秒读取缓存，所以后台任务的结果无需再次联网即可出现在卡片中。任务只有勾选启用才会定时执行，「立即运行」不改变启用状态。
