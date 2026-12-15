# 开发模式组件名称

Debug 构建默认在每个已接入的自定义组件右上角显示名称。可在「开发 → 显示组件名称」或「通用设置 → 开发调试」切换，快捷键为 ⌘⌥⇧I，设置跨重启保留。

嵌套组件的名称按层级轻微错开，减少右上角重叠。名称只是透明于鼠标事件的文字水印，不显示边框，不响应点击或悬停，不打开浮窗，不创建事件监听。正常按钮、输入框和滚动操作照常响应。Release 和 Widget 扩展不显示名称。

现有主应用自定义 SwiftUI View 与迁移流程节点复用公共 `DebugComponentBoundary`。新组件可包裹 body：

```swift
var body: some View {
    DebugComponentBoundary("MyView") {
        // 原有布局
    }
}
```

函数生成的卡片也可使用 `.debugComponent("Parent.card")`。标记针对应用自定义组件，SwiftUI 系统控件通过所属组件定位。
