# Maco 完整页面设计

沿用 Quiet Utility 的暖灰画布、纸白卡片、墨色导航和语义色。保留首轮 29 张画板，补充 53 张，共 82 张、10 个设计页面。

本轮只补设计，不修改 SwiftUI 产品界面。页面重组、表单和异常态是供后续开发检视的方案；四个工具模块明确标为规划稿。所有账号、路径、容量、状态和访问地址都是设计示例。

## 交付

- [完整演示稿](output/expanded/index.html)：从设计索引开始；画板切换和按钮跳转只演示，不连接 Maco。
- [即时设计在线完整版](https://js.design/f/6b2121966e4538455c9421bf)。已通过界面核实 10 个页面，并抽查新增画板；保留当前账号权限，没有开启公开分享。
- [即时设计原生 JSD](output/expanded/Maco-Quiet-Utility-Complete.jsd)：由在线完整版“导出本地文件”生成。
- [可编辑 Sketch 交换文件](output/expanded/Maco-Quiet-Utility-Complete-v2.sketch)：已成功导入的兼容版本。
- [完整设计包](output/expanded/Maco-Quiet-Utility-Complete-Design-Package.zip)。
- [新增页面总览](output/expanded/contact-sheet.png) / [PNG](output/expanded/png/) / [SVG](output/expanded/svg/)。
- [画板清单](output/expanded/manifest.json)、[功能覆盖清单](output/expanded/coverage.json) 和 [校验报告](output/expanded/delivery-audit.json)。

首轮在线文件和本地文件保留。完整版首次导入生成了空白文档；换用完整重映射图层 ID 的兼容交换文件后导入成功。该现象不等于已经确定厂商内部原因。兼容处理不改变画面、文本或跳转目标，可通过 `prepare_jsdesign_import.py` 复现。原生 JSD 的 ZIP 完整性通过检查；其内部专有二进制未解码，原生连线和字体替换未逐项验证。全部 82 张本地预览及 1,074 个演示跳转通过本地结构校验。

## 页面分类

| 设计页面 | 画板数量 |
| --- | ---: |
| 01 · 设计基础 | 3 |
| 02 · 产品界面 | 16 |
| 03 · 迁移与恢复 | 8 |
| 04 · 深色与小组件 | 3 |
| 05 · 磁盘与项目 | 12 |
| 06 · 清理与日历 | 10 |
| 07 · 容器与自动化 | 8 |
| 08 · 账号与网络 | 10 |
| 09 · 工具规划 | 4 |
| 10 · Web 与适配 | 8 |

## 本轮补充清单

“来源组件”说明对应的现有能力或重构落点，不表示新画板已在产品中实现。系统文件选择器、官方登录页等由系统／厂商提供的界面仅画承载与状态，不仿制凭据输入。

| 画板 | 来源组件或能力 | 范围 |
| --- | --- | --- |
| [后台迁移任务](output/expanded/png/22-background-tasks.png) | `BackgroundMigrationTasksView` | 现有功能设计 |
| [记录与恢复](output/expanded/png/23-migration-history.png) | `StorageMigrationView.history` | 现有功能设计 |
| [添加或修改项目](output/expanded/png/24-project-editor.png) | `StorageMigrationView.projectEditor` | 现有功能设计 |
| [项目识别策略](output/expanded/png/25-project-policies.png) | `MigrationProjectPolicyView` | 现有功能设计 |
| [检视策略变更](output/expanded/png/26-policy-import.png) | `MigrationProjectPolicyView.preview` | 现有功能设计 |
| [磁盘与目录访问](output/expanded/png/27-directory-access.png) | `DirectoryAccess / StorageMigrationView` | 现有功能设计 |
| [性能检测与传输策略](output/expanded/png/28-performance.png) | `SystemPerformanceProbe / MigrationPerformancePolicy` | 现有功能设计 |
| [7z 分包 · 详细进度](output/expanded/png/29-archive-details.png) | `MigrationArchiveTransfer / MigrationWorkflowView` | 现有功能设计 |
| [验证工具后释放内置原件](output/expanded/png/30-release-original.png) | `MigrationTaskWindowController / StorageMigrationView` | 现有功能设计 |
| [失败残留检视](output/expanded/png/31-failed-cleanup.png) | `StorageMigrationView.failedCleanup` | 现有功能设计 |
| [空间方案](output/expanded/png/32-space-plans.png) | `SpaceReclaimView` | 现有功能设计 |
| [可重建缓存](output/expanded/png/33-cache-catalog.png) | `RebuildableCacheView` | 现有功能设计 |
| [macOS 视频壁纸](output/expanded/png/34-wallpapers.png) | `WallpaperCacheView` | 现有功能设计 |
| [检视清理操作](output/expanded/png/35-cleanup-confirm.png) | `CleanupCommandViewModel / RebuildableCacheView` | 现有功能设计 |
| [清理结果](output/expanded/png/36-cleanup-result.png) | `RebuildableCacheView / CleanupCommandViewModel` | 现有功能设计 |
| [CSV 配置格式错误](output/expanded/png/37-csv-invalid.png) | `CleanupCSVViewModel / CleanupCSVRepository` | 现有功能设计 |
| [日历设置](output/expanded/png/38-calendar-settings.png) | `CalendarSettingsView` | 现有功能设计 |
| [新建日程](output/expanded/png/39-event-editor.png) | `NewCalendarEventView` | 现有功能设计 |
| [日期与日程详情](output/expanded/png/40-day-detail.png) | `CalendarPanelView.agenda` | 现有功能设计 |
| [Compose 项目](output/expanded/png/41-container-projects.png) | `ContainerManagementView.projectTable` | 现有功能设计 |
| [容器详情与挂载](output/expanded/png/42-container-detail.png) | `ContainerManagementView.detail` | 现有功能设计 |
| [容器日志](output/expanded/png/43-container-logs.png) | `ContainerManagementView.detail.logs` | 现有功能设计 |
| [容器空间分析](output/expanded/png/44-container-space.png) | `ContainerManagementView.spacePage` | 现有功能设计 |
| [容器操作任务](output/expanded/png/45-container-jobs.png) | `ContainerManagementView.jobsPage` | 现有功能设计 |
| [检视容器操作](output/expanded/png/46-container-confirm.png) | `ContainerManagementView.confirmation` | 现有功能设计 |
| [新增定时任务](output/expanded/png/47-automation-editor.png) | `AutomationView.creationForm` | 现有功能设计 |
| [任务执行历史](output/expanded/png/48-automation-history.png) | `AutomationView results / BackgroundScheduleStore` | 现有功能设计 |
| [DeepSeek 连接设置](output/expanded/png/49-ai-settings.png) | `AIUsageSettingsView` | 现有功能设计 |
| [登录 OpenAI](output/expanded/png/50-openai-login.png) | `OpenAILoginWindow` | 现有功能设计 |
| [导入浏览器登录](output/expanded/png/51-browser-import.png) | `BrowserLoginImportView` | 现有功能设计 |
| [额度连接与缓存状态](output/expanded/png/52-ai-errors.png) | `AIUsageDashboardView / AIUsageViewModel` | 现有功能设计 |
| [监控配置](output/expanded/png/53-network-targets.png) | `NetworkMonitoring.SettingsView targets` | 现有功能设计 |
| [网络告警规则](output/expanded/png/54-network-alerts.png) | `NetworkMonitoring.SettingsView alertRulesSection` | 现有功能设计 |
| [新增通知渠道](output/expanded/png/55-network-notifications.png) | `NetworkMonitoring.WebhookEditView` | 现有功能设计 |
| [网络监控设置](output/expanded/png/56-network-settings.png) | `NetworkMonitoring.SettingsView general` | 现有功能设计 |
| [应用管理](output/expanded/png/57-apps.png) | `Applications placeholder` | 规划稿 / 未实现 |
| [开发者工具](output/expanded/png/58-developer.png) | `Developer placeholder` | 规划稿 / 未实现 |
| [文件管理](output/expanded/png/59-files.png) | `Files placeholder` | 规划稿 / 未实现 |
| [系统工具](output/expanded/png/60-system.png) | `System placeholder` | 规划稿 / 未实现 |
| [Web 工作台](output/expanded/png/61-web-overview.png) | `WebManagementRouter HTML overview` | 现有功能设计 |
| [Web 迁移任务](output/expanded/png/62-web-tasks.png) | `WebFileOperations / WebManagementRouter` | 现有功能设计 |
| [AI 技能与访问令牌](output/expanded/png/63-web-skills.png) | `WebSkillDocument / WebAccessStore` | 现有功能设计 |
| [检视 AI 访问权限](output/expanded/png/64-token-review.png) | `WebManagementRouter token creation` | 现有功能设计 |
| [窄窗口 · 工作台](output/expanded/png/65-narrow-layout.png) | `RootView / adaptive layout` | 响应式设计规范 |
| [窄窗口 · 迁移任务](output/expanded/png/66-narrow-task.png) | `MigrationExecutionPanel / MigrationWorkflowView` | 响应式设计规范 |
| [深色 · 设置与表单](output/expanded/png/67-dark-settings.png) | `MacoSettingsView / MacoPalette` | 深色设计规范 |
| [空、载入与异常状态](output/expanded/png/68-state-gallery.png) | `Shared states across implemented modules` | 状态设计规范 |
| [恢复结果与外置副本](output/expanded/png/70-restore-result.png) | `MigrationTaskWindowController.restoreResult` | 现有功能设计 |
| [高级自定义迁移](output/expanded/png/71-custom-transfer.png) | `StorageMigrationView.customMigration` | 现有功能设计 |
| [监控配置集](output/expanded/png/72-network-profile.png) | `NetworkMonitoringView profile creation / rename` | 现有功能设计 |
| [OpenAI 账号连接](output/expanded/png/73-openai-account.png) | `AIUsageSettingsView OpenAI` | 现有功能设计 |
| [维护清理 CSV](output/expanded/png/74-csv-management.png) | `CleanupCSVViewModel / CleanupCSVRepository` | 现有功能设计 |
| [设计补全索引](output/expanded/png/69-design-index.png) | `Design coverage inventory` | 设计交付导航 |

## 关键交互补充

- 日历设置按内容撑开，达到最大高度后内容滚动；标题与完成按钮在顶部固定。
- 长表格按可用高度滚动；窄窗口先重排工具栏和卡片，保留固定底部确认。
- 后台迁移页只读；迁移和恢复各有独立检视、执行和结果。
- 清理先展示真实命令、程序与目录；复制不执行，永久删除留待用户明确确认。
- CSV 错误先备份；备份失败不覆盖；提示具体行列与恢复结果。
- 定时任务新增默认关闭；手动运行与调度记录分开标识。
- AI 登录使用官方网页；导入限 OpenAI 平台本地存储，不复制密码库、Cookie 或其他网站数据。
- AI 技能地址默认为只读，写权限逐项检视；设计稿不包含真实 token。
- 应用、开发、文件和系统四个工具页是规划稿。容器清理仍只预览，全部数据卷保留。

## 复现

```sh
MACO_DESIGN_OUT="$PWD/design/maco-refresh/output/expanded" \
MACO_DESIGN_FILE=Maco-Quiet-Utility-Complete \
python3 design/maco-refresh/build_design.py --complete
MACO_DESIGN_OUT="$PWD/design/maco-refresh/output/expanded" \
node design/maco-refresh/render_previews_batch.cjs --supplement-only
python3 design/maco-refresh/audit_design.py design/maco-refresh/output/expanded
python3 design/maco-refresh/prepare_jsdesign_import.py \
  design/maco-refresh/output/expanded/Maco-Quiet-Utility-Complete.sketch \
  design/maco-refresh/output/expanded/Maco-Quiet-Utility-Complete-v2.sketch
```

交换格式和 resvg 依赖沿用首轮工具，批量预览额外需要 Python Pillow。字体仅从本机加载，不随设计包分发。`MACO_PREVIEW_FONT_DIR` 可指定只用于本机预览的字体目录，减少重复解析大字体的耗时。

本地演示已通过浏览器界面验证：默认打开设计索引，索引跳转到后台任务，画板选择器切换到日历设置。演示表现为画板间跳转；内容滚动、权限确认、表单提交等行为以设计说明为准，尚未连接真实业务。
