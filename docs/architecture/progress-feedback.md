# 公共任务进度组件

`Maco/Shared/TaskProgressBar.swift` 提供与迁移业务无关的 `TaskProgressBar`，批次、整体及单阶段进度共用它。后台扫描、清理或其他长任务也可接入；紧凑工具栏中的原生短时加载指示器仍可保留。

```swift
TaskProgressBar(
    title: L10n.tr("本阶段"),
    fraction: progress.stageFraction, // nil 表示无法估计，不使用虚构百分比
    status: isPaused ? .paused : .active,
    operationID: transactionID + ":" + stageID
)
```

- `active`：已知进度按实际值做 0.35 秒缓出过渡，填充内有轻微扫光；未知进度固定在左端初始位置，只做轻微透明度呼吸，不移动或扩大填充。
- `paused` / `waiting` / `confirmation`：保留实际值并静止，明确区别暂停、等待资源和等待用户确认。
- `completed`：显示完整进度和完成文字；`failed` 保留实际进度，并提示查看原因；`idle` 表示尚未开始。
- `operationID` 在任务或阶段改变时更新，取消跨阶段的过渡。进度下调立即反映，不人为保持较高值。非有限值转换为未知，正常值限制在 0–1。
- 只在活动场景且系统未开启“减少动态效果”时运行动效。扫光限定在局部 `TimelineView`，最高 24 帧/秒；不使用业务计时器推进百分比，不让父页面随动画逐帧刷新。
- `ProgressView` 保留原生无障碍角色，提供任务名、当前值和状态；百分比不足 1 时不四舍五入为 100%。状态同时用文字表达，不依赖颜色。

迁移本阶段使用阶段 ID；整体进度保持同一操作标识；批次区分方案检查和迁移。组件只负责显示，暂停、取消、真实计数及校验仍由原业务负责。

实现参考 [Apple Progress indicators](https://developer.apple.com/design/human-interface-guidelines/progress-indicators)，使用确定/不确定进度、稳定布局与真实反馈。`MigrationWorkflowTests` 覆盖数据清洗、动效门槛、阶段重置、渲染，以及同一个视图从 20%→60%→10% 时实际填充宽度变化；独立原生预览验证活动/暂停/重置和辅助功能读数。
