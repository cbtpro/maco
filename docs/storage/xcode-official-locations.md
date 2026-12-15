# 用 Xcode 官方设置分开管理 DerivedData 与 Archives

对于这两个目录，优先考虑 Xcode 自带的位置设置。Maco 的磁盘管理页面提供独立的“Xcode 官方路径设置指南”，只显示操作步骤，不改写用户偏好。

1. 接好外置磁盘，完成当前构建与归档。打开 Xcode → Settings（旧版 Preferences）→ Locations。
2. Derived Data 选择 Custom，通过文件夹按钮选择外置目录，例如 `/Volumes/WD_BLACK/Xcode/DerivedData`。它包含索引、日志和构建中间产物，可以重新生成。设置变更不会自动搬走旧数据：先重新构建，确认新目录产生文件，再清理旧位置 `~/Library/Developer/Xcode/DerivedData`。
3. Archives 单独选择 Custom，例如 `/Volumes/WD_BLACK/Xcode/Archives`。原来的 `~/Library/Developer/Xcode/Archives` 含历史归档，需另行复制并保留日期子目录结构。它不是可随意删除的构建缓存。
4. 在 Window → Organizer 检查旧归档，检查 `.xcarchive` 内的应用及 dSYM，再创建一次新归档确认写入位置。确认内容完整且可用后，才处理旧原件。
5. 回退设置时，在对应菜单选择 Default；设置回退不会自动把外置已有数据搬回。外置盘未连接时应先选择可用路径。显式项目设置、命令行 `-derivedDataPath` 等可能覆盖全局设置，应分别检查。

这些设置仅覆盖 DerivedData 和 Archives；不能据此推断整个 `Library/Developer` 或 `CoreSimulator` 支持相同迁移方式。对已有 Maco 目录链接，先检视迁移记录及真实数据位置，避免把同一份数据误当成两份原件。

来源：[Apple — Manage the locations of project-generated files](https://help.apple.com/xcode/mac/current/en.lproj/deva52afe8a4.html)。官方页面的 Archives 操作段落有菜单名称笔误；实际应操作 Archives 对应的位置菜单。
