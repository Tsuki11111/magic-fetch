# 0005 运行环境自助下载与修复（v1.7）

- 日期：2026-12-27
- 状态：**已确认**（方案 A，2026-12-27；按本设计实施）
- 需求：`docs/requirements.md` v1.7 §5.15、AC-18～AC-22、决策记录（v1.7）
- 关联：`docs/design/0001-mvp-architecture.md`、`docs/design/0004-play-history-and-search-session.md`

## 1. 背景与目标

绿色包发到任意 Windows 10/11 x64 电脑后，视频导出依赖外部 `ffmpeg` / `ffprobe`——目前只从环境变量 `MAGIC_FETCH_FFMPEG`/`MAGIC_FETCH_FFPROBE` 或 `PATH` 探测（`magic_fetch/video/tools.py` 的 `SystemMediaToolchain` 在构造时一次性解析），缺失时视频页只显示「需要安装 ffmpeg 并加入 PATH」。sidecar 随包分发，但可能被杀软隔离、解压不完整或缺失，启动失败时没有恢复手段。另外包内版本号不一致：`app/pubspec.yaml` 与 `pyproject.toml` 是 `0.1.0`，侧栏手写 `v1.6`。

v1.7 目标（方案 A）：

1. 应用内自助下载、校验、安装 ffmpeg 套件（`ffmpeg.exe` + `ffprobe.exe`）与 sidecar 修复包；
2. 内置固定版本清单（版本、HTTPS URL、字节数、SHA-256），fail-closed 校验；
3. 下载前可改安装目录（已安装后支持迁移），已安装组件可在本地目录打开；
4. 统一 app / sidecar 版本号；
5. 全部按可上线公网发布标准：不依赖开发机环境，任意机器按同一发布产物可复现。

## 2. 方案 A 摘要

- **客户端**：Flutter 内新增独立「组件管理」模块（`app/lib/core/components/`）——清单、下载、SHA-256 校验、白名单解压、原子安装、目录迁移、状态检测。不依赖 sidecar 运行，所以 sidecar 自己坏了也能修。
- **发布侧**：`scripts/build_components.ps1` 从固定上游（BtbN/FFmpeg-Builds 固定 tag `autobuild-2026-11-30-12-45` 的 `ffmpeg-N-129410-g7deb6639f9-win64-gpl.zip`，205,975,192 字节，校验上游 `checksums.sha256`）抽出 `ffmpeg.exe`、`ffprobe.exe`、`LICENSE` 重打包为 `magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip`；同时打包 `magic-fetch-server-windows-x64-<app版本>.zip`；两者挂到本项目 GitHub Release。脚本计算字节数 / SHA-256 / 解压后占用并生成 `app/lib/core/components/component_manifest.g.dart`（内置清单，随 app 编译）。
- **sidecar 如何看到托管的 ffmpeg**：Flutter 在 `<data_dir>/runtime.json` 写入 `managed_ffmpeg` / `managed_ffprobe` 绝对路径；`SystemMediaToolchain` 改为**每次解析**（不再构造时缓存）：显式参数 / 环境变量 → `runtime.json` 托管路径 → `PATH`。因此下载安装后无需重启 sidecar，`/api/video/tools` 下一次调用即可生效。
- **下载源**：主源为 GitHub Release 资产 URL；设置里可配「镜像前缀」，候选列表 = 主地址 + 镜像前缀拼接地址，全部走同一 SHA-256 校验。
- **sidecar 修复**：sidecar 压缩包安装到应用目录的 `sidecar\`（替换），先停止运行中的 sidecar 再原子替换并重启。

## 3. 组件、清单与目录约定

### 3.1 清单模型（`ComponentSpec`）

| 字段 | 说明 |
| --- | --- |
| `id` | `ffmpeg` / `sidecar` |
| `displayName` | 界面展示名（`ffmpeg 套件` / `sidecar 本地服务`） |
| `version` | 组件版本：ffmpeg 取上游资产版本段 `N-129410-g7deb6639f9`；sidecar = app 版本 `1.7.0`。只允许 `[A-Za-z0-9._-]` |
| `fileName` | Release 资产文件名 |
| `sizeBytes` | zip 字节数（下载大小上限 + 完整性校验之一） |
| `installedBytes` | 解压后文件总字节（空间预检与解压上限） |
| `sha256` | zip 的 SHA-256（小写 hex） |
| `urls` | 主下载地址列表（当前 1 条：`https://github.com/Tsuki11111/magic-fetch/releases/download/v<app版本>/<fileName>`） |
| `requiredFiles` | 安装后必须存在的相对路径：ffmpeg 为 `ffmpeg.exe`、`ffprobe.exe`；sidecar 为 `magic-fetch-server.exe` |
| `exactMembers` | 精确成员白名单：ffmpeg 为 `ffmpeg.exe`、`ffprobe.exe`、`LICENSE.txt`；sidecar 为 `null`（自有产物，逐条做路径安全校验） |
| `sourceLabel` / `sourceUrl` | 上游来源展示（如 `BtbN/FFmpeg-Builds autobuild-2026-11-30-12-45`） |
| `licenseLabel` | `GPL-3.0-or-later`（ffmpeg）/ `MIT`（sidecar），界面「运行环境」区底部说明展示 |

清单以编译期常量保存在 `component_manifest.g.dart`（由构建脚本生成、随发布提交）；dev/测试期若清单为空占位（`urls` 为空），相关下载按钮禁用并提示「当前版本未内置组件清单」。

### 3.2 版本号统一

统一为 `1.7.0`，四处保持一致：`app/pubspec.yaml`（`version: 1.7.0+1`）、`pyproject.toml`、`magic_fetch/__init__.py`（`__version__`）、新增 `app/lib/core/app_version.dart`（`const appVersion = '1.7.0'`）。侧栏两处硬编码 `'v1.6'`（`app/lib/app.dart` 品牌徽标与服务状态行）改读 `appVersion`。`scripts/build_windows.ps1` / `build_components.ps1` 启动时校验四处一致，不一致即中止；发布 tag 用 `v<appVersion>`。pytest 增加校验 `pyproject.toml` 与 `magic_fetch.__version__` 一致的用例。

### 3.3 下载地址与镜像

- 有效候选 URL = `spec.urls` 中各地址，随后若已配置 `mirror_prefix` 则追加 `mirror_prefix + url`（直接字符串拼接原始完整 URL，如 `https://mirror.example/https://github.com/...`）。
- 仅允许 `https://`（唯一例外：开发/E2E 测试可用 `http://127.0.0.1`、`http://localhost` 回环地址）；`mirror_prefix` 不满足时设置保存报中文错误。
- 镜像与主源同一 SHA-256，镜像被篡改只会在校验阶段被拒绝。

### 3.4 目录布局与 `runtime.json` 契约

默认安装根（tools root）：`<data_dir>\tools`，默认 `<data_dir>` 即 `%LOCALAPPDATA%\magic-fetch`（若设置了 `MAGIC_FETCH_DATA_DIR` 则随之变化）。

```
<data_dir>\
  runtime.json                     # Flutter 写；sidecar 只读 managed_* 两项
  logs\components.log              # 组件操作日志（追加写入）
  tools\                           # 默认安装根；自定义时为用户选定目录
    .magic-fetch-tools.json        # 归属标记 {"managed": true}
    ffmpeg\
      installed.json               # 安装凭据
      N-129410-g7deb6639f9\        # 版本化目录
        ffmpeg.exe
        ffprobe.exe
        LICENSE.txt
    .staging\                      # 下载 .part 与解压临时目录（与安装根同盘，便于 rename）
```

```json
// runtime.json（Flutter 读写 tools_dir / mirror_prefix；安装、迁移、删除后更新 managed_*）
{
  "tools_dir": null,
  "mirror_prefix": null,
  "managed_ffmpeg": "C:\\Users\\<user>\\AppData\\Local\\magic-fetch\\tools\\ffmpeg\\N-129410-g7deb6639f9\\ffmpeg.exe",
  "managed_ffprobe": "...\\ffprobe.exe"
}
```

- `tools_dir` 为 `null` 表示默认 `<data_dir>\tools`，否则为自定义绝对路径。
- `managed_ffmpeg` / `managed_ffprobe` 为 `null` 或缺省表示未安装托管 ffmpeg。
- sidecar 修复包不进入 tools root：安装目标是应用目录的 `<exe_dir>\sidecar\`（`SidecarManager._bundledSidecarPath` 约定位置），替换后写 `<exe_dir>\sidecar\installed.json`。

`installed.json`（安装凭据）：`{"component": "ffmpeg", "version": "...", "sha256": "...", "sizeBytes": 0, "installedAt": "<UTC ISO>", "sourceUrl": "<实际成功的 URL>", "installRoot": "<绝对路径>"}`。

## 4. Flutter 端设计

### 4.1 新增模块（`app/lib/core/components/`）

| 文件 | 职责 |
| --- | --- |
| `component_manifest.dart` | `ComponentSpec` / `ComponentManifest` 模型、`ComponentId` 常量、下载候选 URL 计算 |
| `component_manifest.g.dart` | 构建脚本生成的正式清单（提交入库） |
| `component_config.dart` | `RuntimeConfigStore`：读写 `<data_dir>/runtime.json`（容错：损坏视为空配置）；默认/自定义安装根解析；目录校验（`dart:ffi` 调 `kernel32` 的 `GetDriveTypeW` 校验 `DRIVE_FIXED`、`GetDiskFreeSpaceExW` 校验剩余空间；实际写探测文件校验可写；非空目录必须有 `.magic-fetch-tools.json` 标记） |
| `component_downloader.dart` | `ComponentDownloader`：单文件流式下载 → `.part`，大小上限、SHA-256、重试/换源、取消、进度回调 |
| `component_installer.dart` | `ComponentInstaller`：zip 解压与校验、白名单、原子切换、回滚、凭据写入、`-version` 冒烟 |
| `component_manager.dart` | `ComponentManager extends ChangeNotifier`：状态检测、下载/安装/重新校验/重装/删除、改安装目录与迁移、`runtime.json` 更新、日志 |

### 4.2 下载器 `ComponentDownloader`

- 通过可注入的 `HttpClient Function()` 创建客户端（测试注入本地 stub）；请求头 `User-Agent: magic-fetch/<appVersion>`，`followRedirects` 默认开启，连接超时 15s。
- 每个候选 URL：GET 流式读取 → 写 `<tools_root>\.staging\<id>-<version>-<ts>.part`，按块回调进度（已收字节 / 总字节来自 `sizeBytes`）并计算速度（滑动平均）。
- **立即中止**：收到字节数超过 `sizeBytes` 立即中断并删除 `.part`，记错误。
- **状态码处理**：非 2xx 一律不放行；4xx（除 408/429）不重试直接换下一 URL；5xx / 408 / 429 / 超时 / 连接错误在同一 URL 上重试最多 2 次（退避 1s、2s），仍失败换下一 URL。
- **完整校验**：流结束后要求 `received == sizeBytes` 且流式 SHA-256 == `spec.sha256`；任一不符删除 `.part` 并视为该 URL 失败（继续重试/下一源）；全部源失败时：
  - 曾收到哈希/大小不符 → 错误「校验失败：文件不完整或已损坏」；
  - 仅网络类失败 → 「下载失败：网络不可用或下载源不可达」+ 原因。
- **取消**：取消令牌（`Completer`/标志）→ 关闭连接、删除 `.part`、状态回到操作前，不报错。
- **不做断点续传**（v1）：重试从头下载（需求 §5.15 决策：至少支持重试）。
- 成功后 `.part` 交给安装器，装完删除；下载与解压总耗时由调用方控制只在暂存目录内。

### 4.3 安装器 `ComponentInstaller`

输入：`stagedZip` 路径、`ComponentSpec`、目标版本目录（ffmpeg：`<root>\ffmpeg\<version>\`；sidecar：`<exe_dir>\sidecar\`）、临时目录（同盘）。

1. **解压到临时目录** `<root>\<component>\.extracting-<ts>\`：用 `archive` 流式解码（`InputFileStream`，不把整包读进内存）。
2. **成员校验（每个 entry）**：
   - 路径统一 `/` 分隔；拒绝绝对路径、盘符（`:`）、`..` 段、空名、控制字符；解析后的绝对路径必须位于解压临时目录内（防路径穿越）。
   - 跳过目录项；拒绝符号链接/非普通文件。
   - 若 `exactMembers != null`：成员集合必须与之**完全相等**（多一个少一个都拒绝）。
   - 累计解压字节不得超过 `installedBytes`（超限立即中止，防 zip bomb）。
3. **必需文件**：解压后确认 `requiredFiles` 均存在。
4. **冒烟**：ffmpeg 套件依次执行 `<temp>\ffmpeg.exe -version`、`<temp>\ffprobe.exe -version`（10s 超时，退出码 0 且输出含 `ffmpeg version` / `ffprobe version`）；失败即清理临时目录并报「组件安装校验未通过」。sidecar 不在此处冒烟，由安装后的服务启动验证（见 4.5）。
5. **原子切换**：
   - ffmpeg：目标 `<root>\ffmpeg\<version>\` 已存在则先改名为 `.old-<ts>`；把解压临时目录改名为目标目录；随后删除 `.old-*`。
   - sidecar：先把旧 `sidecar\` 改名为 `sidecar.old-<ts>`，新目录改名为 `sidecar\`，再删旧目录；任一步失败则把旧目录改回（回滚），保持可运行的旧版本。
6. **凭据**：写 `<root>\<component>\installed.json`（sidecar 写在 `sidecar\installed.json`）。
7. **清理**：无论成败删除 `.extracting-*`、`.old-*`、暂存 `.part` 与启动时遗留的同类临时目录。

### 4.4 管理器 `ComponentManager`

构造可注入：`dataDir`、`appDir`、`manifest`（默认生成的清单）、`httpClientFactory`、`processRunner`（冒烟用）、`folderOpener`、`now`。

状态（每个组件）：`phase`（`idle` / `downloading` / `verifying` / `installing` / `migrating`）、`installed`、`installedVersion`、`executablePath`、`receivedBytes`、`speedBytesPerSec`、`error`、`missingManifest`。

- **检测**（初始化与每次操作后）：ffmpeg 读取 `<tools_root>\ffmpeg\installed.json` + 版本目录 + `requiredFiles`，`sha256` 与当前清单不一致视为未安装（旧版本目录保留不动）；sidecar 检查 `<exe_dir>\sidecar\magic-fetch-server.exe` 存在，版本以 sidecar `/api/health` 的 `version` 对比 `appVersion`（不一致状态标「版本不匹配」，可重装修复）。同时清理上次中断遗留的 `.staging\*.part`、`.extracting-*`、`.old-*`。
- **下载安装** `install(ComponentId)`：仅当没有其他组件操作进行中；流程 下载 → 校验 → 解压安装 → 冒烟 → 更新 `runtime.json`（ffmpeg 写入 `managed_ffmpeg`/`managed_ffprobe`；sidecar 不涉及）→ 回调 `onChanged`（AppController 刷新视频工具状态）。
- **重新校验** `verify(ComponentId)`：检查凭据、`requiredFiles` 存在，ffmpeg 额外跑一次 `-version` 冒烟；通过保持已安装，失败标记未安装并可重装。
- **删除组件** `remove(ComponentId)`：仅对 ffmpeg 开放；删除整个 `<tools_root>\ffmpeg\`（属托管目录），清空 `runtime.json` 的 `managed_*`；不触碰系统 PATH 或环境变量中的 ffmpeg。
- **安装目录校验** `validateRoot(path)`：绝对路径；`GetDriveTypeW == DRIVE_FIXED`；可写探测；剩余空间 ≥ `sizeBytes + installedBytes`；目录为空或无 `.magic-fetch-tools.json` 标记（非空且无标记拒绝：「请选择空目录或之前的组件目录」）；不可是 `<data_dir>` 之外的相对/含 `..` 路径。
- **更改安装目录** `changeRoot(newRoot)`：校验通过后：若旧根下已安装 ffmpeg → 迁移：同盘 `Directory.rename`；跨盘复制 → 校验 `installed.json` 与 `requiredFiles` 存在 → 删旧；任一步失败回滚副本、保持旧根设置不变并报错。成功后写 `tools_dir`、更新 `managed_*` 与 `installed.json` 内的 `installRoot`，写归属标记。
- **日志**：每次下载/校验/安装/迁移/删除追加一行到 `<data_dir>\logs\components.log`（时间、组件、动作、结果、错误）。
- 控制器通过 `ChangeNotifier` 通知界面；同一时刻只允许一个组件操作（其余按钮禁用）。

### 4.5 界面

- **设置页「运行环境」区**（`features/settings/settings_page.dart`，「存储」之后、「音源」之前）：
  - 行 1「组件安装目录」：当前路径（自定义/默认）+「更改…」（复用 `getDirectoryPath`）→ 校验 + 迁移确认/进度；不合规给中文错误。
  - 行 2「ffmpeg 套件」：副标题显示状态 · 版本 · 路径（已下载 / 使用环境变量 / 使用系统 PATH / 未安装 / 版本不匹配）；尾部主按钮「下载」（未安装时）或「在本地目录打开」（已安装时，`FolderOpener.revealFile` 定位 `ffmpeg.exe`），加溢出菜单：重新校验、打开安装目录、重新安装、删除组件。
  - 行 3「sidecar 本地服务」：副标题显示版本 · 路径（缺失时「未找到内置服务程序」）；「在本地目录打开」定位 `magic-fetch-server.exe`；溢出菜单：重新下载 sidecar、打开安装目录。
  - 卡片底部说明：组件来源与许可证（ffmpeg 为 GPL 构建，附 `LICENSE.txt`；sidecar 为 MIT），以及「下载镜像」设置入口（对话框输入前缀并校验）。
- **下载确认/进度弹窗**（`app/lib/features/components/component_dialogs.dart`，视频页、设置页、失败页共用）：
  1. 确认页：组件名、版本、大小（MB）、主下载地址、目标目录（ffmpeg 可「更改目录」；sidecar 显示固定目标只读）、「开始下载 / 取消」。
  2. 进度页：`LinearProgressIndicator` + 百分比 + 已下载/总大小 + 速度 + 「取消」；校验/安装阶段显示对应文案。
  3. 失败页：中文错误 + 「重试」；成功页：「完成」+「在本地目录打开」+「打开安装目录」。
- **视频页横幅**（`features/video/video_page.dart`）：`video.tools != null && !video.tools!.ready` 的横幅尾部加「下载 ffmpeg」按钮（清单无此项时隐藏按钮），走同一确认/进度弹窗；安装成功回调后 `video.loadTools()` 刷新，横幅消失。
- **sidecar 失败页**（`app/lib/app.dart` 的 `_FailedView`）：在「重试」旁加「重新下载 sidecar」按钮（清单有 sidecar 项时显示），走弹窗完成下载与替换后调用 `app.restartSidecar()`。
- 所有页面颜色与按钮风格沿用 `AppPalette` / 现有 `OutlinedButton`/`FilledButton` 样式。

### 4.6 与现有控制器的接线

- `AppController` 新增 `late final ComponentManager components`：以 `sidecar.dataDir`、应用目录（`File(Platform.resolvedExecutable).parent.path`）构造；`MagicFetchApp` 的 `MultiProvider` 增加 `ChangeNotifierProvider<ComponentManager>.value(value: app.components)`。
- `AppController` 新增 `Future<void> repairSidecar()`：`sidecar.stop()` → `components.install(ComponentId.sidecar)` → 成功则 `sidecar.start()`（失败则尝试重新启动旧 sidecar 并提示）。
- ffmpeg 安装/删除/迁移成功后的回调：`video.loadTools()`（若 sidecar 未就绪则跳过，就绪后照常加载）。
- `VideoToolsDto`（`app/lib/core/models.dart`）解析新增可选字段 `ffmpegPath` / `ffprobePath` / `ffmpegSource` / `ffprobeSource` / `ffprobeVersion`；设置页「运行环境」用它显示系统来源（`path`/`env`）与版本。

## 5. Python 端设计

### 5.1 `SystemMediaToolchain` 动态解析（`magic_fetch/video/tools.py`）

- `__init__` 增加 `data_dir: Path | None = None` 参数（保留 `ffmpeg` / `ffprobe` / `runner` 注入，测试兼容）；不再在构造时解析路径。
- 新增 `_resolve_tool(name)`：返回 `(path | None, source | None)`：
  1. 构造参数或环境变量 `MAGIC_FETCH_FFMPEG` / `MUSIC_FETCH_FFMPEG`（ffprobe 同理）→ `source="env"`；
  2. `data_dir` 存在时读取 `<data_dir>/runtime.json` 的 `managed_ffmpeg` / `managed_ffprobe`，文件存在 → `source="managed"`（文件损坏/字段非法忽略并记 warning 日志）；
  3. `shutil.which(...)` → `source="path"`。
- `status()` 与 `_require_tools()` 每次调用都重新解析（`runtime.json` 每次读取，量小）；`status()` 额外执行 `ffprobe -version` 取版本。
- `MediaToolsStatus` 增加字段：`ffmpeg_path`、`ffprobe_path`、`ffmpeg_source`、`ffprobe_source`、`ffprobe_version`（均可选）；原有 `ffmpeg_available` / `ffprobe_available` / `ffmpeg_version` / `message` 保持兼容；提示文案补一句「可在设置页下载 ffmpeg」。

### 5.2 API 与依赖注入

- `VideoToolsDTO`（`magic_fetch/service/schemas.py`）增加同名可选字段；`VideoService.tools_status()` 透传。
- `create_app` 中 `SystemMediaToolchain(data_dir=config.data_dir)`（`magic_fetch/service/app.py`）。无新增 HTTP 路由。

## 6. 发布流程

### 6.1 新脚本 `scripts/build_components.ps1`

- 顶部常量：`$FfmpegTag = "autobuild-2026-11-30-12-45"`、`$FfmpegAsset = "ffmpeg-N-129410-g7deb6639f9-win64-gpl.zip"`、`$FfmpegSha256`（实现时从该 release 的 `checksums.sha256` 抄录锁定）；支持 `-FfmpegArchivePath <本地 zip>` 离线复用。
- 校验四处版本号一致 → `$Version`。
- 下载上游 zip 到 `dist/components/cache/`（哈希相符则复用；GitHub 偶发 SSL EOF，需重试 3 次）；校验上游 SHA-256；解压抽取 `bin/ffmpeg.exe`、`bin/ffprobe.exe` 与上游压缩包中的许可证文件（`LICENSE*`，重打包时统一命名为 `LICENSE.txt`）；重打包为 `dist/magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip`（根目录平铺三个文件）。
- 打包 sidecar：`dist/magic-fetch-server/` → `dist/magic-fetch-server-windows-x64-<Version>.zip`（根为 `magic-fetch-server.exe` 与 `_internal\`）。
- 计算两个 zip 的 `sizeBytes`、`installedBytes`、`sha256`，生成 `app/lib/core/components/component_manifest.g.dart`（URL 指向 `https://github.com/Tsuki11111/magic-fetch/releases/download/v<Version>/<fileName>`）。
- `scripts/build_windows.ps1` 在 PyInstaller 步骤后、Flutter 构建（复制到临时目录）前调用它，使生成的清单进入本次 Flutter 构建；绿色包仍为 `dist/magic-fetch-windows-x64.zip`。

### 6.2 Release 资产

同一 GitHub Release（tag `v<Version>`）上传：现有 `magic-fetch-windows-x64.zip` + 新增 `magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip`、`magic-fetch-server-windows-x64-<Version>.zip`。清单内的 SHA-256 必须与实际上传资产一致（发版后用 `gh release download` 抽样核对）。

### 6.3 新增依赖（需你确认）

| 依赖 | 用途 | 理由 | 替代方案 |
| --- | --- | --- | --- |
| `archive`（纯 Dart zip） | 流式解压 zip、校验成员 | Dart 标准库无 zip 解压；纯 Dart、跨平台、可与白名单校验逐条结合 | 调 PowerShell `Expand-Archive`（受执行策略影响、错误难解析、无流式白名单）；放到 Python 端（sidecar 损坏时不可用） |
| `crypto`（Dart 官方团队） | 流式 SHA-256 | Dart 标准库无哈希算法；纯 Dart 轻量 | 手写 SHA-256（不必要且有出错风险）；交给 sidecar 计算（sidecar 损坏时不可用） |

`dart:ffi`（SDK 自带）直接调 `kernel32.dll` 的 `GetDriveTypeW` / `GetDiskFreeSpaceExW`，不引入 `win32` 包。

## 7. 测试计划

### 7.1 Flutter（`flutter test`）

- 清单与 URL：候选地址生成、镜像前缀规范化与校验、占位清单禁用态。
- 下载器（本地 `HttpServer` stub）：流式成功 + 进度回调 + 哈希通过；超长流立即中止；截断/哈希不符 → 校验失败且不残留 `.part`；404 不重试切换下一 URL；500 重试 2 次后切换镜像；取消清理 `.part`。
- 安装器（测试内用 `archive` 生成 zip 夹具）：白名单通过并原子切换；多出成员、路径穿越 `..`、绝对路径拒绝；超 `installedBytes` 中止；旧版本存在时替换与失败回滚；凭据写入；冒烟失败回滚（注入 `processRunner`）。
- 管理器：安装后 `runtime.json` 写入 `managed_*`；删除清空；`validateRoot`（非空无标记拒绝、空间不足拒绝、可写探测）；同盘迁移与迁移失败回滚；重新校验；状态检测（版本不符、文件缺失）。
- 界面组件测试：设置页「运行环境」区状态/按钮；确认弹窗更改目录与校验错误；下载进度/取消；视频页横幅「下载 ffmpeg」触发；`_FailedView`「重新下载 sidecar」；失败页重试。
- 控制器：`AppController.repairSidecar()`（假 `SidecarManager`：stop → 安装 → start）；ffmpeg 安装后 `video.loadTools()` 刷新。
- 模型：`VideoToolsDto` 新字段解析。

### 7.2 Python（pytest）

- `tests/video/test_tools.py`：解析优先级 环境变量 > `runtime.json` 托管 > PATH；构造后写入 `runtime.json` 下一次 `status()` 立即生效；`runtime.json` 损坏忽略；`status()` 返回路径/来源/`ffprobe_version`；显式构造参数仍生效。
- API 测试：`/api/video/tools` 返回新增可选字段，旧响应兼容。
- 版本一致性：`pyproject.toml` == `magic_fetch.__version__`；`app_version.dart`、`pubspec.yaml` 同步由构建脚本校验。

### 7.3 实际运行

- 构建组件包并起本地回环 HTTP 服务（允许 `127.0.0.1`）走完下载→校验→安装→视频工具就绪；再用真实 GitHub Release 资产验证一次（发版后）。
- 覆盖：篡改清单/截断包拒绝、空间不足/非空目录拒绝、迁移到另一个盘符、sidecar 目录改名模拟缺失后修复、重启应用组件仍可用、「在本地目录打开」定位正确。
- 全量 `pytest`、`flutter test`、`flutter analyze` 0；打包后覆盖部署 `D:\MusicFetch` 并实机确认。

## 8. 风险与边界

- **上游资产格式变化**：BtbN 压缩包内 `bin/` 路径或 LICENSE 文件名变化 → 构建脚本找不到成员即中止并报错；上游 SHA-256 锁定，变化会被发现。
- **下载可达性**：GitHub Release 资产在部分网络不可达 → 镜像前缀设置（同样受哈希校验保护）；本机实测主源 Range 可达但 GitHub 偶发 SSL EOF，下载器按 5xx/连接错误重试。
- **GPL 合规**：ffmpeg 由用户触发下载，界面与随附 `LICENSE.txt` 展示 GPL 许可与来源；绿色包不内嵌 ffmpeg。
- **SmartScreen / 杀软**：固定版本、固定哈希；首次运行可能出现未知发布者提示，不做绕过。
- **权限与空间**：自定义安装根不可写/非固定盘/空间不足被拒绝；应用目录只读时 sidecar 修复报「应用目录不可写，请重新解压绿色包」。
- **sidecar 版本不匹配**：`/api/health` 版本与 `appVersion` 不一致时「运行环境」标示可重装。
- **不做**：断点续传、应用自动更新、组件后台自动升级、macOS/Linux/ARM64、其他运行库。

## 9. 实施顺序

1. 版本号统一（四处 + 侧栏读取）与构建脚本一致性校验。
2. Python：`SystemMediaToolchain` 动态解析 + `runtime.json` 托管路径 + `MediaToolsStatus`/`VideoToolsDTO` 扩展 + 测试。
3. Flutter core：清单模型、`RuntimeConfigStore`、`ComponentDownloader`、`ComponentInstaller`、`ComponentManager` + 单元测试。
4. Flutter UI：设置页「运行环境」区、确认/进度弹窗、视频页横幅、`_FailedView`、`AppController.repairSidecar()` + 组件测试。
5. 发布脚本 `build_components.ps1` 与 `build_windows.ps1` 接入、生成清单。
6. 全量测试、真实/回环 E2E、打包部署验证，更新 `CLAUDE.md` / `BACKLOG.md` / `docs/architecture.md`。
