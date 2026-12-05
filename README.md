# Maco

**Mac Organizer** · Your Mac, better organized.

让你的 Mac 井然有序。Maco 是面向普通用户和开发者的原生 macOS 系统管理工具箱。

## 当前状态

这是项目初始化版本，并非完整产品。应用提供模块导航、只读系统概况、网络监控和日历；其他模块均为占位页面。没有清理、卸载、AI 或独立后台服务功能。

Maco 在菜单栏提供「打开 Maco」和「退出 Maco」。关闭主窗口后应用仍会运行，可从菜单栏重新打开；选择「退出 Maco」或按 ⌘Q 完全退出。菜单栏驻留不代表开机自启动。

## 网络监控

选择「网络管理」可管理配置、目标、告警规则、Webhook、消息模板，查看状态、延迟趋势、统计和事件，或导出当前会话的 CSV。支持主机（ping）、HTTP、DNS 和 TCP 检测。网络路径状态只表示系统有可用路径，不保证互联网可达；HTTP 检测有响应即视为在线，不检查业务状态码。

首次运行定时监控默认关闭。启用定时监控或点击「立即检测」会访问目标及参考地址 `223.5.5.5`；启用的 Webhook 会向对应服务发送告警，测试按钮也会发送消息。开启监控时会请求通知权限；登录启动需单独启用。关闭窗口后监控继续，退出应用后停止；如果退出前未关闭定时监控，下次启动会恢复。检测历史和事件仅保留在当前进程内。

Webhook URL 和监控配置保存在 Maco 的本地偏好设置中，URL 未加密；请妥善保护。Maco 与原 `mac-stats` 使用不同的应用标识，不会自动导入原应用的数据。主机检测使用原生 ICMP；部分网络可能禁止 ICMP，检测失败不一定代表目标离线。CSV 导出使用系统保存面板。

## 日历

点击菜单栏日期或主窗口中的「日历」，可查看月历和日程，选择显示的日历、每周起始日、日程范围、周数和日期标记。主动授权后可查看、新建和删除系统日程；支持重复和提醒，删除重复日程时可选择仅删除当前日程或同时删除后续日程。删除前需要确认，且 Maco 不提供撤销。未授权时月历仍可使用，不会访问日程。

日历数据由系统 EventKit 管理，不会上传到 Maco 的服务；系统日历账户本身可能按照其配置同步。当前未迁移 Itsycal 的全局快捷键、整点报时、自动更新、菜单栏图标样式与主题字体设置。

## 技术与运行

- macOS 13 或更高版本；Swift、SwiftUI，按需引入 AppKit。
- MVVM-C：Coordinator 管理导航，ViewModel 通过协议获取系统信息，View 展示状态。
- 用 Xcode 打开 `Maco.xcodeproj`，选择 `Maco` scheme 并运行。
- 命令行构建与测试（本地运行应用时可能需要配置签名）：

  ```sh
  xcodebuild -project Maco.xcodeproj -scheme Maco -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
  xcodebuild -project Maco.xcodeproj -scheme Maco -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
  ```

项目由 `project.yml` 定义；修改 target 或文件结构后可使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 执行 `xcodegen generate` 重新生成工程。`com.example.maco` 是占位 bundle identifier，发布前请更换并配置签名。

应用图标源文件为 `design/maco.svg`；在项目根目录运行 `swift scripts/generate-app-icon.swift` 可重新生成所有尺寸的图标资源。

## Xcode 预览

使用 Xcode 15 或更新版本、选择 Debug 配置并打开包含 `#Preview` 的 SwiftUI 文件，通过 **Editor → Canvas** 打开画布并点击 **Resume**。预览宏需要 macOS 14 或更新版本；应用本身仍支持 macOS 13。预览使用内存中的示例数据，不会访问真实日历、网络、通知或登录启动设置。

## 安全与后续规划

沙盒和 hardened runtime 已启用；网络客户端、日历和用户选择的文件读写权限分别用于网络检测、日程管理和导出。日历访问还需用户通过系统授权。未来访问用户文件、监测系统或执行维护操作需要分别评估沙盒、系统权限与分发方式，不能假设当前权限足够。清理功能实现前必须设计扫描预览、风险分级、排除规则、明确确认和可恢复机制；尤其不能默认删除开发环境或用户数据。详见 [项目规划](docs/roadmap.md)。

发布前需独立核查名称、域名、应用商店、Homebrew 和相关商标，以及 Apple 商标使用规范；当前名称不代表已经完成商标或侵权审查。

网络监控代码基于用户提供的 `mac-stats` 项目（提交 `813cc0d`）；原项目未附带许可证，公开分发前应确认相关授权。

日历功能参考 [Itsycal](https://github.com/sfsam/Itsycal)，其 MIT 许可证见 [docs/licenses/Itsycal-LICENSE.txt](docs/licenses/Itsycal-LICENSE.txt)。
