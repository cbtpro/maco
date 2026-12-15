# 浏览器本地存储导入

入口是 OpenAI 登录窗口中的「导入浏览器登录」。先展示资料表格和浏览器运行状态，用户明确选择并点击导入后才读取站点值。只导入 `https://platform.openai.com` 的 localStorage，不读取密码库、Cookie、浏览器钥匙串或其他站点的键值结果。Safari、Firefox 和自定义用户资料根目录暂不支持，可继续使用 Maco 内的官方网页登录。

## 读取边界

`BrowserProfileDiscovery` 只检查六种 Chromium 浏览器的常见目录、Default／Profile N 子目录及 CURRENT 是否存在，不扫描令牌。XPC 请求只接受目录列表中重新解析出的资料 ID，不接受任意路径。所选浏览器须正常退出；导入时再次检查运行状态和 LevelDB LOCK 的持有者。

`BrowserStorageReader` 是独立原生工具，静态链接固定版本 Google LevelDB 1.23 和 Snappy 1.2.2。仅以只读方式打开浏览器数据库文件，将所需 LevelDB 文件装入 `NewMemEnv`，在内存中进行标准日志恢复和当前记录迭代。没有磁盘数据库副本、repair、salvage 或文件正则搜密钥；恢复可读取共享数据库的文件，但只有 OpenAI Platform 前缀下的当前有效键值会被解码和返回。删除标记和新旧覆盖由数据库库处理，避免导入已删除或被替换的会话。

Chromium 字符串的格式 0 是 UTF-16LE、格式 1 是 Latin-1，依据[Chromium 实现](https://chromium.googlesource.com/chromium/src/+/efe67d72929f8bc621bc62306dd73c8f4fff1add/content/browser/dom_storage/local_storage_context_mojo.cc)。不将 Latin-1 误当 UTF-8。文件大小、数量、返回项数和总量均有上限；独立进程设 CPU 限制，helper 监测 10 秒期限和 256 MiB 内存占用。读取前后比较目录文件状态，变化、锁定、校验错误和未知格式均失败，不回收旧记录猜测登录。

## 导入与验证

读取结果只经签名校验的主程序 XPC 返回内存，不写入日志或导出 JSON 文件。登录后台服务没有导入接口权限。网页注入脚本仅在 OpenAI Platform 主框架执行，替换 Maco 该站点的 localStorage，失败时恢复原值；其他站点和源浏览器不变。一次性标记与 native 确认移除脚本，防止刷新时把官网更新的登录覆盖为旧值。关闭窗口后不再接受迟到的导入结果。

导入成功不等同于账号连接成功。官网可能仍需要 Cookie、验证码或重新登录；只有成功余额请求经现有 helper 再次验证后才更新查询凭据、关闭窗口和供自动化任务使用。原有 helper 凭据在验证失败时保留。导入数据按用户选择保存在 Maco 自有 WebKit 存储，后台余额会话保存在钥匙串。

## 重建工具与测试

运行 `scripts/build-browser-storage-reader.sh [缓存目录]`，需要 CMake、Xcode 命令行工具及联网下载官方源码。脚本校验固定 SHA-256，默认生成 arm64／x86_64 通用二进制，运行时没有 Homebrew 依赖。源码、构建脚本及离线测试数据生成器位于 `Tools/BrowserStorageReader`，fixture 生成器不随应用分发。

`MacoAIUsageHelper/Resources` 包含读取器和两项 BSD 许可；Xcode 在嵌入主程序及登录服务前签名读取器。测试使用纯合成的 LevelDB 文件，覆盖 Snappy、日志覆盖、删除标记、其他来源排除、Latin-1、UTF-16、源文件不变，以及脚本失败恢复和防重复导入；不使用真实浏览器凭据。
