# 日历授权与测试身份

日历授权由 macOS 保存，以应用身份和代码签名为依据。应用不使用本地布尔值代替系统权限，也不会在每次启动时再次请求授权。

## 请求流程

启动、进入日历和应用重新激活时，ViewModel 读取 EventKit 的当前权限并刷新数据。系统已有完整访问权限时，直接恢复日历和日程，不调用权限请求 API。

用户主动点击授权后，先激活应用，使系统授权对话框有明确的前台应用。按钮显示正在请求授权并暂时禁用；ViewModel 避免重复点击，EventKit 服务也共享同一个未完成请求。拒绝、受限状态不反复请求，界面提供系统设置入口；请求返回失败或未确认状态时提供明确反馈。

只写权限允许升级为完整访问。系统撤销权限后，刷新会清空无权读取的数据，不能因为之前允许过就继续视为已授权。

## 曾发现的身份冲突

排查时系统日志记录了无签名测试宿主与生产应用共用 `com.chenbitao.maco`，并出现 `Failed to match existing code requirement ... kTCCServiceCalendar`。两份代码使用相同 Bundle ID，却具有不同的代码签名要求，导致系统权限身份匹配失败。

当前配置将测试隔离：

- Debug／Release 使用稳定的生产标识、开发团队和签名。
- Testing 使用 `$(MACO_BUNDLE_IDENTIFIER).test-host`，共享容器也独立。
- Testing 宿主仅承载测试，不创建主窗口或菜单栏服务，不注册正式小组件链接。
- scheme 的 Test Action 默认使用 Testing；测试 target 的构建脚本阻止用 Debug／Release 作为测试宿主。

正式应用显式声明日历沙盒 entitlement，并提供本地化系统权限说明。更改 Bundle ID、签名身份或手动撤销权限，可能需要系统重新确认授权；普通重启应复用已授予权限。

排查未执行 `tccutil reset`、未修改 TCC 数据库，也未清除用户日历。旧版无签名测试产物的 Launch Services 注册已移除。

## 运行与验证

在 Xcode 停止旧应用后，重新以 Debug 和相同开发团队运行。首次授权需用户在系统弹窗中允许；若之前拒绝，在「系统设置 → 隐私与安全性 → 日历」允许 Maco。具体系统持久化结果需用签名应用完成真实允许及退出重开验证。

```sh
# scheme 自动选择 Testing；不会以正式应用身份运行无签名测试
xcodebuild -project Maco.xcodeproj -scheme Maco -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

测试覆盖已授权状态恢复、并发点击、未确认失败及重试、拒绝与受限、只写升级、异常结束状态、撤销权限和测试宿主身份隔离。
