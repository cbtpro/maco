# macOS 4K 视频壁纸清理

入口：系统清理 → 视频壁纸。表格显示下载目录、视频数量、逻辑容量、权限要求和扫描状态，支持刷新、在 Finder 中显示及复制清理命令。系统清理 → 清理命令 → 系统资源也提供合并清理命令。

## 扫描范围

使用签名辅助进程在后台只读扫描以下固定目录，不接收任意路径或执行命令：

- `/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS`
- `/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR`
- `/Library/Application Support/com.apple.idleassetsd/Customer/4KHDR`
- `~/Library/Application Support/com.apple.wallpaper/aerials/videos`

用户主目录来自当前系统账户，避免使用沙盒容器目录。仅统计目录第一层普通 `.mov`、`.mp4` 文件，不跟随符号链接，不读取视频内容；保留清单、缩略图、设置、未完成下载和子目录，不包含 2K 缓存。目录不存在与访问失败分别显示，无法读取时不声称已完成全部统计。扫描最多检查每个目录的 10,000 个条目，超限提示未完整读取。

目录兼容性参考开源项目 [WallGet](https://github.com/mikeswanson/WallGet)，并非 Apple 提供的官方清理接口。不同 macOS 版本可能使用不同位置，未知位置不会自动纳入删除范围。

## 清理流程

1. 先切换为静态壁纸和非航拍屏保，避免系统再次下载视频。
2. 在所选目录行复制命令，或从命令表复制所有已知目录的合并命令。
3. 在终端执行；命令先列出匹配的视频文件。
4. 核对范围并输入 `DELETE` 后才删除；其他输入或输入结束均停止。
5. 系统下载目录使用 `sudo`，管理员授权在终端完成；用户目录不使用 `sudo`。
6. 回到页面刷新容量。

复制不会执行命令。Maco 不自动提权、不修改壁纸或屏保设置。删除的视频无法通过 Maco 恢复，之后可由系统重新下载；保留视频所在目录和非视频内容。页面记录扫描结果与命令复制事件，终端中的手动执行结果不作为 Maco 已完成清理来记录。
