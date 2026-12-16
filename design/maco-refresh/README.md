# Maco · Quiet Utility

最新：2026-12-16 可定制仪表盘修订，[概览预览](output/custom-dashboards/png/01-overview.png) · [系统监控预览](output/custom-dashboards/png/02-monitor.png) · [编辑状态](output/custom-dashboards/png/monitor-edit.png) · [可编辑 Sketch](output/custom-dashboards/Maco-Custom-Dashboards.sketch) · [六张画板演示](output/custom-dashboards/index.html)。两页共享卡片网格和编辑工具，支持排序、显示状态、普通／整行宽度、列数和间距；产品中自动持久保存。资源概况与 AI 额度分别作为一个区块参与布局，磁盘逐卷定制。运行 `python3 design/maco-refresh/update_dashboard_design.py` 生成，PNG 通过现有 renderer 输出。原在线 JSD 保持不变。

2026-12-16 概览修订：[浅色预览](output/overview-storage/png/01-overview.png) · [深色预览](output/overview-storage/png/16-dark-overview.png) · [可编辑 Sketch](output/overview-storage/Maco-Overview-Unified-Storage.sketch) · [本地设计稿](output/overview-storage/index.html)。内置与外置存储卷合并到顶部区域，磁盘卡片等宽、同一最小高度；下方负载与建议成对排列，空间变化与关注事项保持同一行高。窄窗口纵向排列。容量按存储卷分别展示，不把可能共享 APFS 容器的容量相加。

修订使用原有设计源，运行 `python3 design/maco-refresh/update_overview_design.py` 生成两张静态画板；按钮表示功能入口，不执行操作。PNG 使用同目录的 `render_previews.cjs`，设置 `MACO_DESIGN_OUT` 为修订目录。旧版在线文件与原生 `.jsd` 保留，尚未覆盖为本次修订。

依据用户提供的 Margin 仪表盘参考图，为 Maco 重新设计的可编辑界面稿。设计数据全部为示例，没有读取真实账号凭据，也没有运行迁移或清理操作。首轮设计交付未修改 SwiftUI 产品界面；后续实现与修订分别记录。

## 完整版补充设计

新增 **53 张**二级页面、操作状态、规划页和响应式规范，连同首轮共 **82 张画板、10 个设计页面**。首轮文件保留。详见 [完整交付与覆盖清单](COMPLETE.md)，或打开 [完整演示稿](output/expanded/index.html)。

完整版：[即时设计](https://js.design/f/6b2121966e4538455c9421bf) · [原生 JSD](output/expanded/Maco-Quiet-Utility-Complete.jsd) · [完整设计包](output/expanded/Maco-Quiet-Utility-Complete-Design-Package.zip)。下文为首轮 29 张画板的说明。

## 交付

- **即时设计在线文件**：[Maco-Quiet-Utility](https://js.design/f/6b20f9af6e4538455c915553)。文件位于当前登录账号的个人文件中，没有更改公开分享权限。
- **即时设计原生文件**：[Maco-Quiet-Utility.jsd](output/Maco-Quiet-Utility.jsd)。经界面执行“导出本地文件”生成，不是将其他格式改后缀。
- **可编辑交换源文件**：[Maco-Quiet-Utility.sketch](output/Maco-Quiet-Utility.sketch)。按 Sketch 公开格式生成并通过 JSON Schema 校验，已在即时设计中成功导入。
- **本地演示稿**：[index.html](output/index.html)。用浏览器直接打开；左侧导航、迁移检视 → 确认 → 执行 → 暂停／结果等入口提供画板跳转。所有操作都是设计演示，不连接 Maco 引擎。
- **预览**：[PNG](output/png/)、[SVG](output/svg/)，以及 [画板清单](output/manifest.json)。
- **可维护源**：[build_design.py](build_design.py)、[render_previews.cjs](render_previews.cjs)、[scenes.json](output/scenes.json)。

即时设计官方支持 [Sketch 文件导入、编辑及原生本地文件导出](https://js.design/special/article/sketch.html)。本地 `.jsd` 可在工作台“导入文件”中重新导入。

## 参考图设计元素分析

| 元素 | 参考图表现 | Maco 中的处理 |
| --- | --- | --- |
| 整体气质 | 暖灰、纸白、墨黑，低装饰性的数据工作台 | 使用暖灰画布和浅白卡片，把色彩留给动作与状态 |
| 导航 | 窄侧栏、搜索、黑底选中、分组及底部工具 | 将原有长列表分为工作台、工作空间、更多工具；AI、日志、设置放在底部 |
| 布局 | 卡片按列对齐，重点卡片大小有差异 | 概览用三列；迁移、清理、日志转为适合数据比较的宽表格 |
| 字体 | 大数字与小标题形成鲜明层次 | 页面标题 30，指标 38–72，卡片标题 18–22，正文 13–14，辅助信息 11–12 |
| 容器 | 大圆角、细描边、极轻阴影 | 卡片圆角 22，按钮 10，1 px 边框；避免层层投影 |
| 色彩 | 蓝色数据、玫红差异、蓝橙渐变洞察卡 | 蓝色表示主要动作与进行中，绿色表示完成，琥珀表示暂停／待处理，玫红表示失败／关注 |
| 图表 | 精简坐标、少量网格、颜色突出当前值 | 内外磁盘分别显示趋势；空间柱图突出今天，读写曲线分色 |
| 洞察 | 渐变卡突出一条重点建议 | 用于空间建议和订阅窗口，不用于堆叠所有指标 |
| 工具条 | 日期、筛选和导出都紧凑排列 | 筛选和按钮保留内容宽度；能展开比较的选择不放进下拉框 |
| 列表 | 状态与任务摘要配合图标 | 迁移队列、关注事项、占用程序和失败结果持续可见 |

没有复制参考图的品牌、业务文案、头像或水印。图形和布局为 Maco 重新绘制。

## 页面与信息架构

文件包含 **4 个页面、29 张 1440 × 1000 画板**。

| 页面 | 数量 | 内容 |
| --- | ---: | --- |
| 01 · 设计基础 | 2 | 参考图分析、色板、排版、按钮、状态、表格与进度规范 |
| 02 · 产品界面 | 16 | 概览、系统监控、磁盘管理、系统清理、日历、甘特图、容器、自动化、AI 额度、日志、通用设置、快捷键、Web 管理、隐私与安全、网络、应用与开发 |
| 03 · 迁移与恢复 | 8 | 迁移检视、最终确认、执行、暂停、失败、结果、恢复检视、恢复执行 |
| 04 · 深色与小组件 | 3 | 深色概览、深色磁盘管理、日历／甘特图及状态组件规范 |

导航与当前模块的对应关系：

| 新入口 | 当前模块 |
| --- | --- |
| 工作台：概览、系统监控、磁盘管理、系统清理、后台任务 | `overview`、`monitoring`、`storage`、`cleanup`、`migrationTasks` |
| 工作空间：日历与计划、容器管理、自动化 | `calendar` / `gantt`、`containers`、`automation` |
| 更多工具：网络与连接、应用与开发 | `network`；`applications` / `developer` / `files` / `system` |
| 底部：Maco AI、操作日志、设置 | `assistant`、`logs`；通用／快捷键／Web／隐私与安全 |

当前仍为占位功能的应用、文件与系统工具，集中画板明确标为“规划稿”，不表示这些功能已完成开发。小组件中新增的磁盘／迁移状态组件也标明为规划组件。

## 关键交互

### 迁移与恢复

- 检查基线在前，传输方式平铺展示；切换方式仅检查差异项，不让用户重复等待全量检查。
- 检视页重点呈现来源、容量、步骤、占用程序处理、目标磁盘。下一步是最终确认，只有最终确认画板出现“开始迁移”。
- 最终确认固定在底部，列出停止开发任务、复制与校验、符号链接、原件保留和释放规则。
- 执行任务使用独立窗口，其他模块可继续使用；磁盘管理锁定并提供返回任务入口。
- 三栏分别是完整任务队列、S 型流程画布、当前阶段详情。完成节点保留，不随阶段切换消失。
- 总进度和阶段进度分开；队列显示每个项目容量。未知进度从初始位置开始，不能预填 50%。
- 画布规范支持拖拽、缩放、适应画布和超出范围滚动；设计演示中的按钮用于说明入口，不实现实际画布引擎。
- 暂停和恢复由落盘断点支撑，退出与重启后仍应能继续；静态稿不模拟正在执行的真实任务。
- 失败留在结果页，显示实际阶段、原因、占用程序、PID、影响目录和恢复结果。示例数据不作为真实故障诊断。
- 恢复使用独立检视页，明确外置来源与内置原始目录；恢复成功并验证后才清理外置副本。
- 7z 详细模式后续实现时，在对应节点展示当前分包名称、序号、包大小、压缩／传输／解压状态；不能用一个全局进度代替每包进度。

### 表格与清理

迁移、清理、任务检视与日志使用表格。清理表格包含项目、受影响程序、受影响目录、命令、预估容量和复制入口；详情解释清理影响。“复制”不执行，执行需先检视。CSV 管理入口放在工具条中，错误 CSV 的备份与重置提示沿用产品安全规则。

### 日历与小组件

日历翻页按钮相邻；主界面和甘特图双向切换。月历保留周末、节假日、节气和跨天泳道，侧面显示选中日期安排。小日历不放上月、下月、今天等常用操作按钮，点击进入主应用。

### 安全与反馈

Web 管理收进设置，明确管理员仅限本机、LAN HTTP 明文和 SSH 隧道建议。新 AI 令牌默认只读，写操作权限单独授予。日志详情和复制都展示脱敏内容。占用任务处理要明确告知用户，不隐藏程序名，也不宣称能绕过系统保护。

## 视觉规范与实现建议

- 基准：1440 × 1000；导航区约 224，内容区左起 260，外边距 24–44，卡片间距 20–24。
- 表格：标题行 40，业务行约 60–68；主要名称与路径分成两行，容量与状态对齐。
- 按钮：高 36；一个区域保留一个主要动作，其余使用普通按钮、行内操作或更多菜单。
- 焦点：键盘焦点使用清晰描边；状态同时用文字和图标表达，不能仅靠颜色。
- 动效：状态过渡 160–180 ms；已知进度随数据平滑更新；未知进度只展示运行提示；支持系统减少动态效果设置。
- 窄窗口实现：先折叠导航和次要详情，再允许表格横向滚动；执行时保留队列与当前阶段入口。此文件没有另外绘制每个窗口宽度的响应式画板。
- 建议按 MVVM 继续实现；将色板、卡片、表格、状态、工具条、进度和流程节点抽成共享组件。

字体使用 macOS 系统的 PingFang SC、Helvetica Neue、Menlo。本机 PNG 中已渲染中文。浏览器版即时设计的本机字体连接状态可能与客户端不同：如出现字体提示，可使用即时设计客户端或连接官方字体助手，再按文件中的系统字体编辑。未将文字轮廓化为路径，便于后续修改；组件规范是可编辑分组，未宣称所有重复元素已关联为原生主组件／实例。

## 生成与校验

Sketch 交换文件依据 [Sketch 公开文件格式](https://developer.sketch.com/file-format/)构建。生成脚本依赖官方 schema 快照 `@sketch-hq/sketch-file-format@6.5.0`（仅用于离线交换格式校验，不加入 Maco 运行时）及 Python `jsonschema`；预览使用 `@resvg/resvg-js@2.6.2`，不运行浏览器生成截图。

```sh
python3 -m venv /tmp/maco-design-venv
/tmp/maco-design-venv/bin/pip install jsonschema
npm install --prefix /tmp/maco-design-tools --ignore-scripts --registry=https://registry.npmjs.org @sketch-hq/sketch-file-format@6.5.0 @resvg/resvg-js@2.6.2
export MACO_DESIGN_TOOLS=/tmp/maco-design-tools
/tmp/maco-design-venv/bin/python design/maco-refresh/build_design.py
node design/maco-refresh/render_previews.cjs
```

这会更新 Sketch、SVG、PNG 和本地演示稿。`.jsd` 由即时设计客户端／网页的“导出本地文件”生成，脚本不会伪造原生格式，也不会自动覆盖云端设计。Sketch 中包含可识别的跳转信息，但没有宣称跨格式导入后保留所有原生原型行为；本地 HTML 的画板跳转可独立检视。

验证结果见 [delivery-audit.json](output/delivery-audit.json)。
