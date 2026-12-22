# 0003 — B 站视频 MP4 导出与多 P/合集批量（方案 A：演进现有管线）

- 日期：2026-12-21　状态：**已确认并实现**（方案经用户评审选定方案 A；需求依据 `docs/requirements.md` v1.5 §5.10、AC-12；已完成编码、离线单测、真实网络 E2E 与打包部署）
- 范围：单个公开视频 / 多 P 投稿（全部 P）/ 公开合集（全部条目）→ 下载视频流 + AAC 音轨 → 系统 ffmpeg 无损合并为 `.mp4` → 任务历史、批量队列与「视频」页界面；既有 `.m4a` 音频导出保持兼容。

## 1. 决策与边界

| 项 | 决策 |
| --- | --- |
| 需求依据 | `docs/requirements.md` v1.5 §5.10、AC-12；合规沿用 §4 |
| 总体方案 | **方案 A：演进现有管线**——迁移 0003 扩展 `video_exports`；下载器与工具链泛化为音视频通用；`VideoExportManager` 保持单队列，按任务 `format` 分派到 `AudioExportPipeline` / `VideoExportPipeline`；解析扩展识别多 P / 合集；新增批量创建与整批取消接口；复用「视频」页 |
| 支持输入 | 单视频（BV/av/完整链接/b23/`?p=N`）、多 P 投稿（无 `?p=` 批量全部 P）、公开合集（`space.bilibili.com/{mid}/channel/collectiondetail?sid={sid}` 与 `space.bilibili.com/{mid}/lists/{sid}` 合集类型） |
| 不支持的输入 | UP 主空间全部投稿、系列（`seriesdetail` / `lists?...type=series`）、收藏夹、稍后再看、播放列表、番剧/影视/直播/课程——中文错误拒绝 |
| 批量范围 | 仅 MP4（单次最多 50 项）；m4a 保持现有行为：单视频或 `?p=N` 指定 P；多 P 链接无 `?p=` 时仍按 P1 单条导出 |
| 画质/编码 | 自动选匿名可得最高分辨率；同分辨率 AVC/H.264 优先，无 AVC 时回退 HEVC；忽略 AV1/FLV；不提供手动选清晰度 |
| 音轨 | 沿用现有：最高码率 AAC（30280 > 30232 > 30216） |
| 白名单 | 视频流与音轨都只允许 `http/https` 且域名后缀在白名单内（`bilivideo.com`/`bilivideo.cn`/`akamaized.net`/`acgvideo.com`/`mountaintoys.cn`）；各自按优先级取第一条白名单内流，最高画质/码率落在未知 CDN 时回退 |
| 合并 | ffmpeg `-c copy`（不重编码）合并为 `.mp4` + `faststart`；HEVC 流加 `-tag:v hvc1`；写 title/artist 元数据 |
| 合规红线 | 不传 Cookie/账号参数；风控/限流/会员/付费/充电/DRM 直接失败给中文原因；`yt-dlp` 仍只做解析不下载；单工作协程串行、请求间隔 ≥0.5s、重试 ≤2 |
| 不做 | 画质/编码手选、字幕/封面/弹幕导出、UP 主空间批量/全站抓取、视频重编码、m4a 批量 |

## 2. 总体流程

```
Flutter「视频」页
  │ POST /api/video/resolve {url}
  ▼
VideoService.resolve → VideoUrlNormalizer.normalize（video | collection）
   └─ VideoResolver.resolve_target
        ├─ 单视频/显式 ?p=N → ResolvedVideo（元数据 + 音视频候选流）
        ├─ 多 P 无 ?p=      → ResolvedPlaylist(kind=parts, entries=[P1..PN])
        └─ 合集链接          → ResolvedPlaylist(kind=collection, entries=[BV...])
  │
  ├─ 单条导出：POST /api/video/exports {url, format: "m4a"|"mp4"}
  └─ 批量导出：POST /api/video/exports/batch {url, format: "mp4"}
        │ 每条目复用已有任务或新建 video_exports 行（同 batch_id，batch_index）
        ▼
VideoExportManager（单工作协程串行队列）
  resolving    → 解析该条视频（单 P），写回标题/UP 主/时长/封面/码率/分辨率/编码
  downloading  → AudioExportPipeline：下载 audio.m4s
                 VideoExportPipeline：顺序下载 video.m4s → audio.m4s（聚合进度）
  transcoding  → ffmpeg 无损封装 m4a 或合并 mp4（写 <download_dir>/<名>.part）
  validating   → ffprobe 校验产物（m4a：仅 AAC；mp4：视频流 + AAC 音轨、时长一致）
  done         → 原子改名 <download_dir>/UP主 - 标题 [B站].m4a|.mp4
  POST /api/video/exports/batch/{batch_id}/cancel → 取消该批次所有未完成任务
```

## 3. 领域模型与链接解析（`magic_fetch/video/`）

### 3.1 `models.py`

- `VideoExportStatus` 不变（`pending/resolving/downloading/transcoding/done/failed/cancelled`；`transcoding` 在 mp4 语义为「合并中」）。
- 常量 `MAX_BATCH_SIZE = 50`；`EXPORT_FORMAT_M4A = "m4a"`、`EXPORT_FORMAT_MP4 = "mp4"`、`EXPORT_FORMATS = frozenset({...})`。
- `VideoRef` 增加 `page_explicit: bool = False`（输入是否显式带 `?p=N`，用于区分「指定分 P 的单条」与「未指定分 P 的多 P 视频」）。
- 新增 `CollectionRef(mid: str, sid: str, canonical_url: str, original_url: str)`；`VideoTarget = VideoRef | CollectionRef`。
- 流模型：抽公共基类 `BiliStream(url, headers, ext, bitrate_kbps, filesize)`，派生：
  - `BiliAudioStream(BiliStream)`（`codec="aac"`，保持现有字段与构造兼容）；
  - `BiliVideoStream(BiliStream)` 增加 `codec: str`（`"avc"` 或 `"hevc"`）、`width: int | None`、`height: int | None`、`fps: float | None`。
- `ResolvedVideo` 增加 `video_streams: tuple[BiliVideoStream, ...] = ()`；`audio_streams` 与 `best_audio` 不变；新增 `best_video`（已按优先级排序后的第一条）。
- 新增 `PlaylistEntry(bvid: str | None, page: int, url: str)`（`url` 为规范化后的单 P 视频链接）与 `ResolvedPlaylist(kind: str, title: str, uploader: str, cover_url: str | None, entries: tuple[PlaylistEntry, ...])`，`kind ∈ {"parts", "collection"}`。

### 3.2 `url.py`

- `parse_video_page` 解析 `?p=` 时记录 `page_explicit=True`；无 `?p=`（含裸 BV/av）为 `False`。
- 新增合集解析：`space.bilibili.com/{mid}/channel/collectiondetail?sid={sid}` 与 `space.bilibili.com/{mid}/lists/{sid}`（查询串 `type=season` 或省略）→ `CollectionRef`（`canonical_url` 规范化成 `https://space.bilibili.com/{mid}/lists/{sid}?type=season`）。
- 明确拒绝并给中文原因：`/channel/seriesdetail`、`/lists/{sid}?type=series`、`/favlist`、`/upload/video`、`space.bilibili.com/{mid}` 主页（「暂不支持 UP 主空间/系列/收藏夹，仅支持单个视频、多 P 投稿与合集」）。
- `VideoUrlNormalizer.normalize(raw) -> VideoTarget`：短链跳转后按统一入口解析（可落到视频或合集）；`parse_video_page` 仍只返回 `VideoRef`（兼容测试与调用方）。

### 3.3 `resolver.py`

- `build_ytdlp_options()` 不变（单条解析，`noplaylist=True`），新增 `build_playlist_options()`：`quiet/no_warnings/skip_download/socket_timeout=10` + `noplaylist=False` + `extract_flat="in_playlist"`；两套选项都禁止出现 Cookie/账号字段（测试断言）。
- `VideoResolver` 抽象新增 `async resolve_target(target: VideoTarget) -> ResolvedVideo | ResolvedPlaylist`：
  - `CollectionRef`：用 playlist 选项 `extract_info(canonical_url, download=False)`，校验 `extractor_key == "BilibiliCollectionList"`；条目 URL 取 `entry["url"]`（`https://www.bilibili.com/video/{BV}`）解析出 bvid → `PlaylistEntry(bvid, 1, canonical_video_url)`；标题/UP 主/封面取 playlist 元数据（标题空回退「未命名合集」）。
  - `VideoRef` 且 `page_explicit=True`：直接 `resolve(ref)` 返回单条。
  - `VideoRef` 且 `page_explicit=False`：用 playlist 选项解析；结果为 playlist 且条目数 ≥2 → `kind="parts"`，条目由 `entry["url"]` 的 `p` 参数（缺省按序号）生成 `PlaylistEntry(ref.video_id, p, canonical_url)`；若为单条（或仅 1 个子条目）→ 走 `resolve(ref)` 返回单条（单 P 时需要完整 formats）。
- `_parse_info` 同时解析音视频流（`_audio_streams` 保持原逻辑；新增 `_video_streams`）：
  - 过滤：`vcodec` 非空且非 `none`；`acodec` 为空或 `none`；`ext == "mp4"`；`url` 为 `http/https`；`width/height` 为正；
  - 编码识别：`vcodec` 以 `avc1` 开头 → `codec="avc"`；以 `hev1`/`hvc1` 开头 → `codec="hevc"`；其他（如 `av01`）忽略；
  - 解析 `bitrate_kbps = round(vbr or tbr)`、`fps`、`filesize = filesize or filesize_approx`、`headers`；
  - 排序：`(min(width, height), width*height, codec_rank, bitrate_kbps)` 降序，其中 `codec_rank`：avc=1、hevc=0（即同分辨率 AVC 在前），码率降序。
- `_map_error` 不变（风控/限流/会员/付费/网络/其他映射沿用）。
- 解析结果 `BiliVideoInfo` 不变；视频画质信息由选中的 `BiliVideoStream` 提供。

## 4. 数据库迁移 0003 与 Repository

`magic_fetch/library/migrations/0003_video_mp4_exports.sql`（由现有迁移器按序执行；历史行自动 `format='m4a'`）：

```sql
-- 0003 B 站视频 MP4 导出与多 P/合集批量
ALTER TABLE video_exports ADD COLUMN format TEXT NOT NULL DEFAULT 'm4a';
ALTER TABLE video_exports ADD COLUMN batch_id TEXT;
ALTER TABLE video_exports ADD COLUMN batch_index INTEGER;
ALTER TABLE video_exports ADD COLUMN video_codec TEXT;
ALTER TABLE video_exports ADD COLUMN video_width INTEGER;
ALTER TABLE video_exports ADD COLUMN video_height INTEGER;
ALTER TABLE video_exports ADD COLUMN video_bitrate_kbps INTEGER;
CREATE INDEX IF NOT EXISTS idx_video_exports_batch ON video_exports(batch_id);
```

`VideoExportRecord` 新增字段：`format`（默认 `"m4a"`）、`batch_id`、`batch_index`、`video_codec`、`video_width`、`video_height`、`video_bitrate_kbps`（均可空，默认 `None`）。

Repository 方法变更：
- `create_video_export(source_url, bvid, page, *, format="m4a", batch_id=None, batch_index=None)`：兼容旧调用。
- 新增 `create_video_export_batch(entries, *, format, batch_id) -> list[VideoExportRecord]`：单事务批量 INSERT（`batch_index` 为 1 起的条目顺序），返回按 `batch_index` 排序的记录。
- `find_reusable_video_export(source_url, format)`：增加 `AND format = ?` 条件（同链接的 m4a 与 mp4 互不复用；`source_url` 已是规范化含 `?p=N` 的单 P 链接）。
- 新增 `list_video_exports_by_batch(batch_id)`：按 `batch_index, id` 升序。
- `update_video_export` 新增可选字段：`format` 不可改；可更新 `video_codec`、`video_width`、`video_height`、`video_bitrate_kbps`。
- `recover_interrupted_video_exports` / `list_video_exports` / `delete_video_export` 不变。

## 5. 下载器与工具链泛化

### 5.1 `downloader.py`

- 域名白名单函数更名 `is_allowed_media_url(url)`（白名单后缀不变；`is_allowed_audio_url` 重命名并同步所有引用与测试）。
- `AudioStreamDownloader` 更名 `MediaStreamDownloader`，`download(stream: BiliStream, target, *, on_progress=None, cancel=None, label="音轨")`：
  - 白名单拒绝与错误文案按 `label` 拼装：`f"{label}下载地址不在允许的域名范围内，已拒绝下载"`、`f"{label}下载失败（上游 HTTP {code}），请稍后重试"`、`f"{label}下载失败：网络错误"`、`f"{label}下载失败，请重试"` 等；m4a 传默认 `"音轨"` 保持现有文案。
  - 其余逻辑（流式写 `.part` → 原子改名、进度回调、取消检查、重试 ≤2、`min_interval` 节流、`Accept-Encoding: identity`）不变，视频流与音轨共用。

### 5.2 `tools.py`

- `MediaToolchain` 抽象调整/新增：
  - `inspect_audio(path) -> MediaProbe`（原 `inspect` 重命名：校验产物无视频流、含 AAC 音轨）；
  - 新增 `mux_to_mp4(video: Path, audio: Path, target: Path, *, title: str, artist: str, video_codec: str, cancel: asyncio.Event | None = None) -> None`；
  - 新增 `inspect_mp4(path, *, expected_duration_ms: int | None = None) -> MediaProbe`：ffprobe 校验恰好一个视频流（`codec_name ∈ {"h264","hevc"}`）且恰好一个音频流（`codec_name == "aac"`），存在其他视频/音频流或编码不符报中文 `MediaToolError`；`expected_duration_ms` 非空且与产物时长差 >1000ms 时报「导出文件校验失败：时长与原视频不一致」；返回 `MediaProbe(video_codec=..., audio_codec="aac", bitrate_kbps=总码率, duration_ms=...)`。
- `MediaProbe` 增加 `video_codec: str | None = None`。
- `SystemMediaToolchain`：
  - ffmpeg 合并参数（不重编码）：
    ```
    ffmpeg -y -hide_banner -loglevel error -i <video.m4s> -i <audio.m4s>
           -map 0:v:0 -map 1:a:0 -c copy
           [-tag:v hvc1]            # 仅 video_codec == "hevc" 时
           -movflags +faststart
           -metadata title=<标题> -metadata artist=<UP主>
           -f mp4 <download_dir>/<最终文件名>.part
    ```
    超时 300s，可被取消事件终止；失败 `MediaToolError("视频合并失败：…")`。
  - `inspect_mp4` 的 ffprobe 查询 `stream=codec_type,codec_name,bit_rate:format=duration,bit_rate`（与 `inspect_audio` 相同解析）。
  - `_require_tools` 提示改为通用：「未检测到 ffmpeg 或 ffprobe，无法导出，请安装 ffmpeg 并加入 PATH」（`status()` 文案不变）。

## 6. 导出流水线与管理器（`pipelines.py` + `manager.py`）

新增 `magic_fetch/video/pipelines.py`，把「选定流 → 下载 → 封装/合并 → 校验」封装为两个策略类，管理器只负责队列、状态、复用、进度字典、取消事件、DB 更新、重试与清理：

```python
@dataclass(frozen=True)
class PipelineResult:
    probe: MediaProbe
    output_name_ext: str   # "m4a" | "mp4"

class ExportPipeline(ABC):
    format: str
    async def produce(self, *, ref, resolved, temp_dir, target_part: Path, title, artist,
                      on_progress, cancel) -> PipelineResult: ...
```

- `AudioExportPipeline(format="m4a")`：现有逻辑——选白名单内第一条音轨（无则 `VideoUnavailableError("音轨下载地址不在允许的域名范围内，已拒绝下载")`）→ `downloader.download(..., target=temp_dir/"audio.m4s", label="音轨")` → `toolchain.remux_to_m4a(tmp_audio, target_part, ...)` → `toolchain.inspect_audio(target_part)`。
- `VideoExportPipeline(format="mp4")`：
  1. 选流：`video = resolved.video_streams` 中第一条 `is_allowed_media_url(url)` 的流（无则 `VideoUnavailableError("未找到可导出的视频流")` 或「视频下载地址不在允许的域名范围内，已拒绝下载」：区分「无视频流」与「全不在白名单」）；`audio = resolved.audio_streams` 中第一条白名单内音轨（无则同现有「音轨下载地址不在允许的域名范围内，已拒绝下载」）。
  2. 进度聚合：管理 `progress_state`——每路记录 `received` 与 `total`（Content-Length 或 stream.filesize 估算）；回调时 `received = 各路之和`，`total = 各路 total 均已知时之和，否则若两路都有估算值则用估算和，否则 None`；每路下载完成后再把该路 `total=received` 校正。
  3. 顺序下载（单连接串行，保持抓取礼貌）：`video.m4s`（`label="视频流"`）→ `audio.m4s`（`label="音轨"`），每步前后检查 `cancel`。
  4. `toolchain.mux_to_mp4(tmp_video, tmp_audio, target_part, title=..., artist=..., video_codec=video.codec, cancel=cancel)`。
  5. `probe = await toolchain.inspect_mp4(target_part, expected_duration_ms=resolved.info.duration_ms)`。
- `VideoExportManager._process(record)` 重构：
  - 公共阶段：`resolving` → `ref = normalizer.normalize(record.source_url)`（单条任务只接受 `VideoRef`）→ `resolved = resolver.resolve(ref)`（单 P）→ 更新 `bvid/title/uploader/duration_ms/cover_url/audio_bitrate_kbps`；mp4 另写 `video_codec/video_width/video_height/video_bitrate_kbps`（取音频与视频各自白名单内第一条流的元数据；为 null 时不写破坏旧值）。
  - 选 pipeline：`self._pipelines[record.format]`（`{"m4a": AudioExportPipeline(...), "mp4": VideoExportPipeline(...)}`，构造注入/默认创建）。
  - 计算 `download_dir`、`filename = build_filename(uploader, title, "B站", pipeline.format)`、`final_path = unique_path(...)`、`ensure_within_directory`、`part_path`；`downloading` 状态 → `await pipeline.produce(...)` → `os.replace(part_path, final_path)` → `done` 更新 `file_path/file_size/received_bytes/total_bytes`。
  - 错误处理与清理保持现有结构（`ExportCancelled` → cancelled；`VideoError`/`MediaToolError` → failed + `user_message`；`httpx.TimeoutException`/`HTTPError`/`OSError` → 中文原因；`finally` 删除 `.part`、临时目录、进度与取消事件）。
- 管理器对外接口变更：
  - `create_export(raw_url, format="m4a") -> VideoExportDTO`：校验 `format ∈ EXPORT_FORMATS`（否则 400 `INVALID_EXPORT_FORMAT`「不支持的导出格式，仅支持 m4a 或 mp4」）；`normalize` 若返回 `CollectionRef` → 400 `BATCH_REQUIRED`「合集链接请使用批量导出 MP4」；`tools.ready` 校验沿用 409 `FFMPEG_NOT_AVAILABLE`；按 `(ref.canonical_url, format)` 复用；新建记录写入 `format`。
  - 新增 `async create_batch(raw_url, format="mp4") -> tuple[str | None, list[VideoExportDTO]]`：
    1. `format != "mp4"` → 400 `INVALID_EXPORT_FORMAT`「批量导出仅支持 mp4 格式」；
    2. `normalize` → `resolver.resolve_target(target)`；若为 `ResolvedVideo` → 400 `NOT_PLAYLIST`「该链接不是多 P 视频或合集，请使用单条导出」；若为 `ResolvedPlaylist`：条目数 > `MAX_BATCH_SIZE` → 422 `VIDEO_BATCH_TOO_LARGE`「该合集共 {n} 个视频/分 P，单次最多导出 50 个」；条目数为 0 → 422 `VIDEO_UNAVAILABLE`「未找到可导出的条目」；
    3. `tools.ready` 校验（409）；
    4. 逐条目构造规范 URL（`https://www.bilibili.com/video/{bvid}` + `?p=N`（N>1））；`find_reusable_video_export(url, "mp4")` 命中且（进行中 或 done 且文件存在）→ 复用并放进结果；done 但文件不存在 → 删除旧记录待重建；
    5. 其余条目生成 `batch_id = uuid4().hex`（一批一个）并 `create_video_export_batch`，初始化进度/取消事件并 `put_nowait` 入队；
    6. 返回 `(batch_id_or_none, items)`，`items` 按条目顺序（复用项 + 新建项）；全部复用则 `batch_id=None`。
  - 新增 `cancel_batch(batch_id) -> list[VideoExportDTO]`：`list_video_exports_by_batch`；不存在 → 404 `BATCH_NOT_FOUND`「批量任务不存在」；对其中 `pending` 或活跃状态逐条复用 `cancel()` 逻辑；返回更新后的批次列表。
  - `retry`/`cancel`/`delete_file`/`get_export`/`list_exports` 不变；`_to_dto` 补充新字段。
- 配置接线：`app.py` 构造 `VideoExportManager` 时下载器改为 `MediaStreamDownloader`（构造签名不变，测试注入点不变）；CLI 同步。

## 7. HTTP API（前缀 `/api`，除 `/health` 外均校验 `X-Magic-Fetch-Token`）

| 方法与路径 | 请求 | 响应 | 说明 |
| --- | --- | --- | --- |
| `POST /api/video/resolve` | `{"url": "..."}` | `VideoInfoDTO`（扩展） | 单条 / 多 P / 合集预览；超 50 项合集直接 422 `VIDEO_BATCH_TOO_LARGE` |
| `POST /api/video/exports` | `{"url": "...", "format": "m4a"\|"mp4"}`（`format` 默认 `"m4a"`，旧调用兼容） | `VideoExportDTO`（扩展） | 单条导出；合集链接 400 `BATCH_REQUIRED`；多 P 无 `?p=` 按 P1 单条 |
| `POST /api/video/exports/batch` | `{"url": "...", "format": "mp4"}` | `VideoExportBatchDTO` | 多 P/合集批量创建（仅 mp4，≤50 项，复用已有任务） |
| `POST /api/video/exports/batch/{batch_id}/cancel` | — | `VideoExportListResponse` | 取消批次内未完成任务 |
| 现有 `GET /video/exports`、`retry`、`cancel`、`DELETE .../file`、`GET /video/tools` | — | — | 路径不变，DTO 扩展字段 |

DTO 扩展（`service/schemas.py`）：

```json
// VideoInfoDTO（扩展示意；单条时 entries 为空、playlist 字段为 null）
{"kind": "single | parts | collection",
 "bvid": "BV1h7C1z6E3c", "page": 1, "url": "…", "title": "…", "uploader": "…",
 "duration_ms": 57887, "cover_url": "…", "audio_bitrate_kbps": 211,
 "video_codec": "avc | hevc | null", "video_width": 1080, "video_height": 1920,
 "video_bitrate_kbps": 3455, "video_filesize": 24996952,
 "entry_count": 23, "entries": [{"bvid": "BV1bK411W797", "page": 1, "url": "…?p=1"}]}

// VideoExportDTO 新增字段
{"format": "m4a | mp4", "batch_id": "…|null", "batch_index": 1,
 "video_codec": "avc | hevc | null", "video_width": 1080, "video_height": 1920,
 "video_bitrate_kbps": 3455}

// VideoExportBatchDTO
{"batch_id": "…|null", "items": [VideoExportDTO, ...]}
```

- 单条 `VideoInfoDTO`：`kind="single"`，`video_*` 取排序后第一条视频流（无则 null）；`page_explicit` 单 P 链接按单条返回。
- 多 P/合集：`bvid=""`、`page=1`、`url=规范化链接`、`title=集合标题`、`uploader=集合 UP 主（可为空）`、`cover_url=封面`，`entry_count=len(entries)`，`entries` 仅含 `bvid/page/url`（不逐条预取标题/时长）；合集条目超过 50 → 422 `VIDEO_BATCH_TOO_LARGE`。
- 错误码新增：`INVALID_EXPORT_FORMAT`（400）、`BATCH_REQUIRED`（400）、`NOT_PLAYLIST`（400）、`VIDEO_BATCH_TOO_LARGE`（422）、`BATCH_NOT_FOUND`（404）；其余沿用。

## 8. CLI

- `magic-fetch video <url> [--format m4a|mp4]`（默认 `m4a`，保持旧行为）。
- `--format m4a`：现有单条流程（多 P 无 `?p=` 仍导出 P1；合集链接报错提示使用 `--format mp4`）。
- `--format mp4`：`normalize` + `resolve_target`：
  - 单条 → 创建单条任务；
  - 多 P/合集 → `create_batch`，按条目顺序逐条打印进度：`[2/23] BV… P2：解析视频信息…`、`下载 63%（视频流/音轨）`、`合并为 mp4…`、`[完成] UP主 - 标题 -> 路径`；全部结束后汇总 `[完成] 成功 x / y`，有失败时逐条打印失败原因并退出码 1；轮询期间任一任务失败不中断其余任务（队列本身继续执行）。
- CLI 测试更新 `test_cli.py`（`--format` 参数解析与批量输出路径）。

## 9. Flutter 设计

- `core/models.dart`：
  - 新增 `VideoEntryDto {bvid, page, url}`；
  - `VideoInfoDto` 增加 `kind`（默认 `single`）、`videoCodec`、`videoWidth`、`videoHeight`、`videoBitrateKbps`、`videoFilesize`、`entries`；派生 `isPlaylist => kind != 'single'`、`isCollection => kind == 'collection'`、`resolutionLabel`（`min(width,height)` → `1080P`）、`codecLabel`（`avc → H.264`，`hevc → HEVC`）、`videoSizeLabel`（MB 估算）。
  - `VideoExportDto` 增加 `format`（默认 `m4a`）、`batchId`、`batchIndex`、`videoCodec`、`videoWidth`、`videoHeight`、`videoBitrateKbps`；派生 `isMp4`、`formatLabel`（`m4a` / `mp4 1080P` 等）。
- `core/api_client.dart`：
  - `createVideoExport(url, {format = 'm4a'})` 请求体加 `format`；
  - 新增 `createVideoExportBatch(url, {format = 'mp4'}) -> VideoExportBatchDto`（`POST /api/video/exports/batch`）、`cancelVideoExportBatch(batchId) -> List<VideoExportDto>`（`POST /api/video/exports/batch/{batchId}/cancel`）。
- `features/video/video_controller.dart`：
  - `export(url, {format = 'm4a'})`；新增 `exportBatch(url)`（创建后逐条 `_upsert`，有活跃任务则启动现有 600ms 轮询）；新增 `cancelBatch(batchId)`（更新批次内任务，无活跃则停表）；轮询/刷新逻辑不变。
- `features/video/video_page.dart`：
  - URL 输入框提示补充「或合集链接」。
  - 单条信息卡片：在元数据 chips 中新增视频画质 chip（如 `1080P · H.264 · 约 25 MB`）；按钮区提供「导出 m4a」（tonal/描边）与「导出 mp4」（filled）两个按钮，共用 `_creating` 防重复点击；ffmpeg 缺失提示与禁用沿用。
  - 多 P/合集卡片：展示集合标题、UP 主（可空）、`共 N 个分 P` / `合集 · 共 N 个视频`；多 P 提供「导出 m4a（P1）」与「导出全部 MP4 (N)」；合集只提供「导出全部 MP4 (N)」；超过 50 项在后端解析阶段即报错并显示横幅。
  - 导出记录区：行内 meta 增加格式/清晰度标签（`m4a`、`mp4 · 1080P · H.264`）；对属于批次的任务显示 `批次 {batchIndex}` 或批次标签；`transcoding` 状态文案按格式显示「封装中…」/「合并中…」；标题为空时回退 `BV号 · P{n}` 或 URL。
  - 批次条：在「导出记录」标题下，为每个仍有活跃任务的 `batch_id` 显示一行汇总（`批量导出 · 进行中 M / 共 N 项` + 「取消整批」按钮），点击调用 `cancelBatch`；无活跃批次时不显示。
  - 现有进度、取消、重试、在本地目录打开、删除本地文件逻辑沿用（mp4 与 m4a 通用）。
- 测试辅助 `test/helpers/test_app.dart` 的 `videoInfoJson` / `videoExportJson` 增加可选参数（kind、video 字段、format、batch 等）。

## 10. 测试策略

- **Python 离线单测**（mock/fixture，不访问真实站点）：
  - `test_url.py`：`?p=` 显式标记；合集链接两种形式规范化；系列/收藏夹/空间主页/UP 主视频列表拒绝文案；短链跳合集。
  - `test_resolver.py`：视频流过滤（AVC/HEVC/av01/FLV）、排序（分辨率 → AVC 优先 → 码率）、`ResolvedPlaylist`（多 P flat、合集 flat、单 P 返回单条）、playlist 选项不含 Cookie 字段、合集 extractor 校验、超限由上层报错。
  - `test_downloader.py`：`is_allowed_media_url` 白名单（沿用现有参数化 + 视频 CDN 样例）；`label` 错误文案。
  - `test_tools.py`：`mux_to_mp4` 参数构造（含/不含 `-tag:v hvc1`、`-c copy`、`faststart`、`-f mp4`）、`inspect_mp4` 校验（非 AAC 音频、缺视频流、不支持的视频编码、时长偏差 >1s、通过）；本机有 ffmpeg 时真实合并/校验（无则 skip）。
  - `test_manager.py`：mp4 完整流程（双流下载、进度聚合、mux/inspect_mp4 调用、产物 `.mp4`、临时文件清理）；视频/音轨白名单回退与全部拒绝；单条 mp4 与 m4a 复用隔离；批量创建（复用 done/active、跳过已删文件、超 50 拒绝、m4a 拒绝、单视频拒绝、batch_index 顺序）；整批取消；重启恢复对 mp4/批量任务生效；批量串行执行。
  - `test_repository_video.py`：迁移 0003 对历史库生效（旧行 format=m4a）、批量插入与按 batch 查询、format 复用隔离。
  - `test_video_api.py`：resolve 三种 kind、DTO 新字段、单条创建 format 默认/指定/非法、batch 创建/取消/错误码、旧接口兼容。
  - `test_cli.py`：`--format` 解析、mp4 批量输出（假 manager 或 fake 上游）。
- **Flutter 测试**：models 解析新字段；api_client 请求体/路径；video_controller `export(format:)`、`exportBatch`、`cancelBatch`；video_page 单条画质 chip 与两个导出按钮、多 P/合集卡片按钮、批次条与取消整批、导出记录格式/清晰度标签、mp4 状态文案。
- **真实网络 E2E（实现完成后）**：`magic-fetch video BV1h7C1z6E3c --format mp4` 导出公开视频 → ffprobe 确认仅一条 H.264 视频流 + 一条 AAC 音轨、时长约 57.887s；多 P/合集解析预览；API 走 resolve → 单条 mp4 → done；打包后冻结 sidecar 冒烟。

## 11. 验收对照（AC-12）与风险

| AC-12 要求 | 实现/验证 |
| --- | --- |
| 单视频 mp4（ffprobe 校验视频+AAC、时长一致、faststart） | `VideoExportPipeline` + `SystemMediaToolchain.mux_to_mp4/inspect_mp4` + 真实网络 E2E |
| 多 P/合集批量（≤50、`?p=N` 单条、不支持链接中文错误） | `VideoUrlNormalizer` + `resolve_target` + `create_batch` + 测试 |
| 选流 AVC 优先、HEVC 回退、白名单校验与回退 | `_video_streams` 排序 + `is_allowed_media_url` + manager 测试 |
| 批量串行/逐条进度/取消/重试/整批取消；清理临时文件；重启历史保留 | 单工作协程 + `cancel_batch` + 现有清理/恢复 + manager/API 测试 |
| 风控/限流/会员/付费中文错误不绕过；ffmpeg 缺失提示 | `_map_error` 沿用 + 工具状态横幅/409 |
| 既有 m4a 不受影响；mp4 支持在本地目录打开与删除 | 迁移默认值 + 复用 m4a 流程/复用隔离测试 + Flutter 现有按钮通用 |

风险：
- 匿名可得最高分辨率因视频而异（部分视频仅 480P/720P）；视频体积大、双流下载与合并耗时更长，批量 50 项可能需较长时间（串行 + ≥0.5s 间隔），需支持整批取消。
- DASH 视频流为 fragmented MP4（`.m4s` URL），依赖 ffmpeg 自动探测输入格式；合并产物以 ffprobe 校验兜底，失败给中文原因并清理 `.part`。
- 合集/多 P 解析依赖 yt-dlp 的 `extract_flat="in_playlist"` 结构与 B 站接口；yt-dlp 升级需回归 `test_resolver.py`。
- 数据库迁移 0003 对历史库执行 `ALTER TABLE ADD COLUMN`（SQLite 支持且带默认值），迁移前数据自动兼容为 m4a；用户已有损坏库恢复经验，本次迁移不重建表。
- 批量接口/UI 增加后，轮询仍需避免组件测试使用 `pumpAndSettle` 等待活跃任务的定时器。

## 12. 实施顺序（小步迭代）

1. 数据层与领域模型：迁移 0003、Repository 批量/format 方法、`models.py` 新类型与 `MAX_BATCH_SIZE` + 测试。
2. URL 与解析：`VideoTarget`/合集解析、`resolve_target`、视频流提取与排序 + 测试。
3. 下载器与工具链泛化：`MediaStreamDownloader`、`mux_to_mp4`、`inspect_mp4` + 测试。
4. 导出流水线与管理器：`pipelines.py`、mp4 流程、批量创建/取消、管理器和仓库接线 + 测试。
5. 服务接口与 CLI：DTO 扩展、resolve/batch 路由、错误码、CLI `--format` + 测试。
6. Flutter：模型、ApiClient、VideoController、VideoPage（单条/批量/批次条/标签）+ 测试。
7. 真实网络 E2E、PyInstaller/绿色包重建与冻结冒烟、文档同步（README/architecture/BACKLOG/CLAUDE）。
