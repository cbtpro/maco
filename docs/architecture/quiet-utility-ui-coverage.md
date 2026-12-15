# 补充设计到产品的对应关系

本轮以共享主题和检视组件覆盖现有二级界面，并保留已有引擎与 MVVM 边界。设计中的官方网页登录、系统目录授权仍由厂商／系统承载。规划模块只实现规划展示，不冒充业务能力。

| 设计画板 | 产品落点 | 处理方式 |
| --- | --- | --- |
| [后台迁移任务](../../design/maco-refresh/output/expanded/png/22-background-tasks.png) | `BackgroundMigrationTasksView` | 原有界面采用共享主题，补充检视与状态层级 |
| [记录与恢复](../../design/maco-refresh/output/expanded/png/23-migration-history.png) | `StorageMigrationView.history` | 原有界面采用共享主题，补充检视与状态层级 |
| [添加或修改项目](../../design/maco-refresh/output/expanded/png/24-project-editor.png) | `StorageMigrationView.projectEditor` | 原有界面采用共享主题，补充检视与状态层级 |
| [项目识别策略](../../design/maco-refresh/output/expanded/png/25-project-policies.png) | `MigrationProjectPolicyView` | 原有界面采用共享主题，补充检视与状态层级 |
| [检视策略变更](../../design/maco-refresh/output/expanded/png/26-policy-import.png) | `MigrationProjectPolicyView.preview` | 原有界面采用共享主题，补充检视与状态层级 |
| [磁盘与目录访问](../../design/maco-refresh/output/expanded/png/27-directory-access.png) | `DirectoryAccess / StorageMigrationView` | 原有界面采用共享主题，补充检视与状态层级 |
| [性能检测与传输策略](../../design/maco-refresh/output/expanded/png/28-performance.png) | `SystemPerformanceProbe / MigrationPerformancePolicy` | 原有界面采用共享主题，补充检视与状态层级 |
| [7z 分包 · 详细进度](../../design/maco-refresh/output/expanded/png/29-archive-details.png) | `MigrationArchiveTransfer / MigrationWorkflowView` | 原有界面采用共享主题，补充检视与状态层级 |
| [验证工具后释放内置原件](../../design/maco-refresh/output/expanded/png/30-release-original.png) | `MigrationTaskWindowController / StorageMigrationView` | 原有界面采用共享主题，补充检视与状态层级 |
| [失败残留检视](../../design/maco-refresh/output/expanded/png/31-failed-cleanup.png) | `StorageMigrationView.failedCleanup` | 先检视候选任务，再调用原有安全清理引擎 |
| [空间方案](../../design/maco-refresh/output/expanded/png/32-space-plans.png) | `SpaceReclaimView` | 原有界面采用共享主题，补充检视与状态层级 |
| [可重建缓存](../../design/maco-refresh/output/expanded/png/33-cache-catalog.png) | `RebuildableCacheView` | 原有界面采用共享主题，补充检视与状态层级 |
| [macOS 视频壁纸](../../design/maco-refresh/output/expanded/png/34-wallpapers.png) | `WallpaperCacheView` | 原有界面采用共享主题，补充检视与状态层级 |
| [检视清理操作](../../design/maco-refresh/output/expanded/png/35-cleanup-confirm.png) | `CleanupCommandViewModel / RebuildableCacheView` | 原有界面采用共享主题，补充检视与状态层级 |
| [清理结果](../../design/maco-refresh/output/expanded/png/36-cleanup-result.png) | `RebuildableCacheView / CleanupCommandViewModel` | 结果页保留成功／具体错误；不估算未测得的释放容量 |
| [CSV 配置格式错误](../../design/maco-refresh/output/expanded/png/37-csv-invalid.png) | `CleanupCSVViewModel / CleanupCSVRepository` | 独立 CSV 管理／错误详情，沿用备份与恢复规则 |
| [日历设置](../../design/maco-refresh/output/expanded/png/38-calendar-settings.png) | `CalendarSettingsView` | 原有界面采用共享主题，补充检视与状态层级 |
| [新建日程](../../design/maco-refresh/output/expanded/png/39-event-editor.png) | `NewCalendarEventView` | 原有界面采用共享主题，补充检视与状态层级 |
| [日期与日程详情](../../design/maco-refresh/output/expanded/png/40-day-detail.png) | `CalendarPanelView.agenda` | 原有界面采用共享主题，补充检视与状态层级 |
| [Compose 项目](../../design/maco-refresh/output/expanded/png/41-container-projects.png) | `ContainerManagementView.projectTable` | 原有界面采用共享主题，补充检视与状态层级 |
| [容器详情与挂载](../../design/maco-refresh/output/expanded/png/42-container-detail.png) | `ContainerManagementView.detail` | 原有界面采用共享主题，补充检视与状态层级 |
| [容器日志](../../design/maco-refresh/output/expanded/png/43-container-logs.png) | `ContainerManagementView.detail.logs` | 原有界面采用共享主题，补充检视与状态层级 |
| [容器空间分析](../../design/maco-refresh/output/expanded/png/44-container-space.png) | `ContainerManagementView.spacePage` | 原有界面采用共享主题，补充检视与状态层级 |
| [容器操作任务](../../design/maco-refresh/output/expanded/png/45-container-jobs.png) | `ContainerManagementView.jobsPage` | 原有界面采用共享主题，补充检视与状态层级 |
| [检视容器操作](../../design/maco-refresh/output/expanded/png/46-container-confirm.png) | `ContainerManagementView.confirmation` | 原有界面采用共享主题，补充检视与状态层级 |
| [新增定时任务](../../design/maco-refresh/output/expanded/png/47-automation-editor.png) | `AutomationView.creationForm` | 原有界面采用共享主题，补充检视与状态层级 |
| [任务执行历史](../../design/maco-refresh/output/expanded/png/48-automation-history.png) | `AutomationView results / BackgroundScheduleStore` | 展示后台已有真实结果，区分手动／定时触发 |
| [DeepSeek 连接设置](../../design/maco-refresh/output/expanded/png/49-ai-settings.png) | `AIUsageSettingsView` | 原有界面采用共享主题，补充检视与状态层级 |
| [登录 OpenAI](../../design/maco-refresh/output/expanded/png/50-openai-login.png) | `OpenAILoginWindow` | 原有界面采用共享主题，补充检视与状态层级 |
| [导入浏览器登录](../../design/maco-refresh/output/expanded/png/51-browser-import.png) | `BrowserLoginImportView` | 原有界面采用共享主题，补充检视与状态层级 |
| [额度连接与缓存状态](../../design/maco-refresh/output/expanded/png/52-ai-errors.png) | `AIUsageDashboardView / AIUsageViewModel` | 原有界面采用共享主题，补充检视与状态层级 |
| [监控配置](../../design/maco-refresh/output/expanded/png/53-network-targets.png) | `NetworkMonitoring.SettingsView targets` | 原有界面采用共享主题，补充检视与状态层级 |
| [网络告警规则](../../design/maco-refresh/output/expanded/png/54-network-alerts.png) | `NetworkMonitoring.SettingsView alertRulesSection` | 原有界面采用共享主题，补充检视与状态层级 |
| [新增通知渠道](../../design/maco-refresh/output/expanded/png/55-network-notifications.png) | `NetworkMonitoring.WebhookEditView` | 原有界面采用共享主题，补充检视与状态层级 |
| [网络监控设置](../../design/maco-refresh/output/expanded/png/56-network-settings.png) | `NetworkMonitoring.SettingsView general` | 原有界面采用共享主题，补充检视与状态层级 |
| [应用管理](../../design/maco-refresh/output/expanded/png/57-apps.png) | `Applications placeholder` | 独立规划详情，明确标记未实现 |
| [开发者工具](../../design/maco-refresh/output/expanded/png/58-developer.png) | `Developer placeholder` | 独立规划详情，明确标记未实现 |
| [文件管理](../../design/maco-refresh/output/expanded/png/59-files.png) | `Files placeholder` | 独立规划详情，明确标记未实现 |
| [系统工具](../../design/maco-refresh/output/expanded/png/60-system.png) | `System placeholder` | 独立规划详情，明确标记未实现 |
| [Web 工作台](../../design/maco-refresh/output/expanded/png/61-web-overview.png) | `WebManagementRouter HTML overview` | 原有界面采用共享主题，补充检视与状态层级 |
| [Web 迁移任务](../../design/maco-refresh/output/expanded/png/62-web-tasks.png) | `WebFileOperations / WebManagementRouter` | 原有界面采用共享主题，补充检视与状态层级 |
| [AI 技能与访问令牌](../../design/maco-refresh/output/expanded/png/63-web-skills.png) | `WebSkillDocument / WebAccessStore` | 原有界面采用共享主题，补充检视与状态层级 |
| [检视 AI 访问权限](../../design/maco-refresh/output/expanded/png/64-token-review.png) | `WebManagementRouter token creation` | 原有界面采用共享主题，补充检视与状态层级 |
| [窄窗口 · 工作台](../../design/maco-refresh/output/expanded/png/65-narrow-layout.png) | `RootView / adaptive layout` | 沿用适配与语义色，统一表单、空状态、错误和检视组件 |
| [窄窗口 · 迁移任务](../../design/maco-refresh/output/expanded/png/66-narrow-task.png) | `MigrationExecutionPanel / MigrationWorkflowView` | 沿用适配与语义色，统一表单、空状态、错误和检视组件 |
| [深色 · 设置与表单](../../design/maco-refresh/output/expanded/png/67-dark-settings.png) | `MacoSettingsView / MacoPalette` | 沿用适配与语义色，统一表单、空状态、错误和检视组件 |
| [空、载入与异常状态](../../design/maco-refresh/output/expanded/png/68-state-gallery.png) | `Shared states across implemented modules` | 沿用适配与语义色，统一表单、空状态、错误和检视组件 |
| [恢复结果与外置副本](../../design/maco-refresh/output/expanded/png/70-restore-result.png) | `MigrationTaskWindowController.restoreResult` | 原有界面采用共享主题，补充检视与状态层级 |
| [高级自定义迁移](../../design/maco-refresh/output/expanded/png/71-custom-transfer.png) | `StorageMigrationView.customMigration` | 原有界面采用共享主题，补充检视与状态层级 |
| [监控配置集](../../design/maco-refresh/output/expanded/png/72-network-profile.png) | `NetworkMonitoringView profile creation / rename` | 原有界面采用共享主题，补充检视与状态层级 |
| [OpenAI 账号连接](../../design/maco-refresh/output/expanded/png/73-openai-account.png) | `AIUsageSettingsView OpenAI` | 原有界面采用共享主题，补充检视与状态层级 |
| [维护清理 CSV](../../design/maco-refresh/output/expanded/png/74-csv-management.png) | `CleanupCSVViewModel / CleanupCSVRepository` | 独立 CSV 管理／错误详情，沿用备份与恢复规则 |
| [设计补全索引](../../design/maco-refresh/output/expanded/png/69-design-index.png) | `Design coverage inventory` | 设计交付索引，不是产品功能页 |

验证证据与发布结果见 [实施记录](../plans/quiet-utility-ui-complete.md)。界面抽查不等于全部真实数据操作已执行；本轮不执行真实迁移、清理、账号导入或容器启停。
