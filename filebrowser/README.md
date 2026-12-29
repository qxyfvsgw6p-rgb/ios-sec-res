# WQ 文件浏览器 (WQFileBrowser)

一个把 **worse_query 沙盒逃逸** 封装成可用文件浏览器的 iPadOS 研究 App，支持浏览其它 App / App Group / 系统 daemon 的容器，以及**新建、编辑、复制/粘贴、重命名、删除、导出、分享**这些基本操作。

> 版本 1.2 新增：递归文件索引与全局搜索、容器关键词/名称索引、逐目录搜索、修复 Library/Documents 等目录漏显，以及通过 USB 从 PC 访问/操作文件的调试接口。

> **仅用于你拥有且已授权的设备上的安全研究。** 这个 App 会读写其它 App 与部分系统 daemon 的数据容器；错误修改可能导致 App 或系统异常。请先保留设备备份。

## 它是什么

- 基于公开的 [worse_query](https://github.com/forcequitOS/worse_query) 沙盒逃逸（GPL-3.0）和公开的 `pathleak` 容器路径枚举思路。
- 纯 Objective-C/UIKit，无 Xcode 工程依赖，由 GitHub Actions 的 macOS 机器用 `xcrun --sdk iphoneos clang` 直接编译，并**ad-hoc 签名**。
- 必须以 **iLoader** 或 **AltStore Classic** 安装；它们会在重签时保留 App Group entitlement。**Sideloadly 会丢掉 App Group**，导致所有容器功能不可用。
- 不是越狱、不是 root、不修改系统库或 App 包，也不提供内核读写。

## 需求与前提

- 目标设备：iPadOS 26–27.2.x（worse_query 在 27.3 beta 2 / 27.3 已修复；请在 27.2 窗口使用）。
- 一个会保留 App Group 的签名安装器：iLoader 或 AltStore Classic。
- App Group：`group.com.iosaresearch.wqfilebrowser`
- Bundle ID：`com.iosaresearch.wqfilebrowser`
- 首次打开时根页面底部会显示：
  - `App Group: group.com.iosaresearch.wqfilebrowser`：正常；
  - `App Group: 未检测到`：签名时 App Group 丢失，请用 iLoader/AltStore Classic 重装。

## 功能

### 浏览的根

- **我的文件**：本 App 的 Documents（可见于“文件”App，并作为“导出”目的地）。
- **我的 App Group**：本 App 的 App Group 容器。
- **App 数据容器**：`/private/var/mobile/Containers/Data/Application/<UUID>`，pathleak + container manager 枚举 + 逐容器 extension。
- **App Group 容器**：`/private/var/mobile/Containers/Shared/AppGroup`（直接取得父目录 extension 后列出，并用 container manager 结果补充）。
- **System 数据容器**：`/private/var/containers/Data/System`。
- **System Group 容器**：`/private/var/containers/Shared/SystemGroup`（pathleak + container manager + 逐容器 extension）。
- **内部 daemon 容器**：`/private/var/mobile/Containers/Data/InternalDaemon`。
- **PlugInKit 容器**：`/private/var/mobile/Containers/Data/PluginKitPlugin`。
- **打开路径…**：手动输入已知目录或文件路径，例如一个特定 App 数据容器的完整路径或其 `Library`/`Documents` 子路径。
- **搜索 / 索引**：进入后默认显示所有可达文件/目录的递归索引，可切换到“容器”范围；支持按文件名、完整路径、容器名称、bundle/group ID 及中文关键词过滤。查找结果可直接进入文件详情或所在文件夹。
- **PC 调试接口**：通过 USB 端口转发，用 PC 命令行访问、搜索、读取、写入、复制、移动和删除所有可达文件。详见 [PC_DEBUG.md](PC_DEBUG.md)。

### 搜索与名称索引

- 每个文件浏览器页面都有“搜索当前文件夹”搜索框（按名称/路径过滤）。
- 容器列表和“搜索 / 索引”的“容器”范围支持按 App 名称、bundle ID、group ID、中文别名和关键词搜索。
- 名称解析顺序：用户别名 → LaunchServices（若可用）→ 内置 Apple/常见 App 名称表 → `group.`/`systemgroup.` 前缀剥离后再查 → identifier；仍然未知时才回退到 UUID。
- 容器 identifier 优先从 iOS 27.2+ 的 `com.apple.containermanager.identity` xattr 解析，其次旧 `identifier` xattr，再次 container manager 的 path→identifier 枚举表；不再只依赖在 27.2 上不可读的旧属性。
- 用户别名保存在 `Documents/container-aliases.json`，可通过 PC API `/api/aliases` 批量上传。内置关键词表覆盖常见 Apple App、系统 daemon、System Group（如 MobileGestalt Cache、Configuration Profiles/Supervision）以及常见第三方 App（含中文名）。
- 可在 PC 上运行 `wqfs_client.py sync-names`：它解析 `pymobiledevice3 apps list` 的 `CFBundleDisplayName`、`Container` 与 `GroupContainers`，把 27.2 上 LaunchServices 无法提供的第三方 App/容器名称写入别名表；默认保留内置 Apple 中文名、只补充缺失别名。

### 文件枚举

- 目录枚举改用 `opendir`/`readdir`，不再因为某一条目的 `lstat` 失败而整条丢弃；元数据读不到时仍列出该条目并标记“元数据不可读”，必要时用 `stat` 或尝试 `opendir` 判断它是否为目录。
- App 数据容器、System Group、daemon/PlugInKit 容器的发现同时使用 pathleak 和 container manager 的枚举结果，互为补充；容器内 `Library`、`Documents`、`tmp`、`SystemData`、隐藏文件等均递归枚举。
- 全局搜索的“文件”范围包含所有可达目录与文件（含 `Library`、`Documents`）；会显示总数，并在索引建立过程中提示进度。该索引只读，不修改文件。

### 本机验证（最终构建，2026-12-30，iPadOS 27.2 RC 24B115）

- 通过 iLoader 安装并启动；根页、PC 调试接口、搜索 / 索引界面均正常显示。
- PC 调试接口：`ping`、`containers`（1632）、`files`（479,953，`filesTruncated=false`）、`search`（`NoteStore` 命中 Notes App Group、`微信` 命中微信文件与容器）、`list`（a-Shell 的 `Library` / `Documents` 子项）、`read`（外部容器文件）、`write` / `mkdir` / `copy` / `move` / `delete`（本 App 容器内）、跨容器 `copy`（a-Shell → 本 App）均通过。
- 名称：`sync-names` 从 297 个 App 生成 172 条别名；`WeChat`、`Notes (Group)`、`MobileGestalt Cache (Group)`、`a-Shell` 等标题正确；上传别名后的 `refreshAliases` 2.3 秒完成且不重扫。
- UI：搜索 / 索引（文件范围）列出全部 479,953 项并在输入关键词后过滤；实际搜索“Not”返回了 `com.apple.mobilenotes` 相关路径。

### 性能参考（本机实测，iPadOS 27.2，iLoader 安装）

- 可访问容器 **1632** 个（App 数据 303、App Group 156、System Group 33、System 数据 22、内部 daemon 32、PlugInKit 1083、本 App 3 个），首次容器扫描约 **2 分 20 秒**。主要耗时来自 `fsgetpath` inode 扫描：container manager 在 27.2 上只返回本 App 自己的 3 个容器，不做全量枚举；inode 上界约 3300 万，即使并行扫描仍需约 1 分钟（其余系统组所在卷另需约 50 秒）。
- 全量文件索引 **约 47.9 万项**（测试时 479,953），构建约 **36 秒**；`filesTruncated=false`（未达到 500,000 上限）。
- 别名上传后 `refreshAliases` 原地刷新标题/关键词约 **2.3 秒**，不重扫容器/文件；`/api/list` 单目录约 **10–20 ms**；`/api/ping` 约 2 ms。
- 因此首次打开“搜索 / 索引”、首次 `/api/containers` 或首次 `/api/files` 会较慢（PC 客户端默认超时 600 秒）；索引建好后搜索/容器列表为内存查询。容器/文件数量随设备安装的 App 与系统版本变化。
- PC 调试接口可通过 USB 使用客户端 `--timeout`；首次索引构建时不要离开 App 前台。

### 文件操作

- **查看**：文本文件预览、常见图片预览；其它文件显示类型/大小信息。
- **写入**：新建文件（打开文本编辑器）、新建文件夹、编辑并保存 UTF-8 文本文件。
- **复制**：长按项目 → “复制”，内容会暂存到 App 私有 `.Clipboard`（以支持跨容器粘贴）；到目标文件夹点右上角 `＋` → “粘贴”。
- **导出**：长按或文件详情 → “导出”，复制到“我的文件”/`Exports/`，可从“文件”App 取出。
- **分享**：文本/图片详情页的“分享”，通过系统 Share Sheet 导出（AirDrop、存储到“文件”等）。
- **重命名 / 删除**：长按菜单或文件详情页；删除前有确认。
- 长按菜单：复制、导出到我的文件、重命名、删除。
- 文件夹和文件的读取/写入受目标容器权限与 Data Protection 限制；不是所有文件都可读或可写。

### 不包含

- 不访问 `/var/mobile/Library`、`/etc`、`/var/mobile/Media`、TCC 数据库、App Bundle 或系统库（worse_query 的边界；这些路径不能通过本机制获得 extension）。
- 不包含 hotd0g / 内核解锁 / Media 与 Library 的 Photos FileProvider 路线；因此只覆盖上面列出的容器类别。
- 不修改 App 可执行文件，不提供持久化或提权。

## 构建

工作流：`.github/workflows/build-wqfilebrowser.yml`。

```yaml
runs-on: macos-15-intel
```

> 2026 年底 GitHub 的 arm64 macOS runner（`macos-latest` / `macos-15`）长期排队。Intel runner 上可以交叉编译 arm64 iOS App，且启动稳定。已有 IOSATest 工作流也改用了 `macos-15-intel`。

手动触发或修改 `filebrowser/**` 后推送会自动构建。产物在 Actions 的 artifact：`WQFileBrowser-adhoc-ipa`。

本地等价构建命令见 workflow；关键点是：

```sh
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=17.0 \
  -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" -fobjc-arc -O2 -Wall \
  -framework UIKit -framework Foundation -framework CoreFoundation \
  filebrowser/Source/*.m -o build/Payload/WQFileBrowser.app/WQFileBrowser
cp filebrowser/Info.plist build/Payload/WQFileBrowser.app/
codesign --force --sign - --timestamp=none \
  --entitlements filebrowser/WQFileBrowser.entitlements \
  build/Payload/WQFileBrowser.app
```

构建日志会打印 `codesign -d --entitlements` 的结果；应能看到 `group.com.iosaresearch.wqfilebrowser`。

## 安装

1. 下载 `WQFileBrowser-adhoc-ipa` artifact 并解压得到 `WQFileBrowser-adhoc.ipa`。
2. 用 **iLoader**（不要用 Sideloadly）安装。
3. 打开 App；根页面底部应显示 `App Group: group.com.iosaresearch.wqfilebrowser`。
4. 如果显示未检测到，请用 AltStore Classic 重试，或确认 iLoader 在签名时保留了 App Group。

## 设计备注

- `WQCore.m` 实现 worse_query：在 App Group 的 `Library/Caches` 临时放 symlink，向 container manager 查询 group 的 Caches part，消费得到的 sandbox extension，然后恢复 Caches 目录。所有获取操作串行化。
- 文件浏览器以 `WQSession` 持有一个容器 root 的 extension handle；该 root 下的所有子目录、详情页、编辑器共享它，最后一个引用释放时归还。
- 容器枚举：
  - 父目录可被 extension 覆盖时（AppGroup、System Data），直接列出；同时合并 container manager 按 class 枚举出的路径；
  - 父目录不可覆盖时（App 数据、SystemGroup、InternalDaemon、PluginKit），用 `pathleak` 暴力 inode + `fsgetpath` 找子路径，并合并 container manager 枚举结果，再逐个获取 extension；以 App 临时目录里的新文件 inode 作为 pathleak 上界（Regitela 同款思路）。
  - container manager 枚举遍历 class 0–14（`container_query_iterate_results_sync`），既补充容器路径，也建立 path→identifier 映射；这个映射与 `com.apple.containermanager.identity`（iOS 27.2+）/旧 `identifier` xattr 一起用于显示名称，不再只依赖在 27.2 上不可读的旧属性。
- 名称解析：用户别名 → LaunchServices（若可用）→ 内置 Apple/常见 App 名称表（含中文关键词）→ group/systemgroup 前缀剥离与父 identifier 回退 → identifier；仍未知才回退 UUID。实际安装了 iLoader 时 App Group 可能带 Team ID 后缀（例如 `group.com.iosaresearch.wqfilebrowser.<TeamID>`）；App 从签名 entitlement 动态读取实际可用的组，而不是硬编码。
- 目录枚举与索引：`WQListDirectory` 用 `opendir`/`readdir`，`lstat` 失败时尝试 `stat`/`opendir` 并按“元数据不可读”列出，不再跳过该条目；`WQIndex` 递归遍历所有容器（含 `Library`、`Documents`、隐藏文件），全局搜索和 PC API 共用同一索引。索引默认最多 500,000 项；达到上限时优先保留 App 数据/App Group/系统容器，PlugInKit 扩展容器可能部分未纳入，并在界面/`filesTruncated` 中提示。
- 容器枚举与扫描性能：container manager 一次枚举出 1600+ 个容器（含 PluginKit）时直接采用其结果与 identifier，不再先做耗时数分钟的 inode pathleak；只有 MCM 仅返回极少结果时才回退 pathleak。容器列表本身也不再为每个容器先获取 extension，真正打开/遍历时再取。
- 复制采用“暂存”语义：复制时把内容放进 `Documents/.Clipboard`，粘贴时再复制到目标容器，这样离开源容器、释放其 extension 后仍可粘贴。
- App Group 的 `Library/Caches` 由 worse_query 临时占用并重建为空目录；这是公开 PoC 的行为。本 App 不使用该 Caches 保存用户数据。
- PC 调试接口只监听 `127.0.0.1:8787`，PC 通过 `pymobiledevice3 usbmux forward` 走 USB 访问；所有 `/api/*` 路由都要求随机 Token。测试/调试结束可在页面关闭；App 进入后台会挂起连接。客户端为 `scripts/device/wqfs_client.py`，详见 [PC_DEBUG.md](PC_DEBUG.md)。

## 许可与致谢

- `WQCore.m` / `pathleak` 逻辑派生自 **worse_query** 和 **pathleak**，Copyright (C) 2026 Taj C (forcequit)，GPL-3.0。
- 容器枚举、App Group entitlement 读取和文件浏览器设计参考了 **Regitela**（ichitaso，GPL-3.0）；本 App 是独立的最小实现，未包含 Regitela 的 tweak/hotd0g/内核解锁代码。
- 本 App 以 **GPL-3.0** 发布；完整许可证见同目录 `LICENSE`。
- 另有成熟的同类工具可作为对照：Regitela（GPL-3.0）和 WQ Files。本项目保留自定义最小实现以便审计和按需扩展。
