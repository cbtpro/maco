# 国际化维护

Maco 主应用和日历小组件支持 `zh-Hans`、`en`，开发语言及缺省回退语言为英文。保留现有中文文案作为资源键，避免界面迁移引入含义不明确的缩写。

## 文案与格式

- `Maco/Resources/<语言>.lproj/Localizable.strings` 保存文案，主应用和小组件共享同一份资源。
- `Maco/Shared/Localization.swift` 提供 `L10n.tr`、`L10n.format`、`L10n.days`、`L10n.date`。普通字符串、枚举显示名、错误、通知和 CSV 表头都应通过这些入口处理。
- 格式化文案以完整句子为单位，保持各语言的参数类型和数量一致。数量变化使用 `Localizable.stringsdict`；目前天数使用单复数规则。
- 日历计算仍使用系统时区和每周起始日；日期和星期名称使用应用语言及系统地区。
- 用户名称、日程标题、提醒内容、URL、标识符、Codable 原始值和自定义模板正文不作为翻译键。
- 系统权限说明位于主应用的 `InfoPlist.strings`；小组件显示名称有独立的 `InfoPlist.strings`，避免把主应用权限声明打包进扩展。

## 语言选择与小组件

应用通过原生 Settings 场景提供语言选择，仅修改本应用的 `AppleLanguages` 偏好；选择「跟随系统」会移除本应用覆盖值。为保证系统菜单、权限提示及进程内已有数据的语言一致，语言更改在下次启动生效。

日历快照包含可选的 `languageIdentifier`，兼容之前没有这个字段的快照。小组件根据快照选择显示语言；没有快照时跟随自己的系统语言。主应用重启后重新导出快照并请求 WidgetKit 刷新，具体显示时机由系统决定。

## 消息模板兼容

以下两组变量在所有语言中均有效，已有模板不迁移、不覆盖：

| 内容 | 中文变量 | 英文变量 |
| --- | --- | --- |
| 目标名称 | `{{目标名称}}` | `{{targetName}}` |
| 目标地址 | `{{目标地址}}` | `{{targetAddress}}` |
| 状态 | `{{状态}}` | `{{status}}` |
| 延迟 | `{{延迟}}` | `{{latency}}` |
| 时间 | `{{时间}}` | `{{time}}` |

替换只扫描原始模板一次，目标名称内形似变量的用户文本不会被再次展开。

## 增加语言与验证

添加对应 `.lproj` 目录，翻译所有文案和权限说明，按语言规则添加复数形式，并更新 `project.yml` 的 `knownRegions` 及 `AppLanguage`。执行 `xcodegen generate` 后构建。

`LocalizationTests` 检查中英文资源键、格式参数、天数复数、权限说明、回退和应用语言设置；`LocalizedTemplateTests` 检查新旧模板兼容及用户文本保留。

```sh
xcodebuild -project Maco.xcodeproj -scheme Maco -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -testLanguage en test
xcodebuild -project Maco.xcodeproj -scheme Maco -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -testLanguage zh-Hans test
```

还应检查两种语言的长文案、设置弹窗、菜单和小组件布局。无签名测试不能验证系统权限弹窗和桌面小组件注册。
