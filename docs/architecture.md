# 架构说明

> 细节见 `docs/design/0001-mvp-architecture.md`；本文只登记模块职责、依赖方向与数据流，避免重复。

## 模块与职责

### Python 端（`magic_fetch/`）

| 模块 | 职责 |
| --- | --- |
| `domain/` | 领域模型：`Track`、`StreamInfo`、`DownloadInfo`、`MusicSource` 抽象、`SourceError` 体系 |
| `sources/` | 7 个内置适配器（`audius`、`ccmixter`、`netease`、`qqmusic`、`kugou`、`kuwo`、`migu`）、`HttpSource` 基类（限速/重试/超时）、`registry.py`；P1 外部插件加载 |
| `library/` | SQLite `Repository` 与迁移脚本（`tracks`（含 v1.6 `played_at` 试听时间）、`downloads`、`settings`、`source_configs`、`video_exports`、`schema_migrations`）；历史查询只取 `played_at` 非空曲目并按最近试听倒序；`clear_history()` 清空试听记录并删除无下载记录的曲目 |
| `download/` | `DownloadManager`（单工作协程队列、进度、取消、重试、启动恢复）与 `filename.py` 文件名清洗/防穿越 |
| `streaming/` | `StreamProxy`：直链缓存与过期余量、Range 透传、上游 401/403/404/410 时重解析一次并重试；在线试听成功拉流（非 HEAD）时把待定搜索曲目按原临时 ID 落库并写 `played_at`（`service/pending_tracks.py` 与搜索/下载共享待定会话） |
| `video/` | B 站视频导出：`url.py`（BV/av/链接/b23 短链/多 P/合集链接规范化与拒绝规则）、`resolver.py`（yt-dlp 匿名解析单条视频流+音轨候选、多 P/公开合集 flat 列表，无 Cookie 选项）、`downloader.py`（`MediaStreamDownloader` httpx 流式下载视频流/音轨、域名白名单、重试、取消）、`tools.py`（`SystemMediaToolchain(data_dir=...)` 每次动态解析工具路径：显式参数/环境变量 → `<data_dir>/runtime.json` 的 `managed_ffmpeg`/`managed_ffprobe` → PATH，`status()` 返回来源 `env`/`managed`/`path`、路径与 `ffprobe_version`；无损封装 m4a / 合并 mp4、产物校验）、`pipelines.py`（`AudioExportPipeline` / `VideoExportPipeline` 选流→下载→封装/合并→校验）、`manager.py`（`VideoExportManager` 单工作协程按 `format` 分派、批量创建/整批取消/重试/复用/删除文件/启动恢复） |
| `service/` | FastAPI 应用（`app.py`）：token 鉴权、路由、DTO（`schemas.py`）、统一错误体、搜索/历史/音源/视频服务（`video_service.py`）；`pending_tracks.py` 为搜索结果的内存待定会话（`PendingTrackStore`，临时负 ID，仅在线试听成功或加入下载队列时按原 ID 落库，并以 `for_repository` 从库中最小已落库负 ID 之下续号避免重启撞号；`DELETE /api/search/session` 丢弃本轮未持久化结果）；`DELETE /api/library/history` 清空试听历史并清理未下载且无下载记录的曲目 |
| `cli/` | `serve`、`search`、`download`、`video`、`sources`、`init-db` 命令入口 |

### Flutter 端（`app/lib/`）

| 模块 | 职责 |
| --- | --- |
| `core/` | `ApiClient`、数据模型（`models.dart`）、`WindowChrome`（`window_chrome.dart`，无边框窗口的 `magic_fetch/window` 通道：最小化/最大化/关闭/拖动）、`SidecarManager`（探测端口/拉起/健康检查/自动重启/清理/`fetchVersion` 读 `/api/health` 版本）、`AudioBackend`（封装 audioplayers）、`FolderOpener`（资源管理器打开目录/定位文件）、`LocalMusicScanner`（扫描下载目录音频文件）、`AppController`（状态与控制器装配，含 `repairSidecar()`）、`app_version.dart`（版本号唯一来源）；`core/components/`：运行环境组件管理（`component_manifest.dart` 清单/URL 白名单/镜像校验 + 生成的 `component_manifest.g.dart`、`component_config.dart` `RuntimeConfigStore`/`InstalledCredential`/`WindowsDiskProbe`/目录校验、`component_downloader.dart` 流式下载与 sha256、`component_installer.dart` 安全解压/原子切换/冒烟、`component_manager.dart` 状态机/安装/校验/删除/迁移/镜像/日志） |
| `features/search/` | 搜索页与 `SearchController`（聚合结果、来源筛选、默认每行最右「下载」按钮单曲入队、列表上方「多选」开关进入多选模式（复选框 + 选中条，下载所选入队后自动退出）、失败源提示；离开搜索页调用 `endSession` 清空服务端待定会话） |
| `features/library/` | 历史页与 `LibraryController`（只展示在线试听过的曲目，本地搜索、筛选、分页、清空历史（带确认）、在本地目录打开、删除本地文件） |
| `features/local/` | 「本地」页与 `LocalMusicController`（读取当前下载目录、扫描音频文件、本地播放、在本地目录打开、刷新） |
| `features/downloads/` | `DownloadController`（创建/重试/取消，活跃时每 600ms 轮询，结束后通知搜索/历史刷新） |
| `features/player/` | `PlayerController` + `PlayerBar`（本地文件优先、代理流试听、队列/进度/音量；进度每 250ms 查询一次，列表页只订阅当前曲目与播放状态） |
| `features/video/` | 视频页与 `VideoController`（ffmpeg 工具检测、URL 解析预览单条/多 P/合集、创建 m4a/mp4 单条导出或 mp4 批量导出、活跃时每 600ms 轮询、取消/整批取消/重试/在本地目录打开、删除本地文件；ffmpeg 缺失横幅支持直接「下载 ffmpeg」） |
| `features/components/` | 设置页「运行环境」区（`runtime_section.dart`：组件安装目录、ffmpeg 套件、sidecar 本地服务状态/下载/更多操作、下载镜像设置）与确认/进度/结果弹窗、选择目录与迁移确认（`component_dialogs.dart`） |
| `features/settings/` | 设置页（下载目录选择/打开本地目录、数据目录展示/打开本地目录、运行环境区、音源启停、免责声明） |
| `features/window/` | `WindowTitleBar`：无边框窗口的自定义标题栏（拖动/双击最大化 + 最小化/最大化/还原/关闭按钮，悬停底色与渐变过渡） |

## 依赖方向

- Flutter：页面 → Controller → `ApiClient` → HTTP；不直接访问 SQLite。
- Python：FastAPI 路由 → 服务层 → 领域抽象 + Repository + 下载/流模块；适配器 → 领域模型 + `HttpSource`。
- 服务层只通过 `MusicSource` 抽象与注册表使用适配器，不依赖具体适配器内部实现。
- 外部 HTTP 调用只经 `HttpSource` 与流代理发出，业务层不直接发请求。
- 视频导出：`VideoExportManager` 只依赖 `VideoUrlNormalizer`、`VideoResolver`（yt-dlp 封在 `YtDlpVideoResolver` 内）、`MediaToolchain`（ffmpeg/ffprobe 路径解析与调用封在 `SystemMediaToolchain` 内）与 `MediaStreamDownloader` 四个组件，管理器和下载器不直接调用 yt-dlp 或 ffmpeg；具体导出步骤封装在 `ExportPipeline` 策略（`AudioExportPipeline`/`VideoExportPipeline`）中。
- 运行环境组件（v1.7）：Flutter 端 `ComponentManager` 只依赖 `dart:io`/`archive`/`crypto`/`ffi` 与注入的 `DiskProbe`/`FolderOpener`/`HttpClient` 工厂，不依赖 sidecar（sidecar 损坏时仍可修复）；它写入 `<data_dir>/runtime.json` 的托管路径供 Python 端 `SystemMediaToolchain` 读取，双方只通过该文件契约交互。安装流程：候选 URL（原始地址 + 可选镜像前缀）→ 流式下载到 `.staging/*.part`（字节数上限 + SHA-256）→ 后台 isolate 解压（逐条成员白名单/大小上限/禁止符号链接与路径穿越）→ ffmpeg 冒烟 → 原子替换；sidecar 包安装到 `<exe目录>/sidecar/`，由 `AppController.repairSidecar()` 先停服务、安装后重启。

## 数据流

1. **搜索**：Flutter `GET /api/search` → `SearchService` 并发调用已启用源（单源超时 8s，失败隔离）→ 新曲目只存入内存待定会话并分配保留负区间临时 ID（库中已有曲目复用原记录；重启后从历史最小负 ID 之下续号，不与已落库负 ID 撞号），**不写 SQLite** → 返回 `items` + `failures`；新搜索覆盖上一轮会话，`DELETE /api/search/session`（前端离开搜索页）丢弃未持久化结果；服务重启内存自然清空。
2. **试听**：Flutter 播放 `GET /api/stream/{track_id}?token=...` → 库中无此曲目时只读待定会话 → `StreamProxy` 解析/复用直链并向上游拉流（透传 Range、过期重解析一次）→ 非 HEAD 且成功打开后按原临时 ID 落库并写 `played_at`（在线试听历史）→ 分块回传；本地文件播放不经过该接口，不计入历史。
3. **下载**：Flutter `POST /api/downloads`（单曲或批量）→ `DownloadManager` 解析 track_ids（待定会话中的临时曲目按原 ID 落库）→ 队列 → 解析下载地址 → 写 `.part` → 原子改名 → 更新 `downloads`。
4. **本地播放**：历史 DTO 带 `local_path` → Flutter 用 `DeviceFileSource` 播放本地文件；「本地」页扫描当前下载目录，文件名解析后同样经 `PlayerController` 本地播放。
5. **历史与清空**：`GET /api/library` 只返回 `played_at` 非空的曲目（按最近试听倒序，保留关键词/来源/下载状态筛选与分页）；`DELETE /api/library/history` 清空试听记录并删除未下载且无下载记录的曲目（不删本地文件、导出文件与下载记录）；Flutter 切到历史页时刷新列表。
6. **视频导出（m4a / mp4 / 批量）**：Flutter `POST /api/video/exports`（`format=m4a|mp4`）或 `POST /api/video/exports/batch`（仅 mp4，多 P/公开合集，≤50 项）→ `VideoExportManager` 队列按任务 `format` 分派到 `AudioExportPipeline` / `VideoExportPipeline`：规范化 URL（b23 短链跟随跳转）→ yt-dlp 匿名解析元数据/流候选（视频流按分辨率 → AVC 优先 → 码率排序）→ httpx 下载到 `<data_dir>/tmp/video-export/<id>/`（视频流/音轨域名白名单，各自可回退）→ ffmpeg（托管优先，其次 PATH）无损封装 `.m4a` 或合并 `.mp4`（写 `.part` 后原子改名到下载目录）→ ffprobe 校验（m4a 仅 AAC 音频流；mp4 恰好一条 H.264/HEVC 视频流 + 一条 AAC 音轨且时长误差 ≤1s）→ 更新 `video_exports`；`POST /api/video/exports/batch/{batch_id}/cancel` 取消批次内未完成任务；`DELETE /api/video/exports/{export_id}?delete_file=0|1` 删除导出记录（进行中任务先取消，可选同时删除本地文件）；`POST /api/video/exports/cleanup` 清理失败、已取消及已完成但本地文件不存在的记录；`GET /api/video/tools` 探测 ffmpeg/ffprobe。
7. **运行环境自助下载与修复（v1.7）**：设置页「运行环境」或视频页横幅点击下载 → `ComponentManager` 读内置清单 → `ComponentDownloader` 从 GitHub Release（或镜像前缀）下载并校验 → `ComponentInstaller` 解压与冒烟 → 写 `runtime.json`（ffmpeg）或替换 `<exe目录>/sidecar/` 后重启服务（sidecar）→ `AppController` 收到 `onChanged` 刷新 `/api/video/tools`；`/api/video/tools` 的 `ffmpeg_source/ffprobe_source` 即时反映 `managed`。
