# 项目策略的分享与升级

磁盘管理 → 数据迁移 → **项目策略…** 可启用/停用识别项目、导出 JSON、导入并检视变更、恢复上一份配置。修改策略只影响后续识别，不修改文件、权限或已保存的迁移事务。

## 文件结构

```json
{
  "schemaVersion": 2,
  "catalogRevision": 20261209,
  "builtinOverrides": {
    "developerData": true,
    "userCache": true
  },
  "customProjects": [
    {
      "id": "F1ECF871-D4C9-4CC4-8BB2-D3A4076C13C5",
      "name": "本地模型",
      "path": "~/.local/share/models",
      "enabled": true
    }
  ]
}
```

- `schemaVersion` 是文件格式版本，当前为 2；`catalogRevision` 是内置策略目录版本，两者独立升级。
- `builtinOverrides` 使用稳定适配器标识控制识别。导出包含当前版本所有内置适配器的有效开关，导入时校验标识是否受支持。内置适配器包含精确路径校验、签名要求、占用检查、链接规则等，不能通过策略文件上传命令或放宽安全边界。
- `customProjects` 的 `id` 为稳定 UUID。修改项目名称或目录时保留 ID，新增项目时使用新 UUID；`path` 支持 `~/` 和绝对路径。不支持执行 shell 表达式或环境变量脚本。
- `enabled` 控制自定义项目是否出现；容量、状态由运行时检测，不需要填写。
- 编辑自动识别项目形成的覆盖还包含 `replacesID`，格式为 `适配器标识:来源路径`，例如 `developerData:~/Library/Developer`。建议通过项目列表编辑产生，避免手写错误。普通自定义项目不需要该字段。

内置目录策略的常用标识：

| 标识 | 默认项目 |
| --- | --- |
| `developerData` | `~/Library/Developer` |
| `androidData` | `~/Library/Android` |
| `androidUserData` | `~/.android` |
| `vscodeData` | `~/.vscode` |
| `userCache` | `~/.cache` |
| `harmonySDK` | Huawei 开发数据和独立 OpenHarmony SDK |
| `nvmVersions` | nvm 版本、脚本和下载缓存所在的根目录 |
| `npmCache` | npm 缓存 |
| `dockerDesktop` | Docker 磁盘映像 |

旧子目录适配器仍保留，用于独立自定义位置及历史兼容。停用父目录会同时隐藏其中的自动子项目，避免停用后又显示旧子行；不影响独立位置的项目或历史恢复。

## 导入与分享

导出将当前账户主目录转换成 `~/`，换一台 Mac 导入时映射到该 Mac 的主目录。主目录外的绝对路径保持不变，分享前应检视其是否适用于接收者。文件不含系统授权书签、迁移记录、备份内容、令牌或终端配置。

导入先完整校验，再显示拟修改的开关和项目。确认后按标识合并：相同 ID 更新，新的 ID 加入，文件中未提及的本地自定义项目保留；同目录重复配置、重复 ID、未知适配器、越界路径、错误字段和超过 4 MB 的文件会被拒绝，已有配置不变。预览后如果本地配置已变化，需要重新导入，不能用旧预览覆盖新配置。

导入不授予任何目录权限，不启动迁移。已有的本机根目录授权可复用；新目录没有授权时仍列为不可用，可在项目列表修改目录并完成本机授权。自定义目录使用现有通用迁移规则，已配置的 nvm 根目录保留其专属链接规则。

## 升级与恢复

软件初次加载会将旧 `migration_custom_items_v1` 配置自动迁入新版策略，保留 UUID、名称、路径和覆盖关系。本机原书签继续单独保存，不进入可分享策略。旧默认子项目的覆盖标识会迁到对应父项目，例如 Xcode → Developer、AVD → `.android`；用户实际填写的自定义来源不会被改写。

兼容 schema 1 文件：它使用可选 `builtinOverrides` 和 `customItems` 数组，数组字段为 `id`、`name`、`sourcePath`、可选 `replacesID`。读取后升级到 schema 2，旧开关及覆盖关系会映射到新版父项目。高于当前支持的 schema 不会被覆盖，界面提示升级软件。内置目录版本更新时，新增项目使用当前默认规则，已有用户开关和自定义内容保留。进行中的事务仍使用原请求和日志，不按新策略重写。

每次实际变更前保存上一份完整策略；**恢复上次配置** 只恢复配置，不回滚磁盘文件。原始旧配置也保留在本机。损坏配置会给出错误，不静默清空。策略初始化、导入、导出及恢复写入操作日志。配置持久化位于应用偏好域的 `migration_project_policy_v2`，上一份为 `migration_project_policy_previous`。

架构：`MigrationProjectPolicy` 定义可分享数据；`MigrationProjectPolicyStore` 负责校验、版本转换、合并和备份；`MigrationCustomItemStore` 将本机授权与可分享配置组合为候选项目；`MigrationProjectPolicyViewModel` 处理文件交互和检视状态，SwiftUI 视图负责展示。签名辅助进程继续使用原适配器白名单，策略文件不进入后台命令执行层。
