# WQ 文件浏览器 (WQFileBrowser)

一个把 **worse_query 沙盒逃逸** 封装成可用文件浏览器的 iPadOS 研究 App，支持浏览其它 App / App Group / 系统 daemon 的容器，以及**新建、编辑、复制/粘贴、重命名、删除、导出、分享**这些基本操作。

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
- **App 数据容器**：`/private/var/mobile/Containers/Data/Application/<UUID>`，用 pathleak 枚举 + 逐容器 extension。
- **App Group 容器**：`/private/var/mobile/Containers/Shared/AppGroup`（直接取得父目录 extension 后列出）。
- **System 数据容器**：`/private/var/containers/Data/System`。
- **System Group 容器**：`/private/var/containers/Shared/SystemGroup`（pathleak + 逐容器 extension）。
- **内部 daemon 容器**：`/private/var/mobile/Containers/Data/InternalDaemon`。
- **PlugInKit 容器**：`/private/var/mobile/Containers/Data/PluginKitPlugin`。
- **打开路径…**：手动输入已知目录，例如一个特定 App 数据容器的完整路径。

容器列表会尝试通过 `com.apple.containermanager.identifier` xattr 显示 bundle/group identifier，并通过 LaunchServices 映射成 App 名称；失败时退化为 UUID / identifier。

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
  - 父目录可被 extension 覆盖时（AppGroup、System Data），直接列出；
  - 父目录不可覆盖时（App 数据、SystemGroup、InternalDaemon、PluginKit），用 `pathleak` 暴力 inode + `fsgetpath` 找子路径，再逐个获取 extension；以 App 临时目录里的新文件 inode 作为枚举上界（Regitela 同款思路）。
- 复制采用“暂存”语义：复制时把内容放进 `Documents/.Clipboard`，粘贴时再复制到目标容器，这样离开源容器、释放其 extension 后仍可粘贴。
- App Group 的 `Library/Caches` 由 worse_query 临时占用并重建为空目录；这是公开 PoC 的行为。本 App 不使用该 Caches 保存用户数据。

## 许可与致谢

- `WQCore.m` / `pathleak` 逻辑派生自 **worse_query** 和 **pathleak**，Copyright (C) 2026 Taj C (forcequit)，GPL-3.0。
- 容器枚举、App Group entitlement 读取和文件浏览器设计参考了 **Regitela**（ichitaso，GPL-3.0）；本 App 是独立的最小实现，未包含 Regitela 的 tweak/hotd0g/内核解锁代码。
- 本 App 以 **GPL-3.0** 发布；完整许可证见同目录 `LICENSE`。
- 另有成熟的同类工具可作为对照：Regitela（GPL-3.0）和 WQ Files。本项目保留自定义最小实现以便审计和按需扩展。
