# CLAUDE.md

## 项目是什么

个人用的音乐搜索聚合、选择性下载与本地曲库播放工具：Python 3.12 负责多源搜索、SQLite 入库与下载，Flutter 负责轻量本地曲库与播放；v1.1 新增 B 站视频音频导出（解析公开视频 → 下载 AAC 音轨 → 系统 ffmpeg 无损封装为纯音频 `.m4a`），v1.5 新增 B 站视频 MP4 导出与多 P/合集批量（DASH 视频流 + AAC 音轨 → ffmpeg `-c copy` 合并 `.mp4`，单次 ≤50 项），v1.6 起「历史」仅保留在线试听过的曲目并支持清空历史、搜索抓取结果不落库（仅试听成功或下载入队时持久化）、搜索页默认单曲「下载」+ 可选多选模式、设置页数据目录可打开本地目录；v1.7 新增运行环境自助下载与修复（设置页「运行环境」可下载/校验/迁移/删除 ffmpeg 套件与重新下载 sidecar 修复包，来源本仓库 GitHub Release 资产 + 镜像前缀，SHA-256 与白名单校验）。
当前阶段：M1–M7 + v1.1 + v1.3 + v1.4 + 播放卡顿修复 + 单实例 + 白名单修复 + 视频页定位 + 风控提示 + v1.5 MP4 导出/批量 + 视频导出记录删除/清理 + 简约蓝白粉 UI + v1.6 播放历史/搜索会话 + v1.6.2 + magic-fetch 更名/图标/仓库更名 + 启动提速 + QQ 音乐搜索修复 + v1.7 运行环境自助下载 + v1.7.1 下载器修复（卡 0 MB/s / 取消无响应）+ v1.7.2 绿色包内置 VC++ 运行时 DLL 已完成（Python 端 7 个内置音源 + FastAPI 服务/流代理/下载/视频导出/CLI，256 项 pytest；Flutter Windows 应用含 SidecarManager/搜索/历史/本地/视频/下载/播放器/设置/运行环境，176 项 flutter test，`flutter analyze` 0 问题；`scripts/build_windows.ps1` 一键打包产出 `dist/magic-fetch-windows-x64.zip` 约 35.1MB，另由 `scripts/build_components.ps1` 产出 ffmpeg 套件包与 sidecar 修复包并生成内置清单 `component_manifest.g.dart`）。
形态：Windows 桌面优先，Flutter Windows 应用 + 随包 Python FastAPI sidecar，打包为可执行程序。
硬约束：仅限个人学习研究；公开源只对标记可下载的条目开放下载，主流平台适配器只做公开可访问内容，不做 VIP/付费/DRM/验证码绕过。酷狗匿名取流需登录，当前仅元数据适配器。B 站功能只处理匿名公开内容（单视频、多 P 投稿或公开合集，批量仅 MP4 且单次 ≤50 项，不做 UP 主空间/系列/收藏夹/全站抓取），不传 Cookie/账号参数，VIP/付费/充电/登录可见/风控校验内容直接失败并给中文原因，不绕过；音视频下载地址都过域名白名单。

## 设计原则（跨语言通用）

无论用什么语言，架构、模块与目录都按面向对象思想组织，而不是随手堆放：

- 按职责/领域划分模块，目录反映业务概念；一个模块只有一个变化理由。
- 依赖指向抽象：业务层不直接依赖框架、数据库、外部 HTTP；跨边界一律经接口/契约，
  语言没有 interface 时用抽象基类、Protocol、trait 或模块公开契约表达。
- 变化点封装在边界后：外部系统、可替换策略放在接口后面，换实现不改调用方。
- 组合优于继承；行为与数据放在一起，避免上帝类/上帝模块。
- 跨模块只通过公开契约交互，不直接访问对方内部数据结构。
- 尊重语言惯用法：Python 用 Protocol/ABC；Dart/Flutter 按官方惯用法，不强行造类层次。

## 常用命令

在项目根目录 `magic-fetch/` 下执行（venv 为 `.venv`，Python 3.12.3）：

- 装依赖：`./.venv/Scripts/python.exe -m pip install -r requirements-dev.txt`（含 pytest、pytest-asyncio、pyinstaller；运行时依赖含 `yt-dlp==2026.12.12`）
- 全部 Python 测试：`./.venv/Scripts/python.exe -m pytest -q`（256 项；适配器/解析/下载测试用 mock，不访问真实站点；ffmpeg 集成测试在本机有 ffmpeg 时运行）
- 本地服务：`./.venv/Scripts/python.exe -m magic_fetch serve --port 8765 --token <token>`（`--data-dir` 可写在 `serve` 前或后；默认数据目录 `%LOCALAPPDATA%\magic-fetch`，可用环境变量 `MAGIC_FETCH_DATA_DIR` 覆盖；token 也可用 `MAGIC_FETCH_TOKEN`）
- CLI 搜索：`./.venv/Scripts/python.exe -m magic_fetch search "关键词" --limit 5 --sources netease,qqmusic`（结果不落库；可加 `--download 1,3` 按结果序号在同一进程内下载）
- CLI 下载：`./.venv/Scripts/python.exe -m magic_fetch download <track_id>`（仅已落库曲目）
- CLI 视频导出：`./.venv/Scripts/python.exe -m magic_fetch video "https://www.bilibili.com/video/BV1h7C1z6E3c"`（默认 `--format m4a`；`--format mp4` 导出视频，多 P 无 `?p=` 或合集链接自动批量导出全部 MP4；也接受 BV 号、av 号、b23.tv 短链、`?p=N`；需要系统 `ffmpeg`/`ffprobe`）
- 构建 sidecar：`./.venv/Scripts/python.exe -m PyInstaller --noconfirm --clean packaging/server.spec` → `dist/magic-fetch-server/`（约 38MB；必须打包 `magic_fetch/library/migrations/*.sql`，并 `collect_submodules("yt_dlp")`，见 spec）
- Flutter 静态检查：`cd app && /d/flutter-sdk/flutter/bin/flutter analyze`（需设置镜像环境变量，见环境坑）
- Flutter 测试：`cd app && /d/flutter-sdk/flutter/bin/flutter test`（176 项；组件测试见环境坑）
- Flutter 构建：`cd app && /d/flutter-sdk/flutter/bin/flutter build windows --release`
- 构建运行环境组件包并生成内置清单：`powershell -ExecutionPolicy Bypass -File scripts/build_components.ps1`（`-FfmpegArchivePath <zip>` 可离线复用）→ `dist/magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip`、`dist/magic-fetch-server-windows-x64-<Version>.zip`，并改写 `app/lib/core/components/component_manifest.g.dart`（需先有 `dist/magic-fetch-server/`）
- 一键打包绿色包：`powershell -ExecutionPolicy Bypass -File scripts/build_windows.ps1` → `dist/magic-fetch-windows-x64.zip`（内部依次 PyInstaller → build_components.ps1 → Flutter release → copy_vc_runtime.ps1（复制 VC++ 运行时 DLL）→ 合并 sidecar → zip）
- 静态检查 / Lint（Python）：尚未配置（P1）

## 架构（只写从代码里读不出来的）

- 详见 `docs/design/0001-mvp-architecture.md`、`docs/design/0002-bilibili-audio-export.md`、`docs/design/0003-bilibili-video-mp4-export.md`、`docs/design/0004-play-history-and-search-session.md`、`docs/design/0005-runtime-components-download.md` 与 `docs/architecture.md`。
- `magic_fetch/`：`domain/`（Track/StreamInfo/DownloadInfo/MusicSource/SourceError）、`sources/`（7 个适配器 + `HttpSource` 基类 + `registry.py`）、`library/`（Repository + SQLite 迁移）、`service/`（FastAPI 路由/DTO/服务）、`download/`（DownloadManager + 文件名清洗）、`streaming/`（流代理 + Range + 过期重试）、`video/`（`url.py` 链接规范化（单条/多 P/合集）/ `resolver.py` yt-dlp 匿名解析（含视频流候选与 flat 列表）/ `downloader.py` httpx 白名单下载（`MediaStreamDownloader`）/ `tools.py` ffmpeg+ffprobe 封装与校验（`SystemMediaToolchain(data_dir=...)` 每次动态解析：显式参数/环境变量 → `<data_dir>/runtime.json` 的 `managed_ffmpeg/managed_ffprobe` → PATH；`status()` 带 `ffmpeg_source/ffprobe_source`（`env`/`managed`/`path`）与路径、`ffprobe_version`）/ `pipelines.py` 音轨/视频导出流水线策略 / `manager.py` 导出任务状态机与批量）、`cli/`。
- v1.7 运行环境组件：Flutter 端 `app/lib/core/components/`（`component_manifest.dart` 清单模型/URL 白名单/镜像校验 + `component_manifest.g.dart` 构建生成的内置清单、`component_config.dart` `RuntimeConfigStore`（`<data_dir>/runtime.json`）/`InstalledCredential`/`WindowsDiskProbe`（`dart:ffi` 调 `GetDriveTypeW`/`GetDiskFreeSpaceExW`）/`validateToolsRoot`/`ensureToolsMarker`、`component_downloader.dart` 流式下载+sha256+重试+取消（连接 15s / 等待响应头 20s / 无数据 30s 超时均按可重试失败处理；建连阶段取消经 `_cancelable` 立即生效，不等连接超时）、`component_installer.dart` `archive` 流式解压+成员白名单+原子切换+ffmpeg 冒烟、`component_manager.dart` 状态机/安装/校验/删除/迁移/镜像/日志 `<data_dir>/logs/components.log`），UI 在 `app/lib/features/components/`（`runtime_section.dart` 设置页「运行环境」区、`component_dialogs.dart` 确认/进度/结果弹窗与更改目录流程），`app/lib/core/app_version.dart` 为版本号唯一来源（`pyproject.toml`、`magic_fetch/__init__.py`、`app/pubspec.yaml`、`app_version.dart` 四处须一致，`tests/test_version.py` 与两个构建脚本都会校验）。ffmpeg 默认装在 `<data_dir>/tools/ffmpeg/<版本>/`（含 `ffmpeg.exe`/`ffprobe.exe`/`LICENSE.txt` 与上级 `installed.json`，根目录有 `.magic-fetch-tools.json` 标记）；sidecar 修复包装到 `<exe目录>/sidecar/`。sidecar 运行版本取自 `/api/health`（`SidecarManager.fetchVersion`），与 `appVersion` 不符时提示重新下载。下载地址仅允许 https（开发/E2E 例外：`http://127.0.0.1`/`localhost`）；镜像前缀为「前缀 + 原始完整 URL」拼接。
- v1.6 搜索会话与历史：`service/pending_tracks.py` 的 `PendingTrackStore` 在内存保存本轮搜索抓取结果（临时 ID 为 `-(2^52)` 起递减的保留负区间）；搜索不再直接写 `tracks`，只有在线试听成功（`StreamProxy.open_stream` 非 HEAD 且上游成功，先按原临时 ID 落库再写 `played_at`）或加入下载队列（`DownloadManager.create_tasks` 按原临时 ID 落库）才持久化；新搜索/`DELETE /api/search/session`（Flutter 离开搜索页时调用）/服务重启丢弃未持久化结果。`GET /api/library` 只返回 `played_at IS NOT NULL` 的在线试听曲目并按最近试听倒序；`DELETE /api/library/history` 清空 `played_at` 并删除无下载记录的曲目（不删本地文件/下载记录）。迁移 `0004_play_history.sql` 增加 `played_at` 并清理旧版仅搜索无下载记录的曲目；`tracks` 允许显式负 rowid 落库且不影响后续自增。注意 `PendingTrackStore` 定义了 `__len__`，空实例在布尔判断中为假值：判断是否已传入必须用 `is not None`，不要写 `pending_store or PendingTrackStore()`（会意外新建空 store 导致待定曲目丢失）。待定曲目落库后会以负 ID 长期留在 `tracks`/`downloads`，因此生产代码（`create_app`、`SearchService` 默认、CLI `search`）一律用 `PendingTrackStore.for_repository(repository)` 构造：按 `Repository.lowest_negative_track_id()`（tracks.id 与 downloads.track_id 的最小负值）在已落库的最小负 ID 之下续号；否则服务重启后新会话临时 ID 会与历史曲目撞号（旧下载记录被误显示到新行已下载，且 `DownloadManager._resolve_track` / `StreamProxy` 会先按 id 命中旧曲目而操作错对象）。测试可直接 `PendingTrackStore()` 从 `PENDING_ID_BASE - 1` 起分配。
- 启动性能：所有默认 `httpx.AsyncClient` 统一传 `verify=shared_ssl_context()`（`magic_fetch/tls.py`，进程级缓存一个 SSLContext，避免每个客户端各自加载 CA 证书——Windows 上 0.3s/个，启动时 11 个客户端约 3s）；`yt_dlp` 只在 `video/resolver.py` 的 `_default_extract` 内延迟导入（导入耗时约 0.5–0.8s）；新增默认 HTTP 客户端必须同样传 `verify=shared_ssl_context()`。Flutter 启动期（`AppStatus.starting`）不再整屏转圈：直接渲染主界面与侧栏，侧栏显示「本地服务启动中…」，就绪后 `_scheduleReadyRefresh` 统一刷新音源/历史/本地/下载/视频；搜索在服务未就绪时等待客户端就绪（`SearchController._waitForClient`，默认 8s 超时，`AppController(searchClientWaitTimeout:)` 可注入）；设置页在就绪时若未加载成功会自动重载；`SidecarManager._waitReady` 每 80ms ping 一次。
- 窗口外观（无边框自绘标题栏）：Windows runner 在 `Win32Window::Create` 里创建窗口后显式去掉 `WS_CAPTION`（Windows 会在 `CreateWindow` 内给重叠窗口自动补回，必须创建后再 `SetWindowLongPtr` + `SetWindowPos(...SWP_FRAMECHANGED)`），保留 `WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX` 以维持原生缩放/贴靠/阴影；`FlutterWindow` 注册 `magic_fetch/window` 方法通道（`minimize`/`toggleMaximize`/`close`/`startDrag`/`isMaximized`，并在 `WM_SIZE` 时回调 `maximizedChanged`）；无标题栏厚边框窗口的默认最大化范围是整块显示器（会盖住任务栏），`FlutterWindow::MessageHandler` 在 `WM_GETMINMAXINFO` 里按当前显示器 `rcWork` 显式设置 `ptMaxPosition`/`ptMaxSize`，保证是标准窗口最大化（任务栏可见）。Flutter 侧 `core/window_chrome.dart`（`WindowChrome`，测试无原生实现时静默忽略）+ `features/window/window_title_bar.dart`（内容列顶部 36px 拖动条与最小化/最大化/还原/关闭按钮，悬停灰色/关闭红色带 140ms 过渡；侧栏品牌行同样可拖动、双击最大化）。runner 的 C++ 注释保持 ASCII（`/W4 /WX` 且未开 `/utf-8`）。
- 业务层只依赖 `MusicSource` 抽象，不直接依赖具体站点 HTTP；站点差异封装在适配器内。
- 视频导出：`VideoExportManager` 只依赖 `VideoUrlNormalizer`、`VideoResolver`、`MediaToolchain`、`MediaStreamDownloader` 抽象，按任务 `format` 分派到 `AudioExportPipeline`/`VideoExportPipeline`；yt-dlp 只在 `YtDlpVideoResolver` 内、ffmpeg 只在 `SystemMediaToolchain` 内调用。任务状态 `pending → resolving → downloading → transcoding → done`（失败 `failed`、取消 `cancelled`），重启时把中断中的任务置 `failed`。批量任务仅 MP4：多 P/合集解析为 `ResolvedPlaylist`，`create_batch` 复用已有记录、新任务同一 `batch_id` 且 `batch_index` 从 1 起；`POST /api/video/exports/batch/{batch_id}/cancel` 取消批次内未完成任务；`DELETE /api/video/exports/{id}?delete_file=0|1` 删除导出记录（活跃任务先取消并清理临时文件，可选同时删除本地文件），`POST /api/video/exports/cleanup` 清理失败/已取消/已完成但本地文件不存在的记录（不删除本地文件，返回 `{"removed": n}`）。
- 各平台免费判定口径与接口细节见设计文档 §4.1；拿不准一律置 `playable/downloadable=False` 并写中文 `unavailable_reason`。
- 品牌与命名已彻底改为 **magic-fetch / magic_fetch**（Python 包 `magic_fetch/`、Flutter 包 `magic_fetch_app`、GitHub 仓库 `Tsuki11111/magic-fetch`、exe `magic-fetch.exe`、sidecar `magic-fetch-server.exe`、绿色包 `magic-fetch-windows-x64.zip`）：侧栏 `magic·fetch`、`BINARY_NAME=magic-fetch`；请求头 `X-Magic-Fetch-Token`（服务端兼容旧 `X-Music-Fetch-Token`）；环境变量 `MAGIC_FETCH_*`（Python 与 Flutter 均兼容读取旧 `MUSIC_FETCH_*`，新变量优先）。默认数据目录 `%LOCALAPPDATA%\magic-fetch`，`sidecar_manager.dart` 在 `SidecarManager.start()` 时（仅默认目录，即未传构造参数且未设置 `MAGIC_FETCH_DATA_DIR`/旧变量）把旧 `%LOCALAPPDATA%\music-fetch` 迁移过来（构造对象本身不产生副作用，测试安全）；exe 图标 `app/windows/runner/resources/app_icon.ico`（16–256 多尺寸、圆角、已裁掉源图水印）。

## 与默认习惯不同的约定

- 语言：注释、文档、提交信息用中文；代码标识符用英文。
- 目录组织：按业务概念划分（如 `sources/`、`library/`、`download/`），不按类型堆砌。
- 提交信息：`feat|fix|refactor|test|docs|chore: 中文描述`。

## 测试与环境

- 开发库 `data/music.db`、测试库 `data/music_test.db`，跑测试一律连测试库。
- 源适配器测试用 mock HTTP/fixture，不访问真实站点。
- Flutter 桌面端需安装 Flutter SDK 与 Visual Studio 的 C++ 桌面开发组件才能构建验证。

## 环境变量

- 根目录维护 `.env`（真实值，禁止提交）与 `.env.example`（键名 + 占位值）；下载目录、数据库路径、可选 API Key（如 Jamendo `client_id`）从环境变量读取。`MAGIC_FETCH_FFMPEG` / `MAGIC_FETCH_FFPROBE` 可覆盖 ffmpeg/ffprobe 可执行文件路径；未设置时依次取 `<data_dir>/runtime.json` 的托管路径（应用内下载的 ffmpeg 套件）与 `PATH`。
- `.gitignore` 必须包含 `.env` 与 `data/`。

## 边界：这些事动手前先问我

- 改数据库 schema、删列、跑迁移脚本
- 改 CI、部署脚本、Dockerfile、升级依赖大版本
- 删除或修改公共 API 契约（含 `MusicSource` 接口）
- 涉及密钥、支付、用户隐私数据的代码
- 引入新依赖（先说明理由和一两个替代方案）

## 需求与设计门禁（新功能 / 大改）

必须按顺序走完，不得跳步：需求分析（联网调研）→ 评审并定稿 `docs/requirements.md` → 方案调研（2~3 候选方案及取舍，由我敲定）→ 写设计文档 `docs/design/NNNN-*.md` → 全部确认后才编码。
需求或方案要变时先停下重新对齐，不擅自改方向。小改动（bug 修复、文案、样式微调）不走此流程。

## 工作方式：小步迭代

- 一次只推进一个工作项，交付并验证一个可运行增量后再做下一个。
- DoD：测试通过 + 新逻辑有测试 + lint/类型检查无新增问题 + 改动不超范围。
- 每个增量汇报三件事：做了什么、怎么验证的、剩什么风险或待办。
- 范围外问题记入 `BACKLOG.md`，不顺手修；需求有多个合理解释时列选项让我选。

## 文档地图

- `README.md`：项目是什么、怎么跑。
- `BACKLOG.md`：当前状态与待办，每次会话先读。
- `docs/requirements.md`：定稿需求与 AC。
- `docs/design/NNNN-*.md`：功能设计；`docs/architecture.md`：模块与数据流；`docs/adr/NNNN-*.md`：重大决策。

## 环境坑

- Windows 11 + Git Bash，工作区路径含中文，命令与路径要加引号并注意 UTF-8。
- Python 3.12 可用；**Flutter SDK 已装在 `D:\flutter-sdk\flutter`（不在 PATH，命令用 `/d/flutter-sdk/flutter/bin/flutter`）**；Flutter 3.50 模板改用 `material_ui` 包（`package:material_ui/material_ui.dart`，旧的 `package:flutter/material.dart` 已弃用）；Material 自带 `SearchController`，导入本项目 `SearchController` 时需 `hide SearchController`。
- 国内镜像：Flutter 命令前设置 `PUB_HOSTED_URL=https://pub.flutter-io.cn`、`FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`（不设时 pub get 会卡很久）。
- Visual Studio Build Tools 2022（C++ 桌面工作负载）已于 2026-12-20 通过 winget 安装，`flutter doctor` 显示 Windows 桌面构建可用（maven.google.com / github.com 网络检测仍会报超时，不影响 Windows 构建）。
- 开发模式运行 Flutter 应用可用 `MAGIC_FETCH_SIDECAR_CMD`（如 `"<venv>/python.exe" -m magic_fetch serve`，支持双引号包路径）+ `MAGIC_FETCH_SIDECAR_CWD`（magic-fetch 根目录）；发布版自动使用 `<exe目录>\sidecar\magic-fetch-server.exe`。
- **Flutter Windows 构建不能直接在工作区中文路径下进行**：MSBuild 自定义生成读取 `app.dill` 时会把中文路径转乱码（`Unable to read file`）；CMake 还会把目录联接（junction）解析回真实中文路径，所以联接无效。`scripts/build_windows.ps1` 的做法是：路径含非 ASCII 时把 `app/` 复制到 `%TEMP%\magic-fetch-build\app` 构建再拷回 `app/build/windows/x64/runner/Release`。手工构建同理（robocopy 后 `flutter build windows --release`）。
- PyInstaller `--windowed` 的 sidecar 没有控制台，排障看 `<data_dir>/logs/sidecar.log`；`packaging/server.spec` 的 `datas` 必须包含 `magic_fetch/library/migrations`，否则启动报 `no such table: downloads`。
- **Flutter 用 `Process.start` 拉起 sidecar 后必须持续消费 stdout/stderr**（`SidecarManager._attachOutputDrain`）：不读管道会写满阻塞子进程事件循环，表现为搜索后 sidecar 无响应；控制台尾部同时作为失败页日志兜底。
- `scripts/build_windows.ps1`、`scripts/build_components.ps1` 与 `scripts/copy_vc_runtime.ps1` 需保留 UTF-8 BOM（PowerShell 5.1 才能正确解析中文）；脚本输出中文在重定向日志里可能显示乱码，不影响执行；PS 5.1 下 `$ErrorActionPreference = "Stop"` 时调用会写 stderr 的原生命令（如 curl 进度）并重定向 `*>` 会被当成终止错误（NativeCommandError），`build_components.ps1` 用 `curl -sS` 且调用期间临时 `Continue`。`build_components.ps1` 首次运行需下载约 205MB 的上游 ffmpeg 压缩包到 `dist/components/cache/`（哈希相符则复用）；本机直连 GitHub Release 仅约 10KB/s，可手动多连接下载到该缓存路径或走系统代理，之后脚本直接复用缓存。
- Flutter 启动 sidecar 时传 `--parent-pid`，Python 端父进程看门狗每 0.5s 检查父进程，应用退出/崩溃后 sidecar 自动退出（`parent_watch.py`）；正常退出时 `SidecarManager.dispose` 也会直接 kill 子进程，不会留孤儿服务。
- 测试里 `AppController(autoStart: false, audioBackend: FakeAudioBackend())` + `attachClientForTest(ApiClient(..., httpClient: MockClient(...)))` 即可脱离真实 sidecar；组件测试里不要用 `pumpAndSettle` 等待下载轮询（定时器不会停）。
- Internet Archive / Openverse 本机网络不可达；Audius、ccMixter、网易云、QQ 音乐、酷狗、酷我、咪咕搜索可达；Jamendo 需免费 `client_id`。QQ 音乐搜索旧域名 `c.y.qq.com/soso/fcgi-bin/client_search_cp` 已于 2026-12-27 实测返回 HTTP 500 空响应，适配器主用 `shc.y.qq.com` 同名接口（结构一致），失败时回退 `u.y.qq.com`/`u6.y.qq.com` 的 `musicu.fcg` 网关（`DoSearchForQQMusicDesktop`，会被 IP 间歇风控 `req.code=2001` 或 `is_filter` 非 0 的假空结果）。
- **ffmpeg 封装输出的临时文件以 `.part` 结尾时必须显式 `-f mp4`**，否则 ffmpeg 无法按扩展名推断容器格式，报 `Error opening output files: Invalid argument`。
- 视频导出优先用托管 ffmpeg（设置页「运行环境」下载到 `<data_dir>/tools/ffmpeg/<版本>/`，`runtime.json` 记录 `managed_ffmpeg/managed_ffprobe`），其次系统 `ffmpeg`/`ffprobe`（PATH）；都没有时 `/api/video/tools` 返回 `ready=false` 与中文提示，「视频」页显示横幅（可点「下载 ffmpeg」）并禁用导出，创建任务返回 409 `FFMPEG_NOT_AVAILABLE`。ffmpeg 套件不内嵌在绿色包里，由用户触发从 GitHub Release 资产下载（GPL 合规，随附 `LICENSE.txt`）。
- 内置清单 `app/lib/core/components/component_manifest.g.dart` 由 `scripts/build_components.ps1` 生成、随发布提交，勿手工改；构建脚本与其调用的 `scripts/build_components.py` 锁定上游 `BtbN/FFmpeg-Builds` tag `autobuild-2026-11-30-12-45` 的 `ffmpeg-N-129410-g7deb6639f9-win64-gpl.zip`（205,975,192 字节，SHA-256 `18fbb8bf7aea6afd9defd850778e71f5944131b7cab49f5e32931fe8826a3822`）与重打包三文件 `ffmpeg.exe`/`ffprobe.exe`/`LICENSE.txt`；升级时同步改 `scripts/build_components.ps1` 顶部常量并重新生成清单。改代码后若未重新打包，清单指向的 Release 资产可能尚无（发版时同一 Release 上传 `magic-fetch-windows-x64.zip`、`magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip`、`magic-fetch-server-windows-x64-<Version>.zip`，清单 SHA-256 必须与实际上传一致）。清单为空占位时下载按钮禁用并提示「当前版本未内置组件清单」。新增直接依赖：`archive`（流式解压 zip）、`crypto`（流式 SHA-256）、`ffi`（调 kernel32，未引入 `win32` 包）。
- 组件测试注意：`TestWidgetsFlutterBinding` 会把 `HttpOverrides.global` 换成假 HTTP（返回 400），widget 测试里要真实回环 HTTP 必须用 `app/test/core/components/component_test_helpers.dart` 的 `createRealHttpClient()`（`HttpOverrides.runWithHttpOverrides`）；`ComponentManager` 测试用 `createTempComponentManager`（注入假冒烟 runner、`runInstallerInIsolate: false`）；涉及 `LinearProgressIndicator` 等无限动画或真实 IO 时用 `pumpUntil` 且尽量 `tester.runAsync`，不要 `pumpAndSettle`；`file_selector` 的 Windows `getDirectoryPath` 是 FFI 无法 mock，目录选择通过 `DirectoryPicker` 注入。
- Flutter Windows 构建时 `audioplayers_windows` 的 CMake 会从 `https://dist.nuget.org/win-x86-commandline/v6.5.0/nuget.exe` 下载 nuget.exe 到 `%TEMP%\magic-fetch-build\app\build\windows\x64\_deps\nuget-subbuild\nuget-populate-prefix\src\nuget.exe` 并校验 SHA256 `d5fce5185de92b7356ea9264b997a620e35c6f6c3c061e471e0dc3a84b3d74fd`；本机访问 dist.nuget.org 不稳定（会卡在 Building Windows application... 很久后哈希不符）。可从 `https://api.nuget.org/v3-flatcontainer/nuget.commandline/6.5.0/nuget.commandline.6.5.0.nupkg`（下载快）解压 `tools/NuGet.exe`（SHA256 相同）预置到该路径，再在临时目录手动跑 `flutter pub get` + `flutter build windows --release`，把 `Release` 拷回 `app/build/windows/x64/runner/Release`、拷入 sidecar 并 `Compress-Archive`（`scripts/build_windows.ps1` 每次会清空临时目录，无法直接预置）。
- 绿色包必须在根目录自带 VC++ 运行时 DLL：`magic-fetch.exe`、`audioplayers_windows_plugin.dll`、`file_selector_windows_plugin.dll` 导入 `MSVCP140.dll`/`VCRUNTIME140.dll`/`VCRUNTIME140_1.dll`，`dartjni.dll` 导入 `VCRUNTIME140.dll`（`flutter_windows.dll` 不依赖 VC 运行时；sidecar 的 `_internal` 由 PyInstaller 自带 `VCRUNTIME140.dll`/`VCRUNTIME140_1.dll`）。`scripts/copy_vc_runtime.ps1` 用 vswhere / VS 安装目录定位 `VC\Redist\MSVC\<版本>\x64\Microsoft.VC143.CRT` 并复制这三个 DLL，由 `scripts/build_windows.ps1` 第 4 步调用；缺它们时干净 Windows 会报「找不到 MSVCP140.dll / VCRUNTIME140.dll / VCRUNTIME140_1.dll」。
- PyInstaller 打包 yt-dlp 必须在 `packaging/server.spec` 的 `hiddenimports` 里 `collect_submodules("yt_dlp")`（提取器按模块名动态加载）；加入后 sidecar 约 38MB、zip 约 34MB。
- yt-dlp 固定在 `2026.12.12`，选项里禁止出现 cookies/cookiesfrombrowser/cookiefile/账号参数；音视频下载地址域名白名单在 `video/downloader.py`（`bilivideo.com`/`bilivideo.cn`/`akamaized.net`/`acgvideo.com`/`mountaintoys.cn`，其中 `mountaintoys.cn` 是 B 站自有 PCDN 域名）。选流函数在 `pipelines.py`：候选视频流按 `(min(w,h), w*h, AVC 优先, 码率)` 降序、音轨按码率降序，各自取第一条白名单内的流，最高画质/码率落在未知 CDN 上时回退到较低档白名单流；全部不在白名单内才失败。视频流只收 avc1/hev1/hvc1（忽略 av01/FLV），ffmpeg 用 `-c copy` 合并，HEVC 加 `-tag:v hvc1`，产物经 `inspect_mp4` 校验（恰好一条 H.264/HEVC 视频流 + 一条 AAC 音轨 + 时长误差 ≤1000ms）。
- Flutter 测试注意：存在活跃导出任务（pending/resolving/downloading/transcoding）时控制器会起 600ms 轮询定时器，组件测试不要用 `pumpAndSettle` 等它结束，用 `pump(Duration)` 并在结束前让任务进入终态或调用 `app.dispose`。
- UI 主题集中在 `app/lib/theme/app_theme.dart`（`AppPalette` 调色板 `ThemeExtension` + `buildAppTheme`）：简约蓝白粉风格，蓝色用于主操作/激活项/进度，粉色只用于正在播放/已选中/徽标等强调，白色画布配浅灰蓝面板；`app/lib/app.dart` 的 `AppSidebar` 为 224px 浅色侧栏，`PlayerBar` 只占右侧内容列底部。五个页面统一 `Center + ConstrainedBox(maxWidth: 1040)` 保持切换时左边缘对齐；页面颜色统一从 `AppPalette.of(context)` 取，不要直接拿 `scheme.primary` 当文字色（深色主题下实心蓝与文字蓝不同）。给按钮/标签/导航设置自定义 `TextStyle` 时要基于 `textTheme`（`text.labelLarge` 等）保留 `fontFamily`，否则测试环境会落到 Ahem 字体显示成方块。
- 中文字体：`ThemeData` 显式设置 `fontFamily: 'Microsoft YaHei UI'` + `fontFamilyFallback: ['Microsoft YaHei', 'Segoe UI', 'sans-serif']`。不指定时 Flutter Windows 的中文回退字体会落到黑体/Noto 一类，字形观感与 Windows 界面不一致（标题偏细、笔画显得异常）。
- 打开本地目录由 Flutter 端 `app/lib/core/folder_opener.dart` 的 `FolderOpener`/`WindowsFolderOpener` 负责（`explorer.exe` 打开目录、`explorer.exe /select, <文件>` 定位文件）；`AppController` 构造可注入 `folderOpener`，组件测试用 `FakeFolderOpener`；历史页与视频页已完成导出记录的「在本地目录打开」按钮都走 `revealFile` 定位文件。删除下载/导出文件按数据库记录里的 `file_path` 执行，不校验当前下载目录。
- 「本地」页在 Flutter 端扫描下载目录（`core/local_music_scanner.dart` 的 `LocalMusicScanner`/`IoLocalMusicScanner`，测试用 `FakeLocalMusicScanner`），只通过 `GET /api/settings` 取当前 `download_dir`；只列顶层目录、不递归子目录。
- 播放性能：audioplayers 6.8.1 默认 `FramePositionUpdater` 每帧经平台通道查询进度（约 60 次/秒），`AudioplayersBackend` 构造时改用 `TimerPositionUpdater`（250ms）；`PlayerController` 对重复的进度/时长/播放状态事件不重复通知。搜索/历史/本地页用 `context.select<PlayerController, PlaybackSelection>` 只订阅「当前曲目 + 播放状态」，进度变化只刷新底部 `PlayerBar`，不要在列表页用 `context.watch<PlayerController>()`。
- 单实例：`app/windows/runner/main.cpp` 在创建窗口前用命名互斥量 `Local\MagicFetchApp_SingleInstance` 检查，第二实例会尝试 `FindWindowW` 激活/恢复已有窗口（按窗口类 `FLUTTER_RUNNER_WIN32_WINDOW` + 标题 `magic-fetch`）后直接退出，不会拉起第二个 sidecar；进程退出时系统自动释放互斥量。runner 使用 `/W4 /WX` 且未开 `/utf-8`，`main.cpp` 新增注释保持 ASCII，改 runner 后需重新执行构建脚本。
