# 0002 — B 站视频音频导出（yt-dlp 解析 + 自研下载与 ffmpeg 封装）

- 日期：2026-12-20　状态：**已确认并实现**（方案：候选 A「yt-dlp 解析 + 自研封装」；Python/CLI/Flutter 已落地，真实网络 E2E 通过）
- 依据：`docs/requirements.md` v1.1 §5.9、§9 AC-09；`docs/design/0001-mvp-architecture.md`（沿用本地 HTTP Sidecar 架构）
- 范围：单个 B 站公开视频 URL → 解析元数据 → 下载最高码率 AAC 音轨 → 系统 ffmpeg 无损封装为纯音频 `.m4a` → 任务历史与「视频」页。

## 1. 决策与边界

| 项 | 决策 |
| --- | --- |
| 解析 | 引入 `yt-dlp==2026.12.12`（仅用于把 URL 解析为元数据 + 音轨候选），不传 Cookie/账号/浏览器凭据 |
| 下载 | 自研：httpx 流式下载音轨到临时文件（进度、取消、域名白名单、重试 ≤2） |
| 封装 | 系统 `ffmpeg`：`-vn -map 0:a:0 -c:a copy -movflags +faststart -f mp4` 无损封装为 `.m4a`；系统 `ffprobe` 校验 |
| 输入范围 | BV 号、av 号、完整视频链接、`b23.tv` 短链；支持 `?p=N`（只处理该 P，默认 P1） |
| 入口 | Flutter 侧边导航新增「视频」页；本地 API；CLI `video <url>` |
| 不做 | 视频流下载/合并、合集批量、番剧/影视/直播、登录/Cookie/会员/付费/充电内容、DRM/风控绕过、MP3 转码、随包分发 ffmpeg |

**合规红线**：`yt-dlp` 选项里不出现 `cookies` / `cookiesfrombrowser` / `cookiefile` / 账号参数；遇到风控挑战（如 `v_voucher`、HTTP 412、`-352`）或需登录/付费内容直接失败并给中文原因，不重试绕过；音轨下载地址只允许 `http/https` 且域名后缀在白名单内。

## 2. 总体流程

```
Flutter「视频」页
  │ POST /api/video/resolve {url}
  ▼
VideoService ──► VideoUrlNormalizer（BV/av/完整链接/ b23.tv 短链，域名与类型校验）
             └─► VideoResolver（yt-dlp，线程池执行，不下载）
                 → VideoInfoDTO（bvid、page、title、uploader、duration_ms、cover_url、audio_bitrate_kbps）
  │ POST /api/video/exports {url}
  ▼
VideoExportManager（单工作协程队列 + SQLite video_exports + 进度/取消/重试/启动恢复）
  1) resolving   ：VideoResolver 重新解析（拿到新鲜音轨地址），写回标题/UP 主/时长/封面/码率
  2) downloading ：httpx 流式下载最高码率 AAC 音轨 → <data_dir>/tmp/video-export/<id>/audio.m4s
  3) transcoding ：ffmpeg 无损封装 → <download_dir>/<最终名>.part → ffprobe 校验（仅 AAC 音频、无视频流）
  4) done        ：原子改名 <download_dir>/UP主 - 标题 [B站].m4a；更新 file_path/file_size
  GET /api/video/exports?active=0|1   ← Flutter 600ms 轮询活跃任务，结束后全量刷新
```

`yt-dlp` 只做「解析」，不做下载与后处理；下载进度、取消、封装、校验、入库、UI 全在自有代码内，便于测试与合规控制。

## 3. Python 模块设计（新增 `music_fetch/video/`）

| 模块 | 职责 |
| --- | --- |
| `video/models.py` | 领域模型：`VideoRef`（bvid/aid、page、canonical_url、original_url）、`BiliVideoInfo`、`BiliAudioStream`（url、headers、ext、codec、bitrate_kbps、filesize、expires_at）、`VideoExportStatus` 枚举 |
| `video/url.py` | `VideoUrlNormalizer`：解析 BV/av/完整链接/`p=` 参数；`b23.tv` 短链用 httpx 跟随跳转（≤5 跳、超时 10s）并校验最终域名为 `bilibili.com/video/...`；拒绝非 B 站域名、番剧 `/bangumi/`、直播 `/live/`、空间/专栏/音频等不支持类型；纯函数便于单测 |
| `video/resolver.py` | `VideoResolver` 抽象（`async resolve(ref: VideoRef) -> ResolvedVideo`）；`YtDlpVideoResolver` 实现：`asyncio.to_thread` 调 `yt_dlp.YoutubeDL(...).extract_info(url, download=False)`，用 `asyncio.Lock` 串行解析；校验 `extractor_key == "BiliBili"`；映射元数据与音轨候选；yt-dlp 异常映射为中文 `VideoError` |
| `video/tools.py` | `MediaToolchain` 抽象 + `SystemMediaToolchain`：定位 `ffmpeg`/`ffprobe`（参数 → 环境变量 `MUSIC_FETCH_FFMPEG`/`MUSIC_FETCH_FFPROBE` → `PATH`）；`status()` 返回可用性与版本；`remux_to_m4a()` 调 ffmpeg（`create_subprocess_exec`，不经过 shell，Windows `CREATE_NO_WINDOW`，超时 120s，可被取消事件终止）；`inspect()` 调 ffprobe 解析 JSON 并校验产物 |
| `video/downloader.py` | `AudioStreamDownloader`：持有 httpx.AsyncClient（follow_redirects、超时 30s/连接 10s、默认 UA）；`is_allowed_audio_url()` 校验 `http/https` 与域名后缀白名单（`bilivideo.com`、`bilivideo.cn`、`akamaized.net`、`acgvideo.com`、`mountaintoys.cn`）；流式写 `.part`，回调进度，检查取消事件；网络错误/5xx 重试 ≤2 次 |
| `video/manager.py` | `VideoExportManager`：队列与状态机（§6），创建/复用/重试/取消/列表/删除文件、临时文件清理、启动恢复；选择候选音轨时取码率最高且在域名白名单内的流（最高码率落在未放行 CDN 时回退到较低码率白名单流，全部不在白名单内则失败）；依赖注入 `Repository`、`AppConfig`、`VideoUrlNormalizer`、`VideoResolver`、`MediaToolchain`、`AudioStreamDownloader` |
| `service/video_service.py` | `VideoService`：预览解析（`resolve`）与工具状态（`tools_status`）；`VideoExportManager` 负责导出任务；路由只做参数校验与 DTO 转换 |
| `domain/errors.py` | 新增 `VideoError(MusicFetchError)`、`VideoUrlError`、`VideoUnavailableError`、`MediaToolError`（均带中文 `user_message`） |
| `library/repository.py` + `migrations/0002_video_exports.sql` | `VideoExportRecord` 与 CRUD（§4） |

依赖方向：路由 → `VideoService` / `VideoExportManager` → `VideoResolver` / `MediaToolchain` / `AudioStreamDownloader` 抽象与 `Repository`；`yt-dlp`、`ffmpeg` 只出现在具体实现里，可用假实现离线测试。

### 3.1 yt-dlp 调用约定

```python
options = {
    "quiet": True,
    "no_warnings": True,
    "skip_download": True,
    "noplaylist": True,
    "socket_timeout": 10,
    "extract_flat": False,
}
# 严禁传入 cookiesfrombrowser / cookiefile / username / password 等字段
info = await asyncio.to_thread(_extract, canonical_url_with_page)
```

- 2026-12-20 只读实测（`BV1h7C1z6E3c`，匿名，2.1s）：`extractor_key=BiliBili`，`formats` 11 条，其中纯音频 3 条：`30280`（≈211k）、`30232`（≈121k）、`30216`（≈66k），均 `ext="m4a"`、`vcodec="none"`、`acodec="mp4a.40.2"`、`protocol="https"`，`http_headers` 含 `Referer`/`User-Agent`/`Accept-Language`，并带 `filesize_approx`。设计据此选音轨。
- 若 `extract_info` 返回 `_type == "playlist"`（多 P 链接未按单 P 解析时）：按 `page` 取对应条目（缺省第 1 条）；无可用条目则报不可用。
- `extractor_key` 不是 `BiliBili`（例如重定向到番剧/其他站点）→ `VideoUrlError("仅支持 B 站普通投稿视频")`。
- 音轨筛选：`vcodec in (None, "none")`、`acodec` 以 `mp4a`/`aac` 开头、`url` 为 `http/https` → 构造 `BiliAudioStream`（`bitrate_kbps = round(abr or tbr)`、`filesize = filesize or filesize_approx`、`headers = http_headers`）；按码率降序，取第一条。无可用音轨 → `VideoUnavailableError("未找到可导出的 AAC 音轨")`。
- 异常映射（匹配 `yt_dlp.utils.DownloadError`/`ExtractorError` 文本，命中即返回对应中文）：
  - 含 `v_voucher` / `风控` / `-352` / `412` / `risk` / `rate limit` / `too many requests` / `blocked by server (412)` → 「B 站触发风控校验（当前网络可能被限流或正在使用代理），按合规约束暂不支持解析，请稍后或关闭代理后重试」
  - 含 `大会员` / `付费` / `充电` / `login` / `登录` / `premium` / `only` → 「该视频需要登录或付费（会员/充电专属），暂不支持」
  - 含 `不存在` / `已失效` / `62002` / `404` / `Not Found` → 「视频不存在或已失效」
  - 超时/连接错误 → 「解析超时，请检查网络后重试」
  - 其余 → 「解析失败：<截断后的简短原因>」

## 4. 数据库迁移 0002

`music_fetch/library/migrations/0002_video_exports.sql`（幂等，由现有迁移器按序执行）：

```sql
CREATE TABLE IF NOT EXISTS video_exports (
    id                  INTEGER PRIMARY KEY AUTOINCREMENT,
    source_url          TEXT NOT NULL,              -- 规范化后的视频页 URL（含 p 参数）
    bvid                TEXT,                       -- BV 号（av 链接规范化时写入）
    page                INTEGER NOT NULL DEFAULT 1,
    title               TEXT NOT NULL DEFAULT '',
    uploader            TEXT NOT NULL DEFAULT '',
    duration_ms         INTEGER,
    cover_url           TEXT,
    audio_bitrate_kbps  INTEGER,
    status              TEXT NOT NULL CHECK (status IN (
                            'pending','resolving','downloading','transcoding','done','failed','cancelled'
                        )),
    received_bytes      INTEGER NOT NULL DEFAULT 0,
    total_bytes         INTEGER,
    file_path           TEXT,
    file_size           INTEGER,
    error               TEXT,
    created_at          TEXT NOT NULL,
    updated_at          TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_video_exports_status ON video_exports(status);
CREATE INDEX IF NOT EXISTS idx_video_exports_bvid ON video_exports(bvid, page);
```

Repository 新增方法：`create_video_export(source_url, bvid, page)`、`get_video_export(id)`、`list_video_exports(active_only=False)`（`ORDER BY id DESC`）、`update_video_export(id, ...)`（`_UNSET` 哨兵同 `update_download`）、`delete_video_export(id)`、`find_reusable_video_export(bvid, page)`（进行中，或 `done` 且 `file_path IS NOT NULL`，最新一条）、`recover_interrupted_video_exports()`（`resolving/downloading/transcoding` → `failed`「服务中断，请重试」，返回 `pending` 的 id 列表）。

## 5. 下载、封装与文件规则

- 临时目录：`<data_dir>/tmp/video-export/<task_id>/`；启动时清理该根目录下残留子目录。
- 音轨下载：`audio.m4s.part` → 完成后改名 `audio.m4s`；`total_bytes` 取 `Content-Length`，缺失时用 `filesize_approx`。
- ffmpeg 命令（参数列表，不经 shell）：

```
ffmpeg -y -hide_banner -loglevel error -i <audio.m4s>
       -vn -map 0:a:0 -c:a copy -movflags +faststart
       -metadata title=<标题> -metadata artist=<UP主>
       -f mp4 <download_dir>/<最终文件名>.part
```

（输出临时文件以 `.part` 结尾，ffmpeg 无法按扩展名推断容器格式，必须显式 `-f mp4`，否则报 `Error opening output files: Invalid argument`。）

- ffprobe 校验（`-v error -show_entries stream=codec_type,codec_name,bit_rate:format=duration,bit_rate -of json`）：必须存在音频流且 `codec_name == "aac"`，不得有 `video` 流；否则删除 `.part` 并失败（「导出文件校验失败：…」）。校验通过后 `os.replace(.part → 最终 .m4a)`（同目录原子改名），`file_size` 取实际字节数；`audio_bitrate_kbps` 取解析阶段最高音轨码率。
- 文件名：`build_filename(uploader, title, "B站", "m4a")` → `UP主 - 标题 [B站].m4a`；`unique_path()` 重名追加 ` (2)`；`ensure_within_directory()` 防穿越；`title`/`uploader` 为空时回退 `未知标题`/`未知UP主`。
- 清理：无论成功、失败、取消、服务停止，`finally` 中删除 `.part` 与临时目录；只有 done 保留最终文件。
- 进度：`received_bytes`/`total_bytes` 内存字典（同 `DownloadManager`）；`done` 时用 `file_size` 填满。

## 6. 任务状态机

```
pending ──► resolving ──► downloading ──► transcoding ──► done
   │             │              │               │
   ├─ 取消 ──────┴──────────────┴───────────────┴──► cancelled
   └──────────── 任一阶段异常 ────────────────────► failed（error 为中文原因）
failed / cancelled ── 重试 ──► pending（清空 error/file_path/file_size/received/total）
活跃状态 = pending | resolving | downloading | transcoding
```

- 取消：`pending` 直接置 `cancelled`；活跃任务设置 `asyncio.Event`，下载循环每块检查、解析返回后立即检查、封装阶段终止 ffmpeg 子进程；最终统一进入 `cancelled` 并清理。
- 创建复用：同一 `(bvid, page)` 有活跃任务 → 直接返回该任务；有 `done` 且文件存在 → 返回该任务；`done` 但文件已被删除 → 作废旧记录后新建。
- 启动恢复：`resolving/downloading/transcoding` → `failed`（服务中断，请重试）；`pending` 重新入队。
- 删除本地文件：仅 `done` 且有 `file_path` 才允许；按记录的 `file_path` 删除，不受当前下载目录限制（更改下载目录后旧文件仍可删除）；删除文件后记录保留，`file_path`/`file_size` 置空，状态仍为 `done`，界面显示「文件已删除」。

## 7. HTTP API（前缀 `/api`，除 `/health` 外均校验 `X-Music-Fetch-Token`）

| 方法与路径 | 请求 | 响应 | 说明 |
| --- | --- | --- | --- |
| `GET /api/video/tools` | — | `VideoToolsDTO` | ffmpeg/ffprobe 可用性与版本、缺失提示 |
| `POST /api/video/resolve` | `{"url": "..."}` | `VideoInfoDTO` | 解析预览；耗时上限 30s |
| `POST /api/video/exports` | `{"url": "..."}` | `VideoExportDTO` | 创建导出任务（可复用）；缺 ffmpeg 直接 409 |
| `GET /api/video/exports?active=0\|1` | — | `{"items": [VideoExportDTO]}` | 最新在前 |
| `POST /api/video/exports/{id}/retry` | — | `VideoExportDTO` | 仅 failed/cancelled |
| `POST /api/video/exports/{id}/cancel` | — | `VideoExportDTO` | 仅活跃任务 |
| `DELETE /api/video/exports/{id}/file` | — | `{"removed": true}` | 删除本地导出文件，保留记录 |

DTO：

```json
// VideoToolsDTO
{"ffmpeg_available": true, "ffprobe_available": true, "ffmpeg_version": "9.1-full_build-...", "message": null}

// VideoInfoDTO
{"bvid": "BV1h7C1z6E3c", "page": 1, "url": "https://www.bilibili.com/video/BV1h7C1z6E3c",
 "title": "…", "uploader": "…", "duration_ms": 57887,
 "cover_url": "http://i0.hdslb.com/bfs/archive/….jpg", "audio_bitrate_kbps": 211}

// VideoExportDTO
{"id": 1, "source_url": "…", "bvid": "BV1h7C1z6E3c", "page": 1,
 "title": "…", "uploader": "…", "duration_ms": 57887, "cover_url": "…",
 "audio_bitrate_kbps": 211, "status": "downloading",
 "received_bytes": 524288, "total_bytes": 1527587,
 "file_path": null, "file_size": null, "error": null,
 "created_at": "2026-12-20T…", "updated_at": "2026-12-20T…"}
```

错误码（统一 `{"error": {"code", "message"}}`）：`INVALID_VIDEO_URL`（400）、`VIDEO_UNAVAILABLE`（422）、`FFMPEG_NOT_AVAILABLE`（409）、`VIDEO_EXPORT_NOT_FOUND`（404）、`VIDEO_EXPORT_NOT_RETRYABLE` / `VIDEO_EXPORT_NOT_CANCELLABLE`（409）、`FILE_NOT_FOUND`（404）、`FILE_OUTSIDE_DOWNLOAD_DIR`（409）、`FILE_DELETE_FAILED`（500）。

## 8. Flutter 设计

- 依赖装配：`AppController` 新增 `video = VideoController(this, pollInterval: downloadPollInterval)`；`MusicFetchApp` 通过 `ChangeNotifierProvider.value` 提供；`HomeShell` 就绪刷新时追加 `unawaited(app.video.refreshFromServer())` 与 `unawaited(app.video.loadTools())`。
- 导航：`NavigationRail` 新增「视频」（`Icons.video_library_outlined` / `Icons.video_library`，位于「曲库」与「设置」之间）；`IndexedStack` 顺序：搜索、曲库、视频、设置。
- 模型（`core/models.dart`）：`VideoToolsDto`、`VideoInfoDto`、`VideoExportDto`（`isActive`：pending/resolving/downloading/transcoding；`isDone`；`progress`）。
- `ApiClient` 新增：`getVideoTools()`、`resolveVideo(url)`、`createVideoExport(url)`、`listVideoExports({activeOnly})`、`retryVideoExport(id)`、`cancelVideoExport(id)`、`deleteVideoExportFile(id)`；解析/创建请求超时放宽到 30s。
- `features/video/video_controller.dart`：
  - 状态：`tools`、`toolsError`、`resolving`、`info`、`resolveError`、`exports`（最新在前）、`error`；
  - 方法：`loadTools()`、`resolve(rawUrl)`、`export(rawUrl)`（创建后加入列表并启动轮询）、`retry(id)`、`cancel(id)`、`deleteFile(id)`、`refreshFromServer()`、`clearInfo()`；
  - 轮询与 `DownloadController` 同构：600ms 拉 `active=1`，检测到任务离开活跃集合后全量刷新一次并停止定时器；`dispose` 停表。
- `features/video/video_page.dart`：
  - 顶部 URL 输入框（提示「粘贴 B 站视频链接、BV 号或 b23.tv 短链」）+「解析」按钮（解析中禁用并转圈）；
  - ffmpeg 不可用横幅（errorContainer，显示 `tools.message` 与「重新检测」）；
  - 解析错误横幅（`resolveError` + 重试）；
  - 视频信息卡片：封面（`Image.network`，失败回退图标）、标题、UP 主、时长、BV/分 P、最高音轨码率（如「AAC 约 211 kbps」）、「导出 m4a」按钮（`tools` 缺失或不可用时禁用并提示）；解析成功后创建导出；
  - 「导出记录」列表：每行标题/URL、UP 主、状态与进度（排队中/解析中/下载中 xx%/封装中/已导出/文件已删除/失败原因/已取消），活跃任务显示取消按钮，`failed/cancelled` 显示重试，`done` 且有文件显示「在本地目录打开」（`explorer.exe /select,` 定位文件）与删除按钮（确认对话框，文案说明仅删除本地文件、记录保留），成功显示导出路径；空列表显示引导文案。
- 新增测试：模型解析、ApiClient 请求路径与错误、`VideoController`（解析/创建/轮询到完成/取消/重试/删除/工具检测）、`VideoPage` widget（解析展示信息并导出、进度、失败重试、ffmpeg 缺失横幅、空态）、`HomeShell` 四个导航项。

## 9. CLI

`music-fetch video <url>`：初始化配置与数据库 → 校验链接与 ffmpeg → 创建导出任务并每 0.2s 轮询打印阶段（排队中/解析视频信息/下载音轨 xx%/封装为 m4a）→ 成功打印 `[完成] UP主 - 标题 -> 路径`（退出码 0），失败打印 `[失败] 中文原因`（退出码 1）。与 `download` 共用 `--data-dir`，导出目录遵循设置中的 `download_dir`。

## 10. 依赖、打包与环境

- `requirements.txt` 增加 `yt-dlp==2026.12.12`；`pyproject.toml` 增加 `yt-dlp>=2025.1`；`requirements-dev.txt` 不变。
- `packaging/server.spec`：`hiddenimports` 追加 `collect_submodules("yt_dlp")`（含 extractors）。实测构建后 sidecar 约 38MB（原 33MB），`dist/music-fetch-windows-x64.zip` 约 34.5MB（原约 30MB）；冻结 sidecar 可正常解析/导出。
- ffmpeg 不随包分发；`videos` API 的 `tools` 接口与设置页/视频页提示缺失。`MUSIC_FETCH_FFMPEG`/`MUSIC_FETCH_FFPROBE` 可覆盖可执行文件路径（写入 `.env.example`）。
- 抓取礼貌：解析用串行锁；下载单工作协程、重试 ≤2、超时 30s、请求间隔沿用最低 0.5s 约束；不并发抓取多个视频。

## 11. 测试策略

- Python 离线单测（mock/fixture，不访问真实站点）：
  - `tests/video/test_url.py`：BV/av/完整链接/`p=`、b23 短链跳转（MockTransport）、非法域名/番剧/直播/空间拒绝；
  - `tests/video/test_resolver.py`：monkeypatch `yt_dlp.YoutubeDL` 返回 fixture，验证音轨筛选（最高码率 AAC、过滤视频流/非 http）、元数据映射、错误映射、不传 Cookie 选项；
  - `tests/video/test_tools.py`：命令构造与 ffprobe JSON 解析（注入假 runner）；本机有 ffmpeg 时追加真实封装校验（无则 skip）；
  - `tests/video/test_manager.py`：假 Resolver/Toolchain + httpx MockTransport，覆盖完整状态流转、复用、取消、重试、失败清理、启动恢复、ffmpeg 缺失、文件名清洗/防穿越、删除文件；
  - `tests/service/test_video_api.py`：鉴权、各路由与错误码；`tests/test_cli.py`：`video` 参数解析。
- Flutter 测试：`models`、`api_client`、`video_controller`、`video_page`、`home_shell`（四个导航项）。
- 真实网络 E2E（实现完成后执行）：用公开视频走 `music-fetch video <url>` 生成 `.m4a`，`ffprobe` 校验仅 AAC 音轨、无视频流、时长一致；服务 API 走 resolve → 创建 → 轮询 → done；校验导出记录与文件清理；打包后冻结 sidecar 再冒烟一次。

## 12. 验收对照（AC-09）与风险

| AC-09 要求 | 实现/验证 |
| --- | --- |
| BV/av/b23/`p=` 解析元数据 | `test_url.py` + `test_video_api.py` + 真实网络 E2E |
| 导出纯音频 `.m4a`（AAC、无视频流、时长一致） | `SystemMediaToolchain.inspect` + 真实 ffprobe E2E |
| 文件名清洗、防穿越 | `build_filename`/`ensure_within_directory` 复用 + manager 测试 |
| 不支持链接 / 需登录付费风控给出中文错误 | `test_url.py`、`test_resolver.py` 错误映射用例 |
| 取消/失败/异常不残留临时文件 | manager 测试逐场景断言临时目录为空 |
| 重试可用、重启后历史保留 | manager 测试 + repository 迁移测试 |
| ffmpeg 缺失明确提示 | `tools` API + 创建任务 409 + VideoPage 横幅测试 |

风险：yt-dlp 接口/格式字段随版本变化（锁定版本，依赖升级需回归解析测试）；B 站风控或接口变更可能导致解析失败（错误可读、不影响既有搜索/曲库）；ffmpeg 未安装的机器无法导出（有明确提示，不产生半成品）；冻结包因 yt-dlp 体积增加（构建时实测）。

## 13. 实施顺序（小步迭代）

1. 依赖与数据层：`yt-dlp` 入依赖；迁移 0002 + Repository 方法与测试。
2. 视频领域与流程：`video/models.py`、`url.py`、`resolver.py`、`tools.py`、`downloader.py`、`manager.py` + 离线单测。
3. 服务接口与 CLI：`VideoService`、路由、DTO、`app.py`/`context.py` 接线、`cli` 的 `video` 命令 + 测试。
4. Flutter：模型、`ApiClient`、`VideoController`、`VideoPage`、导航与就绪刷新 + 测试。
5. 真实网络 E2E、PyInstaller 重建与冻结冒烟、文档（README/architecture/BACKLOG/CLAUDE.md）同步。
