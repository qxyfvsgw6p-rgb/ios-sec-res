# PC 调试接口（WQFileBrowser）

WQFileBrowser 内置一个**只监听本机回环地址 `127.0.0.1:8787`** 的 HTTP/1.1 JSON 调试服务，配合 PC 上的 `pymobiledevice3 usbmux forward`，可以通过 **USB 数据线**从 PC 查看、搜索、读写、复制、移动、重命名、删除 iPad 上可访问的容器文件，并管理容器别名和搜索索引。

> 仅用于你拥有且已获授权的设备上的安全研究。接口可以直接递归删除/覆盖容器内文件；错误使用可能导致 App 或系统异常。请先备份。  
> 该能力依赖 worse_query 沙盒逃逸，目标设备应为 iPadOS 26–27.2.x（27.3 已修复）；安装需保留 App Group（iLoader / AltStore Classic），详见 [`README.md`](README.md)。

## 1. 界面：开启 / 停止 / Token

App 根页面的“工具”区域有 **PC 调试接口** 入口（`PCDebugViewController`）。App 启动时 `AppDelegate` 会自动调用 `[[WQDebugServer shared] startIfNeeded]` 尝试开始监听；也可以在该页面用开关手动停止/启动。

页面显示：

- 服务状态（运行中 / 已停止）和实际绑定地址 `127.0.0.1:8787`；
- **访问 Token**：随机生成的 48 位十六进制字符串，可选中复制，也可点“复制 Token”；
- “重置 Token”：立即生成新 Token 并持久化，旧 Token 马上失效（服务继续运行）；
- “重建搜索索引”：调用 `[[WQIndex shared] invalidate]` 清空容器/文件索引缓存（下次搜索或 `/api/files` 时重新扫描）；
- USB 转发命令与客户端示例命令，各带复制按钮。

Token 的持久化与安全：

- 随机生成（`arc4random_buf`，24 字节 → 48 hex），保存在本机 `NSUserDefaults` 的 `WQDebugServerToken` 键；**不硬编码、不写入日志**。
- **卸载/重装不一定会重置 Token**：只要 `NSUserDefaults`（App 数据）还在，Token 就保持不变；只有清除 App 数据/UserDefaults 后（例如删除 App 后全新安装）才会重新生成。
- 如果 PC 端报 401，请在页面重新复制 Token，或点“重置 Token”后用新 Token 更新客户端/环境变量。

**连接期间 App 必须保持前台**。iOS 进入后台/锁屏后会挂起 App，连接会断开；回到前台后若服务仍在运行可重新连接，若已被停止请在页面重新打开开关。

## 2. USB 端口转发（PC 侧）

前提：iPad 已用 **USB 数据线**连接 PC 并“信任此电脑”；本 App 在前台；在项目根目录（如 `E:\ipad jallbreak`）使用项目 venv。

手动启动转发（PowerShell）：

```powershell
.\.venv\Scripts\python.exe -m pymobiledevice3 usbmux forward 8787 8787
```

多设备时加 `--udid <UDID>`。转发进程保持运行，按 `Ctrl+C` 结束。**只走 USB，不需要局域网，也不需要“本地网络”权限**；服务只绑定 127.0.0.1，不会监听 Wi-Fi/局域网。

也可以不手动转发，直接给客户端加 `--usb`：本地 8787 未打开时客户端会自动启动

```text
<当前 Python> -m pymobiledevice3 usbmux forward 8787 8787 [--udid UDID]
```

（输出被抑制，等待端口打开；客户端退出时自动结束转发进程）。如果本地 8787 已被占用，`--usb` 会复用现有连接、不重复启动转发。  
注意：客户端的 `--port` 同时作为本地转发端口和设备端口，App 侧固定监听 8787，因此请保持 `8787 8787`，并先释放占用 PC 本地 8787 的其他程序。

## 3. 客户端 `scripts/device/wqfs_client.py`

> 本地主副本在项目根目录 `E:\ipad jallbreak\scripts\device\wqfs_client.py`；为便于复制/存档，仓库内也保留一份 `testapp/scripts/device/wqfs_client.py`（内容相同，示例路径按项目根目录书写）。

- 仅用 Python 3 标准库；默认 `--host 127.0.0.1 --port 8787`。
- Token 用 `--token <TOKEN>` 或环境变量 `WQFS_TOKEN`；未提供会直接报错。
- 全局选项（`--token`、`--usb`、`--udid`、`--json`、`--timeout`、`--host`、`--port`）可写在子命令前或后。
- 默认输出便于人阅读；`--json` 输出完整 JSON（出错时 JSON 写 stderr），适合脚本。
- 默认 HTTP 超时 600 秒（索引构建/大文件复制可能较慢）；`--timeout 0` 表示不限。
- 连接失败会提示：检查 USB/前台/开关，以及手动转发命令或加 `--usb`。

PowerShell 里先设置 Token（可选，避免每条命令都写 `--token`）：

```powershell
$env:WQFS_TOKEN = "<TOKEN>"
$py = ".\.venv\Scripts\python.exe"
```

下面的示例默认使用 `--usb`；如果已手动转发，去掉 `--usb` 即可。把 `<TOKEN>` 换成界面上的真实 Token。

### 3.1 所有命令示例

```powershell
# 连通性/版本/端口/索引摘要
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> ping

# 列出可访问容器（标题、类型、标识、路径）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> containers

# 搜索：名称/路径/别名/关键词；--content 额外扫描小文本内容
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> search 微信
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> search 配置 --content --scope all --limit 200
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> search "" --scope containers

# 列目录
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> list /private/var/mobile/Containers/Data/Application/<UUID>/Documents

# 读文件：--out 保存到本地（推荐；原子替换，二进制安全）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> read /private/var/mobile/Containers/Data/Application/<UUID>/Documents/db.sqlite --out .\db.sqlite
# 不带 --out 时原始字节写 stdout（二进制安全）。注意 PowerShell 5.1 的 > 会按文本转码，
# 二进制请用 --out；确需重定向可用 PowerShell 7 或 cmd /c 的 >。
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> read /private/var/mobile/Containers/Data/Application/<UUID>/Documents/a.txt --out .\a.txt

# 写文件（覆盖已有文件；不创建缺失的父目录）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> write /private/var/mobile/Containers/Data/Application/<UUID>/Documents/note.txt --content "hello"
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> write /private/var/mobile/Containers/Data/Application/<UUID>/Documents/blob.bin --file .\blob.bin
# --stdin 读取标准输入的原始字节；中文/二进制建议用 --file，避免 PowerShell 管道转码
cmd /c "type .\note.txt | .\.venv\Scripts\python.exe scripts\device\wqfs_client.py --token <TOKEN> write /private/var/mobile/Containers/Data/Application/<UUID>/Documents/note2.txt --stdin"

# 新建目录（父目录必须存在）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> mkdir /private/var/mobile/Containers/Data/Application/<UUID>/Documents/newdir

# 递归删除（拒绝删除容器根，例如整个 App 数据容器/App Group 根）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> delete /private/var/mobile/Containers/Data/Application/<UUID>/Documents/newdir

# 同目录重命名（NEWNAME 不能含 /，不能是 . 或 ..）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> rename /private/var/mobile/Containers/Data/Application/<UUID>/Documents/note.txt note-renamed.txt

# 复制/移动：目标写“完整目标路径”，且必须尚不存在；支持目录递归和跨容器
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> copy /private/var/mobile/Containers/Data/Application/<UUID>/Documents/note.txt /private/var/mobile/Containers/Data/Application/<UUID2>/Documents/note-copy.txt
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> move /private/var/mobile/Containers/Data/Application/<UUID>/Documents/note-copy.txt /private/var/mobile/Containers/Shared/AppGroup/<GID>/note-moved.txt

# 别名：查看 / 合并设置 / 删除（空值）/ 整体替换
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> aliases
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> aliases --set "com.example.app=示例 App" --set "/private/var/mobile/Containers/Data/Application/<UUID>=示例容器"
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> aliases --set "com.example.app="
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> aliases --replace --set "com.example.app=示例 App"

# 调试日志（默认最后 200 行；0 表示全部，最多 5000 行）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> logs
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> logs --tail 300

# 分页查看索引中的全部文件（limit 默认 1000；0 表示不限）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> files --limit 500 --offset 0

# 查看索引摘要；--rebuild 清空并重建
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> index
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> index --rebuild

# 可选：从 pymobiledevice3 apps list 导入 App/容器别名（第三方 App 在 27.2 上可能没有 LaunchServices 名称）
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> sync-names
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> sync-names --app-type User --dry-run
& $py scripts\device\wqfs_client.py --usb --token <TOKEN> sync-names --overwrite
```

说明：

- 所有 `path` / `source` / `destination` 都是**设备上的绝对路径**；服务端会先做词法规范化（`WQCanonicalPath`），再要求路径落在已知容器根内（本 App 沙盒/App Group、App 数据容器、App Group 容器、System 数据容器、System Group 容器、内部 daemon、PlugInKit），否则返回 403。路径可包含空格/中文（客户端会 URL 编码）。
- 读写上限 **128 MiB**（请求体与读取文件）；超过返回 413。`write` 优先原子写入，目录不允许原子替换时回退为直接写入。
- `write` / `mkdir` **不会创建缺失的父目录**（父目录不存在返回 404）。`copy` / `move` 的目标父目录必须存在，目标本身必须不存在（否则 409）；目录会递归处理；不允许把目标放进源目录内部。
- `move` 在同一容器内用原子重命名；跨容器（含本 App 数据容器 ↔ App Group 等不同边界）时先复制、再删除源；若复制成功但删源失败会明确报错并保留副本。
- `delete` / `rename` / `move` 拒绝操作真正的容器根（外部容器根、本 App 数据容器根、App Group 根）；`delete` 是递归删除且不可撤销。`copy` 允许以容器根为源（可用于备份）。
- 别名键可以是 identifier（bundle/group id）或容器完整路径；值会覆盖/补充显示名。`--set KEY=` 传空值表示删除该键；不带 `--replace` 为合并。别名修改后服务端会调用 `refreshAliases` 原地刷新已缓存的标题/关键词，不重新扫描容器与文件。
- `sync-names` 运行 `python -m pymobiledevice3 apps list --type Any`（或 `--app-type` 指定 User/System/Hidden），自动清理 ANSI 颜色和 `\xHH` 之类非 JSON 转义后解析；把 App 的 `CFBundleIdentifier`、`Container` 路径、`GroupContainers` 的 group id/路径映射为显示名。默认**只补充缺失别名**（不覆盖已有别名），并跳过 `com.apple.*` / `group.com.apple.*` 以保留内置中文名称；用 `--overwrite` 覆盖、`--include-apple` 包含 Apple 项、`--dry-run` 只预览。需要 USB 连接与 Token。
- `read` 只接受普通文件（目录/设备/FIFO 返回 400）；超过 128 MiB 返回 413。`list` 排序为目录在前、名称不区分大小写；`modificationDate` 为 UTC ISO8601（毫秒），同时提供 `modificationDateUnix`。
- `search` 的 `q` 为空可匹配全部；`--content` 只扫描索引允许的小文本文件（单文件约 1 MiB 内）；`limit` 仅限制文件结果（容器不限制），`--limit 0` 表示不限。`scope=containers` 不会构建文件索引；`scope=files` 不返回容器。
- 如果直接看 JSON：`--json`（例如 `... --json search 微信`）。出错时退出码非 0，错误信息在 stderr（`--json` 时为 JSON 对象）。

### 3.2 curl / 浏览器之外的手工调用

服务端还接受 `Authorization: Bearer <TOKEN>`，以及仅便于 curl 的 `?token=<TOKEN>`。客户端优先用 `X-WQ-Token` 请求头，不会把 Token 放进 URL。

```powershell
curl.exe -s -H "X-WQ-Token: $env:WQFS_TOKEN" http://127.0.0.1:8787/api/ping
curl.exe -s -H "X-WQ-Token: $env:WQFS_TOKEN" "http://127.0.0.1:8787/api/list?path=%2Fprivate%2Fvar%2Fmobile%2FContainers%2FData%2FApplication%2F<UUID>%2FDocuments"
curl.exe -s -H "X-WQ-Token: $env:WQFS_TOKEN" "http://127.0.0.1:8787/api/read?path=/private/.../a.txt" --output a.txt
```

## 4. HTTP API 参考

- 基地址：`http://127.0.0.1:8787`；仅 IPv4 回环。HTTP/1.1，每个连接只处理一个请求（响应带 `Connection: close`）。
- 认证：所有 `/api/*` 路由都需要 Token（`X-WQ-Token: <token>`，或 `Authorization: Bearer <token>`，或 `?token=<token>`）；缺失/错误返回 **401** JSON。未知路由用合法 Token 访问返回 **404**；方法不对返回 **405**（带 `Allow` 响应头）。未授权请求不暴露路由是否存在。
- 请求体：`POST` 用 `Content-Length` 指定长度（不支持 chunked）；`Content-Length > 128 MiB` 返回 413；请求头超过 64 KiB 返回 431。读写上限 128 MiB。
- 响应：JSON 为 `application/json; charset=utf-8`；`/api/read` 成功时为 `application/octet-stream` 原始字节，带 `Content-Disposition: attachment; filename=...` 和 `Content-Length`。错误统一为 `{"ok":false,"error":"..."}`。
- 通用错误码：`400` 参数/编码/枚举非法、路径非绝对；`401` Token 缺失或错误；`403` 路径不在已知容器根内、无法获取 sandbox extension、拒绝操作容器根、权限不足；`404` 文件/目录/父目录不存在或路由不存在；`405` 方法不允许；`408` 读取请求超时；`409` 目标已存在/类型冲突；`413` 超过 128 MiB；`431` 请求头过大；`500` 内部/IO 错误；`507` 空间不足。

| 方法 | 路由 | 参数 / 请求体 | 成功响应（除注明外均为 JSON） | 说明 |
| --- | --- | --- | --- | --- |
| GET | `/api/ping` | 无 | `{ok, app:"WQFileBrowser", version, authenticated:true, port, index:{containers, files, containersBuilt, filesBuilt, filesTruncated}}` | 不触发索引构建；`containers/files` 为已构建项数；`filesTruncated` 表示达到 500,000 项上限 |
| GET | `/api/containers` | 无 | `{ok, containers:[{path, kind, identifier, title, keywords}], count}` | 使用 `WQIndex`，首次会扫描容器 |
| GET | `/api/list` | `path` | `{ok, path, count, entries:[{name, path, isDirectory, isSymlink, isUnknown, size, modificationDate, modificationDateUnix}]}` | 目录项；`modificationDate` 为 UTC ISO8601，无元数据时为 `null` |
| GET | `/api/read` | `path` | **原始字节**（`application/octet-stream`、`Content-Disposition`、`Content-Length`） | 仅普通文件；目录返回 400 JSON；文件 >128 MiB 返回 413 JSON |
| POST | `/api/write` | `path`；请求体为原始字节 | `{ok, path, bytes}` | 覆盖/新建文件；不创建父目录；优先原子写，必要时回退直接写；目标为目录返回 409 |
| POST | `/api/mkdir` | `path`；空请求体 | `{ok, path}` | `withIntermediateDirectories:NO`；父目录缺失 404；已存在 409 |
| POST | `/api/delete` | `path`；空请求体 | `{ok, path}` | 递归删除；拒绝删除容器根（403） |
| POST | `/api/rename` | `path`、`newName`；空请求体 | `{ok, path:<新路径>, from:<旧路径>}` | 同目录改名；`newName` 不能含 `/`、不能为 `.`/`..`、最长 255 UTF-8 字节；目标存在 409；拒绝容器根 |
| POST | `/api/copy` | `source`、`destination`；空请求体 | `{ok, source, destination}` | `destination` 是完整目标路径且必须不存在；父目录必须存在；递归复制；支持跨容器；目标不能在源目录内；允许源为容器根 |
| POST | `/api/move` | `source`、`destination`；空请求体 | `{ok, source, destination}` | 同上；同容器用重命名，跨容器=复制后删除源；拒绝移动容器根 |
| GET | `/api/search` | `q`（可为空=全部）、`scope=all\|containers\|files`（默认 all）、`content=0\|1`（默认 0）、`limit`（默认 1000，0=不限） | `{ok, query, scope, content, limit, containers:[...], files:[...]}` | 容器项同 `/api/containers`；文件项同 `/api/files` 的条目；`scope=containers` 不构建文件索引；`content=1` 扫描小文本 |
| GET | `/api/files` | `limit`（默认 1000，0=不限）、`offset`（默认 0） | `{ok, total, offset, limit, count, files:[...]}` | 分页查看 `WQIndex` 全部文件；首次会构建索引 |
| GET | `/api/aliases` | 无 | `{ok, aliases:{key:value}, count}` | 读取 `Documents/container-aliases.json` |
| POST | `/api/aliases` | JSON `{"aliases":{"key":"value",...},"replace":false}` | `{ok, aliases:{...}, count, replace}` | 默认合并；`replace:true` 整体替换；空值删除键；成功后调用 `refreshAliases` 原地刷新标题/关键词（不重扫容器/文件） |
| GET | `/api/logs` | `tail`（默认 200；0=全部，最多 5000） | `{ok, path, tail, count, lines:[...]}` | 读取 `Documents/wqfs-debug.log` 非空行 |
| GET | `/api/index` | `rebuild=1`（可选） | `{ok, rebuild, containers, files, containersBuilt, filesBuilt, index:{...}}` | 不带 `rebuild` 只报告状态不构建；`rebuild=1` 清空并构建容器+文件索引 |
| 任意未知 | 其他路径 | — | `{ok:false, error}`，404 | 需先通过 Token 认证 |

`/api/index` 与 `/api/ping` 的 `index` 摘要字段：`containers`（已建好的容器数）、`files`（已建好的文件数）、`containersBuilt`、`filesBuilt`、`filesTruncated`。`/api/ping` 不会触发构建；`/api/files`、`/api/search`（按 scope）、`/api/index?rebuild=1` 会按需构建。文件索引上限 500,000 项，按 App 数据 → App Group → 系统容器 → PlugInKit 的顺序优先；达到上限时 `filesTruncated` 为 true。

示例：设置别名（PowerShell；比手写 curl JSON 更稳妥）

```powershell
$body = @{ aliases = @{ "com.example.app" = "示例 App"; "/private/var/mobile/Containers/Data/Application/<UUID>" = "示例容器" }; replace = $false } | ConvertTo-Json -Depth 4
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:8787/api/aliases -Headers @{ "X-WQ-Token" = $env:WQFS_TOKEN } -ContentType "application/json; charset=utf-8" -Body ([Text.Encoding]::UTF8.GetBytes($body))
```

也可以直接用客户端：`aliases --set "com.example.app=示例 App" --set "/private/var/mobile/Containers/Data/Application/<UUID>=示例容器"`。

## 5. 安全与调试注意

- **只监听 127.0.0.1**，不监听局域网；PC 只能通过 USB 的 `usbmux forward` 访问。因为不是局域网 socket，不需要“本地网络”权限，也不需要改 Info.plist/entitlements。
- **Token 是唯一认证**：任何拿到 Token 且能访问该端口的进程都可以读写已解锁的容器。不要把 Token 贴在公开日志/截图/聊天中；`?token=` 仅供临时 curl，推荐 `X-WQ-Token` 头。
- **仅用于调试**：调试结束后在“PC 调试接口”页面关闭开关；不需要时不要长期开启。App 进入后台/锁屏会挂起并断开连接。
- 服务端请求串行处理（同一时间一个请求）；`search --content`、`/api/files`、`/api/index?rebuild=1` 在大设备上可能耗时数十秒到数分钟，期间其他请求会等待。首次索引构建请用 `--timeout` 放宽客户端超时。本机实测（1632 容器 / 479,929 文件）：首次 `/api/containers` 约 2 分 20 秒（受 27.2 上 fsgetpath 全量 inode 扫描限制），首次 `/api/files` 约 36 秒；别名上传后的 `refreshAliases` 约 2 秒不重扫；`/api/list` 约 10–20 ms。首次构建请保持 App 前台并耐心等待。
- 409/403 常见原因：目标已存在、父目录不存在、路径不在已知容器根、worse_query 获取 extension 失败（App Group 丢失、系统已修复、目标容器不可达）。403 详情会带 `WQAcquireAccess`/`WQResolveContainerRoot` 的错误文本。
- 404/401 排查：确认 App 在前台且页面开关为“运行中”；确认 PC 本地 8787 已转发/未被其他程序占用；确认 Token 是当前页面上的（重置后旧 Token 失效）；确认启动的是带 `WQDebugServer` 的新版本 App。
- 设备侧要求：iPadOS 26–27.2.x + 保留 App Group 的安装（iLoader / AltStore Classic），且 USB 已信任；27.3 上沙盒逃逸已修复，容器访问会失败。
- 调试接口不会修改系统文件/二进制，也不会把 Token 写入 App 日志；但 `delete`、`write`、`move` 会真实修改容器数据，请自行控制风险。

## 6. 文件与实现位置

| 文件 | 作用 |
| --- | --- |
| `Source/WQDebugServer.h/.m` | 回环 HTTP/1.1 服务：Token、路由、JSON、路径解析、sandbox extension 生命周期 |
| `Source/PCDebugViewController.h/.m` | “PC 调试接口”UIKit 页面（状态、开关、Token、复制命令、重建索引） |
| `scripts/device/wqfs_client.py`（仓库副本 `testapp/scripts/device/wqfs_client.py`） | PC 客户端（`--usb` 自动转发、全部命令、`sync-names`） |
| `Source/WQCore.*` | `WQResolveContainerRoot` / `WQAcquireAccess` / `WQReleaseAccess` 等沙盒原语 |
| `Source/WQIndex.*` | 容器/文件索引与搜索（`/api/containers`、`/api/search`、`/api/files`） |
| `Source/AppNames.*` | 显示名与用户别名（`/api/aliases`） |

构建由 `.github/workflows/build-wqfilebrowser.yml` 自动编译 `filebrowser/Source/*.m`，新增文件无需改工作流或 Info.plist。本目录文档与代码均为 GPL-3.0（见 [`LICENSE`](LICENSE)）。
