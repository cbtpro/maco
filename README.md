# Maco

**Mac Organizer** · Your Mac, better organized.

让你的 Mac 井然有序。Maco 是面向普通用户和开发者的原生 macOS 系统管理工具箱。

## 当前状态

这是项目初始化版本，并非完整产品。应用提供模块导航和只读系统概况（macOS 版本、物理内存、用户目录所在卷的容量与可用空间）。其余模块均为占位页面；没有清理、卸载、修改系统、联网、AI、后台服务或数据收集功能。

Maco 在菜单栏提供「打开 Maco」和「退出 Maco」。关闭主窗口后应用仍会运行，可从菜单栏重新打开；选择「退出 Maco」或按 ⌘Q 完全退出。菜单栏驻留不代表开机自启动。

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

## 安全与后续规划

沙盒和 hardened runtime 已启用。未来访问用户文件、监测系统或执行维护操作需要分别评估沙盒、系统权限与分发方式，不能假设当前权限足够。清理功能实现前必须设计扫描预览、风险分级、排除规则、明确确认和可恢复机制；尤其不能默认删除开发环境或用户数据。详见 [项目规划](docs/roadmap.md)。

发布前需独立核查名称、域名、应用商店、Homebrew 和相关商标，以及 Apple 商标使用规范；当前名称不代表已经完成商标或侵权审查。
