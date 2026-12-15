# 自定义系统清理 CSV

系统清理 → CSV 配置提供“编辑空间方案 CSV”“编辑清理命令 CSV”“打开 CSV 目录”和“重新加载 CSV”。首次进入自动初始化两份文件；保存修改后重新加载，或重新进入页面。

- `commands.csv`：清理命令表，包括条目、分类、范围、命令、说明、注意事项及文档链接。
- `plans.csv`：空间方案表，包括分类、处理方式、步骤、注意事项、导航与检查动作。

默认模板源文件位于 `Maco/Resources/CleanupDefaults`，打包后是只读资源。用户副本位于当前应用的 Application Support 下的 `Maco/SystemCleanup`；正式沙盒应用通常为 `~/Library/Containers/com.chenbitao.maco/Data/Library/Application Support/Maco/SystemCleanup`，以“打开 CSV 目录”显示的位置为准。升级不会覆盖已存在且有效的用户 CSV，模板新条目也不会自动合并进用户修改。

缓存执行表和视频壁纸表的实时目录、容量、状态仍来自受控扫描，CSV 不扩大内置清理引擎的删除白名单。这里不把磁盘统计或迁移任务记录保存成可编辑配置。

## 通用格式

使用 UTF-8 编码，可有 BOM；逗号分隔，支持 LF/CRLF。字段含逗号、双引号或换行时用双引号包围，内部双引号写为两个双引号。空白行可忽略，不支持以 # 开头的注释行。表头字段必须完整且唯一，可调整列顺序。每个文件最多 2 MiB、5000 条记录。只保留表头是有效的空表，不会自动恢复默认。

建议用文本编辑器，或使用表格软件导出为 UTF-8 CSV；不要把 `.numbers` / `.xlsx` 直接改后缀。ID 在同一个 CSV 内唯一，仅可包含字母、数字、点、下划线和短横线，以字母/数字开头，最长 80 字符。

中文字段为基础文本，`_en` 列提供英文。英文界面优先使用非空的 `_en`，为空时显示基础文本；修改条目时按需要同时更新两列。不把用户文本当国际化 key，不自动翻译用户数据。

加载和复制命令不会执行命令。自定义内容由用户维护，请自行核对；现有 Maco 缓存清理事务不会自动采用 CSV 中的命令。

## commands.csv

表头：

```csv
id,category,title,title_en,scope,scope_en,command,effect,effect_en,caution,caution_en,documentation,directories,directories_en,programs
```

`id`、`category`、`title`、`scope`、`command`、`effect`、`caution`、`directories`、`programs` 必填；英文列和文档链接可以为空。文档链接只允许 HTTP/HTTPS。

分类值：`packages`、`builds`、`tools`、`systemResources`、`containers`、`applications`。表格按分类分组，同一分类保持文件顺序。

示例（仅复制只读检查命令）：

```csv
id,category,title,title_en,scope,scope_en,command,effect,effect_en,caution,caution_en,documentation,directories,directories_en,programs
my-cache,packages,我的缓存检查,My cache inspection,当前用户,Current user,du -sh ~/.cache,检查大小,Inspect size,只读检查,Read-only inspection,,~/.cache,~/.cache,du / Terminal
```

默认模板使用以下程序生成占位符，保存的是模板而非某台电脑的用户名：

- `{{home:Library/Caches/JetBrains}}`：转成当前系统账户主目录下路径，并进行 shell 引号转义。参数必须是相对路径，不能包含 `..`。
- `{{xcode_cleanup}}`：整个单元格使用，按现有 Xcode DerivedData 路径规则生成命令。
- `{{wallpaper_cleanup}}`：整个单元格使用，生成现有固定白名单视频壁纸预览/确认命令。

自定义固定命令可直接填写，不必使用占位符。`{{` 是保留的模板语法，未知占位符报错。

## plans.csv

表头：

```csv
id,category,title,title_en,method,method_en,steps,steps_en,caution,caution_en,actions,documentation,directories,directories_en,programs
```

`id`、`category`、`title`、`method`、`steps`、`caution`、`actions`、`directories`、`programs` 必填。分类值：`files`、`development`、`applications`、`system`。

`actions` 是包含 1–12 个动作的 JSON 数组，按顺序决定主操作和“更多操作”。动作类型如下：

| type | value | 行为 |
| --- | --- | --- |
| `folder` | 主目录相对路径或绝对路径 | 在 Finder 打开目录，不授予持久权限 |
| `application` | 应用 bundle identifier | 打开已安装应用 |
| `storageSettings` | 不填 | 打开系统存储设置 |
| `inspect` | 命令文本 | 仅复制，不执行 |
| `command` | commands.csv 中的 ID | 打开对应清理方法 |
| `migration` | 不填 | 打开磁盘迁移页 |
| `caches` | 不填 | 打开现有缓存清理页 |
| `wallpapers` | 不填 | 打开视频壁纸页 |

单元格的 JSON 值如 `[{"type":"folder","value":"Downloads"}]`；放入 CSV 时写为：

```csv
"[{""type"":""folder"",""value"":""Downloads""}]"
```

动作没有“执行 shell”或“直接删除”类型。`inspect` 接受自定义命令文本但始终只复制；加载 CSV 不自动打开应用或目录。如果删掉了被某方案引用的命令，点击对应操作会提示命令不存在，便于用户修正；不会把合法的自定义 CSV 重置。

## 错误与恢复

语法错误或字段错误会提示文件名、物理行号和列号；字段校验的列号为字段在表头中的位置。无法解码的 UTF-8、缺少/多余表头、列数不符、重复 ID、无效分类/文档链接/动作等均属于格式错误。

1. 先验证随应用提供的默认模板。
2. 将错误文件的原始字节保存到 `Backups/<文件名>.invalid-<时间>-<UUID>.csv`，不覆盖旧备份。
3. 核对原文件在读取期间未改变，再原子写回默认模板。
4. 加载默认条目，弹窗显示错误和备份路径。用户可从备份修复后替换当前 CSV。

若读取失败、文件超出 2 MiB、路径为链接/目录、备份失败或文件在读取期间被其他程序修改，则不覆盖原文件，显示提示；页面已有成功加载的数据继续保留。两份文件独立处理，一份出错不阻止另一份加载。程序只记录初始化、加载、恢复事件和计数，不把自定义命令或 CSV 内容写入日志。

## 受影响目录与程序

两张表都新增三个字段：

- `directories`：受影响目录或作用位置说明，必填。可以列出多个路径、配置覆盖条件或引擎内位置。
- `directories_en`：英文目录说明，可空；英文界面优先显示此列。
- `programs`：程序名称，必填。使用产品名，可同时列出多个受影响程序。

这三个字段仅用于表格、可选择复制的详情及搜索，不作为自动清理路径，不执行其中的文字或命令替换。默认条目全部补齐；目录可能受环境变量、工具版本、当前项目或远程引擎配置影响，按条目给出的检查方式核对。`~` 表示当前账户主目录，`<产品与版本>` 等为位置模式，不表示已扫描命中。

上一版 12 列的 CSV 会自动补列：先在内存中升级并验证，备份原始文件为 `Backups/*.before-columns-*.csv`，核对源文件未变后原子写回。不会用默认整表覆盖用户条目。与默认模板旧字段完全一致的内置行补齐对应元数据；新增或修改过的自定义行保留内容，并填写明确的待维护提示，避免把默认路径套到用户自定义命令上。备份失败则不升级、不覆盖。新版只填部分新增列的表头视为格式错误，按原有格式错误备份/恢复流程处理。

目录参考：[pip 缓存位置](https://pip.pypa.io/en/stable/topics/caching/)、[pnpm 存储配置](https://pnpm.io/settings)、[uv 存储目录](https://docs.astral.sh/uv/reference/storage/)。
