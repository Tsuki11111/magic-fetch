# 架构说明

> 细节见 `docs/design/0001-mvp-architecture.md`；本文只登记模块职责、依赖方向与数据流，避免重复。

## 模块与职责

### Python 端（`music_fetch/`）

| 模块 | 职责 |
| --- | --- |
| `domain/` | 领域模型：`Track`、`StreamInfo`、`DownloadInfo`、`MusicSource` 抽象、`SourceError` 体系 |
| `sources/` | 7 个内置适配器（`audius`、`ccmixter`、`netease`、`qqmusic`、`kugou`、`kuwo`、`migu`）、`HttpSource` 基类（限速/重试/超时）、`registry.py`；P1 外部插件加载 |
| `library/` | SQLite `Repository` 与迁移脚本（`tracks`、`downloads`、`settings`、`source_configs`、`video_exports`、`schema_migrations`） |
| `download/` | `DownloadManager`（单工作协程队列、进度、取消、重试、启动恢复）与 `filename.py` 文件名清洗/防穿越 |
| `streaming/` | `StreamProxy`：直链缓存与过期余量、Range 透传、上游 401/403/404/410 时重解析一次并重试 |
| `video/` | B 站视频导出：`url.py`（BV/av/链接/b23 短链/多 P/合集链接规范化与拒绝规则）、`resolver.py`（yt-dlp 匿名解析单条视频流+音轨候选、多 P/公开合集 flat 列表，无 Cookie 选项）、`downloader.py`（`MediaStreamDownloader` httpx 流式下载视频流/音轨、域名白名单、重试、取消）、`tools.py`（系统 ffmpeg/ffprobe 探测、无损封装 m4a / 合并 mp4、产物校验）、`pipelines.py`（`AudioExportPipeline` / `VideoExportPipeline` 选流→下载→封装/合并→校验）、`manager.py`（`VideoExportManager` 单工作协程按 `format` 分派、批量创建/整批取消/重试/复用/删除文件/启动恢复） |
| `service/` | FastAPI 应用（`app.py`）：token 鉴权、路由、DTO（`schemas.py`）、统一错误体、搜索/曲库/音源/视频服务（`video_service.py`） |
| `cli/` | `serve`、`search`、`download`、`video`、`sources`、`init-db` 命令入口 |

### Flutter 端（`app/lib/`）

| 模块 | 职责 |
| --- | --- |
| `core/` | `ApiClient`、数据模型（`models.dart`）、`SidecarManager`（探测端口/拉起/健康检查/自动重启/清理）、`AudioBackend`（封装 audioplayers）、`FolderOpener`（资源管理器打开目录/定位文件）、`LocalMusicScanner`（扫描下载目录音频文件）、`AppController`（状态与控制器装配） |
| `features/search/` | 搜索页与 `SearchController`（聚合结果、来源筛选、勾选下载、失败源提示、勾选试听） |
| `features/library/` | 曲库页与 `LibraryController`（本地搜索、筛选、分页、在本地目录打开、删除本地文件） |
| `features/local/` | 「本地」页与 `LocalMusicController`（读取当前下载目录、扫描音频文件、本地播放、在本地目录打开、刷新） |
| `features/downloads/` | `DownloadController`（创建/重试/取消，活跃时每 600ms 轮询，结束后通知搜索/曲库刷新） |
| `features/player/` | `PlayerController` + `PlayerBar`（本地文件优先、代理流试听、队列/进度/音量；进度每 250ms 查询一次，列表页只订阅当前曲目与播放状态） |
| `features/video/` | 视频页与 `VideoController`（ffmpeg 工具检测、URL 解析预览单条/多 P/合集、创建 m4a/mp4 单条导出或 mp4 批量导出、活跃时每 600ms 轮询、取消/整批取消/重试/在本地目录打开、删除本地文件） |
| `features/settings/` | 设置页（下载目录选择/打开本地目录、数据目录、音源启停、免责声明） |

## 依赖方向

- Flutter：页面 → Controller → `ApiClient` → HTTP；不直接访问 SQLite。
- Python：FastAPI 路由 → 服务层 → 领域抽象 + Repository + 下载/流模块；适配器 → 领域模型 + `HttpSource`。
- 服务层只通过 `MusicSource` 抽象与注册表使用适配器，不依赖具体适配器内部实现。
- 外部 HTTP 调用只经 `HttpSource` 与流代理发出，业务层不直接发请求。
- 视频导出：`VideoExportManager` 只依赖 `VideoUrlNormalizer`、`VideoResolver`（yt-dlp 封在 `YtDlpVideoResolver` 内）、`MediaToolchain`（系统 ffmpeg/ffprobe 封在 `SystemMediaToolchain` 内）与 `MediaStreamDownloader` 四个组件，管理器和下载器不直接调用 yt-dlp 或 ffmpeg；具体导出步骤封装在 `ExportPipeline` 策略（`AudioExportPipeline`/`VideoExportPipeline`）中。

## 数据流

1. **搜索**：Flutter `GET /api/search` → `SearchService` 并发调用已启用源（单源超时 8s，失败隔离）→ upsert `tracks` → 返回 `items` + `failures`。
2. **试听**：Flutter 播放 `GET /api/stream/{track_id}?token=...` → `StreamCache` 解析/复用 → 带适配器请求头向上游拉流（透传 Range、过期重解析一次）→ 分块回传。
3. **下载**：Flutter `POST /api/downloads` → `DownloadManager` 队列 → 解析下载地址 → 写 `.part` → 原子改名 → 更新 `downloads`。
4. **本地播放**：曲库 DTO 带 `local_path` → Flutter 用 `DeviceFileSource` 播放本地文件；「本地」页扫描当前下载目录，文件名解析后同样经 `PlayerController` 本地播放。
5. **视频导出（m4a / mp4 / 批量）**：Flutter `POST /api/video/exports`（`format=m4a|mp4`）或 `POST /api/video/exports/batch`（仅 mp4，多 P/公开合集，≤50 项）→ `VideoExportManager` 队列按任务 `format` 分派到 `AudioExportPipeline` / `VideoExportPipeline`：规范化 URL（b23 短链跟随跳转）→ yt-dlp 匿名解析元数据/流候选（视频流按分辨率 → AVC 优先 → 码率排序）→ httpx 下载到 `<data_dir>/tmp/video-export/<id>/`（视频流/音轨域名白名单，各自可回退）→ 系统 ffmpeg 无损封装 `.m4a` 或合并 `.mp4`（写 `.part` 后原子改名到下载目录）→ ffprobe 校验（m4a 仅 AAC 音频流；mp4 恰好一条 H.264/HEVC 视频流 + 一条 AAC 音轨且时长误差 ≤1s）→ 更新 `video_exports`；`POST /api/video/exports/batch/{batch_id}/cancel` 取消批次内未完成任务；`DELETE /api/video/exports/{export_id}?delete_file=0|1` 删除导出记录（进行中任务先取消，可选同时删除本地文件）；`POST /api/video/exports/cleanup` 清理失败、已取消及已完成但本地文件不存在的记录；`GET /api/video/tools` 探测 ffmpeg/ffprobe。
