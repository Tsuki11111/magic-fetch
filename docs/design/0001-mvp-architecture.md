# 0001 — MVP 架构与接口设计（Windows 桌面 + 本地服务 Sidecar）

- 日期：2026-12-20　状态：**已确认，M1–M7 已完成**
- 依据：`docs/requirements.md` v1.0、`docs/adr/0001-python-sidecar-http.md`
- 范围：P0（公开源 Audius/ccMixter + 五家主流平台 + 搜索/试听/下载/曲库 + 打包）。外部插件目录为 P1，本设计只预留扩展点。

## 1. 总体架构

```
┌────────────────────────── Flutter Windows 应用 ──────────────────────────┐
│  搜索页   曲库页   设置页         PlayerBar (audioplayers)                │
│  SearchController / LibraryController / DownloadController / PlayerController (provider) │
│  ApiClient (http + X-Magic-Fetch-Token)      SidecarManager (dart:io Process) │
└───────────────┬───────────────────────────────────────────┬──────────────┘
                │ HTTP 127.0.0.1:<port>  /api/*              │ 选空闲端口/拉起/健康检查/退出清理
                ▼                                           ▼
┌──────────────────────── Python Sidecar: magic-fetch-server ──────────────┐
│ 接口层：FastAPI 路由（鉴权、DTO、统一错误）                                 │
│ 服务层：SearchService / LibraryService / DownloadManager / StreamProxy     │
│ 领域层：Track / StreamInfo / DownloadInfo / MusicSource(ABC) / SourceError  │
│ 适配器：Audius、CcMixter、Netease、QQMusic、Kugou、Kuwo、Migu（+ 插件 P1）   │
│ 基础设施：SQLite Repository（WAL、迁移）  HttpSource（限速/重试/超时）       │
└──────────────────────────────────────────────────────────────────────────┘
数据：%LOCALAPPDATA%\magic-fetch\music.db、downloads\、logs\
```

**依赖方向**：UI → ApiClient → HTTP；路由 → 服务层 → 领域抽象 + Repository；适配器 → 领域模型 + `HttpSource`。服务层只依赖 `MusicSource` 抽象，通过注册表取得适配器，不 import 任何具体适配器内部实现。

## 2. 进程、启动与安全契约

| 项 | 约定 |
| --- | --- |
| sidecar 路径 | 发布版：`<Flutter 可执行文件目录>/sidecar/magic-fetch-server.exe`；开发版可用环境变量 `MAGIC_FETCH_SIDECAR_CMD` 指定（如 `python -m magic_fetch serve`） |
| 启动参数 | Flutter 先探测一个本地空闲端口，再以 `serve --host 127.0.0.1 --port <port> --data-dir <dir> --parent-pid <flutter pid>` 启动 |
| 环境变量 | `MAGIC_FETCH_TOKEN`（Flutter 生成 32 位随机十六进制，所有请求校验） |
| 就绪判定 | 不依赖 stdout：Flutter 轮询 `GET /api/health`，≤15s 内成功即就绪；超时展示 `logs/sidecar.log` 尾部与“重试/重启”按钮 |
| 端口冲突 | 启动前探测端口；若 sidecar 绑定失败（退出码非 0），Flutter 换端口重试，最多 3 次 |
| 健康检查 | Flutter 每 5s 请求 `/api/health`；连续 3 次失败 → 断开状态，支持手动重启；自动重启最多 3 次 |
| 孤儿进程防护 | sidecar 后台线程每 2s 检查 `--parent-pid` 是否存活（Windows 用 `ctypes` `OpenProcess(SYNCHRONIZE)` + `WaitForSingleObject`，**不可用 `os.kill(pid, 0)`**，它在 Windows 会终止目标进程）；父进程消失即 `os._exit(0)`。Flutter 退出时先 `Process.kill()` |
| 日志 | sidecar 日志写 `<data_dir>/logs/sidecar.log`（简单按大小滚动）；开发模式同时输出终端 |
| 安全 | 只绑定 `127.0.0.1`；所有 `/api/*` 校验 token：默认请求头 `X-Magic-Fetch-Token`，仅 `/api/stream/{id}` 额外接受 `?token=`（音频引擎无法加自定义头）；不加 CORS 中间件；下游请求只允许 `http/https` |
| 单实例 | Windows runner 在创建窗口前获取命名互斥量 `Local\MagicFetchApp_SingleInstance`；已存在实例时用 `FindWindowW`（类 `FLUTTER_RUNNER_WIN32_WINDOW` + 标题 `magic-fetch`）恢复/激活已有窗口并退出，不启动 Flutter 引擎与 sidecar |

## 3. 数据目录与 SQLite

- 数据目录默认 `%LOCALAPPDATA%\magic-fetch`（开发/测试用 `MAGIC_FETCH_DATA_DIR` 覆盖）；结构：`music.db`、`downloads/`、`logs/`。
- 连接设置：`PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;`
- 迁移：SQL 文件放 `magic_fetch/library/migrations/0001_init.sql`，`schema_migrations(version, applied_at)` 记录，按序在事务内执行，幂等；测试库独立（`tmp_path`）。
- 表结构（迁移 0001）：

```sql
CREATE TABLE tracks (
    id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    source             TEXT NOT NULL,
    source_track_id    TEXT NOT NULL,
    title              TEXT NOT NULL,
    artist             TEXT NOT NULL DEFAULT '',
    album              TEXT,
    duration_ms        INTEGER,
    cover_url          TEXT,
    playable           INTEGER NOT NULL DEFAULT 0,
    downloadable       INTEGER NOT NULL DEFAULT 0,
    unavailable_reason TEXT,
    license            TEXT,
    source_url         TEXT,
    extra_json         TEXT NOT NULL DEFAULT '{}',
    created_at         TEXT NOT NULL,
    updated_at         TEXT NOT NULL,
    UNIQUE (source, source_track_id)
);
CREATE INDEX idx_tracks_title ON tracks(title);
CREATE INDEX idx_tracks_artist ON tracks(artist);

CREATE TABLE downloads (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    track_id   INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    file_path  TEXT,
    format     TEXT,
    file_size  INTEGER,
    status     TEXT NOT NULL CHECK (status IN ('pending','downloading','done','failed','cancelled')),
    error      TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX idx_downloads_track ON downloads(track_id, status);

CREATE TABLE settings (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE source_configs (
    source     TEXT PRIMARY KEY,
    enabled    INTEGER NOT NULL DEFAULT 1,
    updated_at TEXT NOT NULL
);

CREATE TABLE schema_migrations (
    version    INTEGER PRIMARY KEY,
    applied_at TEXT NOT NULL
);
```

- 默认配置：`download_dir = <data_dir>/downloads`；`source_configs` 未登记时视为启用。
- 歌单/收藏（P1）走后续迁移 0002，不进本次 DDL。

## 4. 领域模型与源适配器契约

```python
@dataclass(frozen=True)
class Track:
    source: str
    source_track_id: str
    title: str
    artist: str
    album: str | None = None
    duration_ms: int | None = None
    cover_url: str | None = None
    playable: bool = False
    downloadable: bool = False
    unavailable_reason: str | None = None
    license: str | None = None
    source_url: str | None = None
    extra: dict[str, Any] = field(default_factory=dict)   # 适配器私有字段（songmid/hash/rid 等）

@dataclass(frozen=True)
class StreamInfo:
    url: str
    headers: dict[str, str] = field(default_factory=dict)  # UA/Referer 等，仅服务端使用
    expires_at: datetime | None = None
    media_type: str | None = None

@dataclass(frozen=True)
class DownloadInfo:
    url: str
    headers: dict[str, str] = field(default_factory=dict)
    file_ext: str = "mp3"
    license: str | None = None

class MusicSource(ABC):
    name: str            # 稳定英文标识，入库用，如 "netease"
    display_name: str    # 界面展示，如 "网易云音乐"
    is_public_licensed: bool

    @abstractmethod
    async def search(self, keyword: str, limit: int) -> list[Track]: ...
    @abstractmethod
    async def resolve_stream(self, track: Track) -> StreamInfo: ...
    @abstractmethod
    async def resolve_download(self, track: Track) -> DownloadInfo: ...
```

- **错误体系**：`SourceError(user_message)` → `SourceTimeoutError`、`SourceRequestError`、`SourceParseError`、`TrackNotPlayableError`、`TrackNotDownloadableError`。服务层捕获 `SourceError` 与未预期异常（记日志含堆栈）→ 搜索返回 `failures`，播放/下载返回统一错误体。
- **公共 HTTP 基类 `HttpSource`**：`httpx.AsyncClient` 复用；单源并发 ≤2、请求最小间隔 0.5s、超时 10s、网络错误/5xx/429 重试 ≤2 次（退避 0.5s/1s）；固定 UA。限速为进程内约束。
- **注册表**：`sources/registry.py` 维护内置适配器类列表；插件目录加载（P1）后合并去重，按 `name` 索引。
- **合规映射规则**：适配器在 `search` 阶段把平台字段映射为 `playable` / `downloadable`，拿不准时保守置 `false` 并写 `unavailable_reason`；VIP/付费/试听片段一律不可下载；适配器内不得出现绕过 VIP/付费/DRM 的逻辑。

### 4.1 内置适配器（P0）

以下搜索入口与播放地址解析均已于 2026-12-20 在本机实测（curl + 端到端 `/api/stream` Range 206 冒烟）；"映射规则"列即代码中的实现口径，保守优先（拿不准即 `false`）。

| source | 搜索入口（实测） | playable / downloadable 判定（实测） | 播放/下载地址解析（实测） | 风险备注 |
| --- | --- | --- | --- | --- |
| `audius`（公开授权） | `GET https://api.audius.co/v1/tracks/search?query=&limit=&app_name=magic-fetch` | `playable=is_streamable and not is_stream_gated`；`downloadable=playable and is_downloadable and not is_download_gated` | `GET .../v1/tracks/{id}/stream?app_name=magic-fetch`（302 → CDN，`audio/mpeg`） | 无需 key；免费曲目 |
| `ccmixter`（公开授权） | `GET https://ccmixter.org/api/query?f=json&limit=&search=` | 存在 CC 授权音频文件即可播；`downloadable=true` | `files[].download_url` 直链（须带浏览器 UA + `Referer: https://ccmixter.org/`，否则 403）；记录 `license_name/license_url` | CC BY-NC 等授权须保留展示；CDN 速度较慢（实测约 13KB/s） |
| `netease` | `GET https://music.163.com/api/search/get/web?s=&type=1&limit=&offset=0`（UA + `Referer: https://music.163.com/`） | `fee ∈ {0, 8}` 视为免费可播可下（实测 outer/url 返回 `audio/mpeg`）；`fee ∈ {1, 4}` 或缺失一律不可用，原因「VIP/付费内容暂不支持试听与下载」 | `GET https://music.163.com/song/media/outer/url?id={id}.mp3`（302 → CDN，带 Referer） | fee=1 时 outer/url 跳 404 HTML，不尝试绕过；搜索接口不返回封面 |
| `qqmusic` | 主：`GET https://shc.y.qq.com/soso/fcgi-bin/client_search_cp?w=&format=json&p=1&n=`（`Referer: https://y.qq.com/`；原 `c.y.qq.com` 于 2026-12-27 实测固定返回 HTTP 500 空响应）；回退：`POST https://u.y.qq.com` / `https://u6.y.qq.com` `/cgi-bin/musicu.fcg`（`music.search.SearchCgiService` / `DoSearchForQQMusicDesktop`，`req.code=2001` 或 `code=0` 但 `is_filter` 非 0 的假空视为被限流并换下一路由，记住上次成功路由） | 旧接口 `pay.payplay == 0`、网关 `pay.pay_play == 0` 视为免费可播可下；否则不可用并标原因 | `GET https://u.y.qq.com/cgi-bin/musicu.fcg?data=...`（`vkey.GetVkeyServer` / `CgiGetVkey`，guid `1000000000`，uin `0`）；`purl` 为空 → `TrackNotPlayableError`；URL = `sip[0] + purl`，m4a 实测 206 `audio/mp4`；`expires_at` 取 20 分钟后 | 免费曲目范围有限（热门曲多为 payplay=1）；vkey 有时效，靠流代理解析缓存+过期重试；旧 Web CGI 与新网关都会波动（网关按 IP 间歇 2001 风控） |
| `kugou` | `GET https://mobiles.kugou.com/api/v3/search/song?format=json&keyword=&page=1&pagesize=`（`mobilecdn` 不可达） | **仅元数据**：实测匿名 `play/getdata` 返回 `err_code 30020`（需登录态/设备指纹），按合规边界不绕过 → 全部条目 `playable=False`、`downloadable=False`，原因「酷狗当前需登录后才能播放与下载，仅支持查看搜索结果」 | 无（`resolve_*` 恒抛 `TrackNotPlayableError` / `TrackNotDownloadableError`） | 平台若未来开放匿名免费取流，再补解析实现；当前搜索结果仅作元数据展示 |
| `kuwo` | `GET http://search.kuwo.cn/r.s?all=&ft=music&itemset=web_2013&client=kt&pn=0&rn=&rformat=json&encoding=utf8`（单引号 JSON，`ast.literal_eval` 解析；`&nbsp;`/`&` 清洗）；新版 `www.kuwo.cn` API 需 cookie/csrf | `PAY == "0"` 视为免费可播可下；否则不可用并标原因 | `GET http://antiserver.kuwo.cn/anti.s?type=convert_url&format=mp3&response=url&rid=MUSIC_{rid}`（带 Referer）→ 返回 mp3 直链（实测 206 `audio/mpeg`）；返回非 `http` 文本 → `TrackNotPlayableError` | 旧接口可用；封面由 `web_albumpic_short` 拼 `https://img4.kuwo.cn/star/albumcover/{path}` |
| `migu` | `GET https://pd.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do?ua=Android_migu&version=5.0.1&text=&pageNo=1&pageSize=&searchSwitch={"song":1}`（UA `okhttp/3.4.1` + `channel: 0146951`）；会忽略 `pageSize` 固定返回一页，适配器按 `limit` 截断 | `vipType` 为空/`0` 视为免费可播可下；`1` 等一律不可用并标原因；搜索无时长字段（`duration_ms=None`） | `GET https://app.pd.nf.migu.cn/MIGUM2.0/v1.0/content/sub/listenSong.do?channel=0146951&copyrightId=&contentId=&toneFlag=LQ&resourceType=2&netType=00`（`follow_redirects=False`）：免费曲目 302 → CDN 地址（实测 206 `audio/mpeg`）；VIP 返回 200 JSON「暂不提供试听地址」→ `TrackNotPlayableError` | 旧 `cms_search_do` 已跳转、`listen-url/h5` 返回混淆 hex，均不用；封面取 `imgItems` 中 `imgSizeType=03` |

## 5. HTTP API 契约（本地 sidecar，前缀 `/api`）

- 通用：JSON；鉴权头 `X-Magic-Fetch-Token`（`/api/stream/{id}` 另支持 `?token=`）；错误统一 `{"error": {"code": "...", "message": "中文可读"}}`；FastAPI 自动生成 `/openapi.json`，导入 Apifox 维护接口用例。
- `GET /api/health` → `{"status":"ok","version":"...","data_dir":"..."}`（就绪探测也可不带 token 仅限 health；其余一律校验）。
- `GET /api/sources` → `[{name, display_name, is_public_licensed, enabled, last_error?}]`；`PATCH /api/sources/{name}` body `{"enabled": bool}`。
- `GET /api/search?q=&limit=20&sources=a,b` → `{"items":[TrackDTO], "failures":[{"source","message"}]}`；搜索同时 upsert 入 `tracks`。
- `GET /api/library?q=&source=&status=all|downloaded|not_downloaded&page=1&page_size=50` → `{"items":[TrackDTO],"total":n}`。
- `GET|HEAD /api/stream/{track_id}?token=...` → 代理流（支持 `Range`，返回 200/206 与 `Content-Type/Content-Length/Content-Range/Accept-Ranges`，`Cache-Control: no-store`）。
- `POST /api/downloads` body `{"track_ids":[1,2]}` → `{"tasks":[DownloadDTO]}`；不可下载返回 409 `TRACK_NOT_DOWNLOADABLE`；已有进行中/已完成任务时复用（去重）。
- `GET /api/downloads?active=1` → `{"items":[DownloadDTO]}`（Flutter 活跃时每 600ms 轮询）。
- `POST /api/downloads/{id}/retry`、`POST /api/downloads/{id}/cancel` → `DownloadDTO`（仅失败/取消可重试；仅 pending/downloading 可取消）。
- `DELETE /api/tracks/{track_id}/file` → 删除已下载的本地文件与对应 downloads 记录（按记录的 `file_path`，不受当前下载目录限制），曲目元数据保留。
- `GET /api/settings` → `{"download_dir":"...","data_dir":"..."}`；`PUT /api/settings` body `{"download_dir":"..."}`（校验可写）。
- DTO 要点：`TrackDTO` = 列表字段 + `id`、`downloaded: bool`、`download_status: str|null`、`local_path: str|null`（仅 done 且文件存在时返回）。`DownloadDTO` = `id, track_id, title, artist, status, received_bytes, total_bytes|null, file_path|null, error|null`。

## 6. 关键流程

### 6.1 聚合搜索
1. Flutter `GET /api/search`。
2. `SearchService` 取已启用源（注册表 ∩ `source_configs`）。
3. `asyncio.gather(..., return_exceptions=True)` 并发调用；单源总超时 8s；异常转 `failures`。
4. 结果按 `(source, source_track_id)` 单事务 upsert，保留既有 `id`。
5. 返回 `items`（保持源顺序，支持来源过滤）+ `failures`。

### 6.2 试听流代理
1. Flutter 播放 `http://127.0.0.1:<port>/api/stream/<track_id>?token=<token>`（`audioplayers` `UrlSource` + `mimeType`）。
2. 校验曲目存在且 `playable=true`；`StreamCache`（内存 dict，`now + 60s < expires_at` 才复用）取 `StreamInfo`。
3. 用适配器给出的 headers 向上游发起 `GET/HEAD`，只透传客户端的 `Range`；不转发 token。
4. 上游 401/403/404/410 → 失效缓存、重新解析一次并重试一次；仍失败 → 502 `STREAM_UNAVAILABLE`。
5. 以分块 `StreamingResponse` 回传，透传状态码与 `Content-*`/`Accept-Ranges`。

### 6.3 下载
1. `POST /api/downloads` 校验每个 `track_id` 存在且 `downloadable=true`；创建 `pending` 任务入队（同一曲目活跃任务去重）。
2. `DownloadManager` 单工作协程（并发 1，礼貌抓取）：`downloading` → `resolve_download` → 流式写入 `<download_dir>/<最终名>.part` → 进度写入内存（每 600ms 序列化时读）+ 节流落库 → 成功后 `os.replace` 为最终文件、写 `file_path/file_size/format`、置 `done`；失败删除 `.part`、置 `failed` 与中文 `error`；取消标志置 `cancelled`。
3. 文件名：`{artist} - {title} [{display_name}].{ext}`；替换 `<>:"/\|?*` 与控制字符为 `_`，去尾部点/空格，Windows 保留名（CON/PRN/AUX/NUL/COM1-9/LPT1-9）前置 `_`，总长截断 120 字符，重名加 ` (2)`；最终路径必须 `resolve()` 在下载目录内。
4. 启动恢复：上次残留的 `downloading` 置 `failed`（“服务中断”），`pending` 重新入队。

### 6.4 本地播放与删除
- `downloaded=true` 且有 `local_path`：Flutter 用 `DeviceFileSource(local_path)` 播放；否则用流代理地址试听。
- 删除文件需界面二次确认；服务端按下载记录里的 `file_path` 删除，不再校验是否位于当前下载目录（更改下载目录后旧文件仍可删除）。
- 打开本地目录：Flutter 通过 `FolderOpener`（`WindowsFolderOpener` 调 `explorer.exe`）实现——已下载曲目用 `/select,` 在资源管理器中定位文件，设置页直接打开当前下载目录；路径不存在时返回 `false` 并提示。

### 6.5 本地页扫描
1. `LocalMusicController.reload()` 调 `GET /api/settings` 取当前 `download_dir`。
2. 用 `LocalMusicScanner`（`IoLocalMusicScanner`）列出该目录顶层的音频文件（`mp3/m4a/aac/flac/wav/ogg/opus/wma`，不递归子目录），按修改时间倒序；目录不存在返回空列表。
3. 文件名按 `歌手 - 歌名 [来源].ext` 解析展示（解析失败展示去扩展名文件名）；播放时构造 `downloaded=true` 的 `TrackDto` 走 `PlayerController` 本地文件播放，队列为当前列表。
4. 进入「本地」页、下载完成、手动刷新时重新扫描；支持在资源管理器中定位文件与打开下载目录。

## 7. Flutter 应用设计

- 依赖（最小集）：`http`、`provider`、`audioplayers`、`file_selector`（选下载目录）；开发依赖 `flutter_test`。不引入 sqflite/drift（不直读库）。
- 目录（按业务概念）：

```
lib/
  main.dart
  core/        api_client.dart, models.dart, sidecar_manager.dart, app_controller.dart, folder_opener.dart, local_music_scanner.dart
  features/
    search/    search_page.dart, search_controller.dart
    library/   library_page.dart, library_controller.dart
    local/     local_page.dart, local_controller.dart
    player/    player_controller.dart, player_bar.dart
    settings/  settings_page.dart
```

- `SidecarManager`：按第 2 节启动/健康检查/清理；向 `AppController` 暴露 `starting | ready | failed` 状态、`baseUrl`、`token`。
- `PlayerController`：持有单个 `AudioPlayer`、播放队列与当前下标；方法 `playTrack(track, queue)`、`toggle`、`next`、`previous`、`seek`、`setVolume`；曲目结束后自动下一首。`AudioplayersBackend` 将进度更新器设为 `TimerPositionUpdater(250ms)`（替代默认的每帧查询），列表页用 `context.select<PlayerController, PlaybackSelection>` 仅订阅当前曲目与播放状态，进度变化只刷新 `PlayerBar`。
- `DownloadController`：存在活跃任务时每 600ms 轮询 `/api/downloads?active=1`，无活跃任务停止轮询。
- 页面：左侧 `NavigationRail`（搜索 / 曲库 / 本地 / 视频 / 设置）；底部常驻 `PlayerBar`；搜索页含勾选下载、试听按钮、来源筛选与失败源提示；曲库页含本地搜索、来源/下载状态筛选、在本地目录打开、删除本地文件；本地页扫描下载目录音频并提供播放/定位/刷新；视频页含解析预览、导出记录与进度；设置页含下载目录选择、打开本地目录与源启停。
- 状态：空库、服务未就绪、搜索无结果、全部源失败均有中文空/错误态，不崩溃。

## 8. 打包与交付

1. `pyinstaller packaging/server.spec`：`--onedir --windowed --name magic-fetch-server`，收集 uvicorn 隐式导入，产物 `dist/magic-fetch-server/`。
2. `flutter build windows --release` 产物在 `build/windows/x64/runner/Release/`。
3. 构建脚本 `scripts/build_windows.ps1` 把 `dist/magic-fetch-server/` 复制为 `Release/sidecar/`，压缩为绿色包；安装器（Inno Setup）作为可选步骤。
4. 用户侧：解压/安装后双击 Flutter exe；数据写入 `%LOCALAPPDATA%\magic-fetch`，应用目录可只读。
5. 体积目标 ≤150MB（Flutter release + sidecar onedir）；实测后回写。

## 9. 异常与边界清单

| 场景 | 行为 |
| --- | --- |
| 单源超时/报错/解析失败 | 记入 `failures`，其余源正常返回 |
| 全部源失败 | `items=[]` + `failures`，界面提示“所有音源暂不可用” |
| 源被禁用/插件缺失 | 不参与搜索；本地曲库与播放不受影响 |
| token 缺失/错误 | 401 `UNAUTHORIZED` |
| 端口被占 / sidecar 启动失败 | 换端口重试 ≤3 次；仍失败展示日志尾部与重试按钮 |
| sidecar 崩溃/被结束 | 健康检查连续失败 → 断开态，允许手动重启；父进程消失时 sidecar 自行退出 |
| 试听直链过期 | 上游 401/403/404/410 → 重解析一次重试；仍失败 502 + 中文提示 |
| 曲目不可播/不可下载 | 服务端强制校验（不仅靠 UI）：409/404 + `unavailable_reason` |
| 磁盘写满 / 网络中断 | 任务 `failed` + 原因，保留其它任务；可重试 |
| 重复下载/并发请求同一曲目 | 复用活跃或已完成任务 |
| 下载完成前退出应用 | 启动恢复把残留 `downloading` 置 `failed`，可重试 |
| 非法文件名/路径穿越 | 清洗 + 下载目录内路径校验 |
| 数据库迁移失败 | 启动失败并输出可读日志，不破坏旧库（事务回滚） |
| 下载目录被删/不可写 | 设置校验拦截；下载时报 `failed` |

## 10. 测试策略

- **Python**：`pytest`。适配器用 `httpx.MockTransport` + fixture 离线测；文件名清洗、注册表失败隔离、Repository/迁移幂等（临时测试库）、Token 鉴权与错误体、下载管理器（本地 stub 音频服务器）、流代理（`Range` → 206、过期重试）均有自动化测试。
- **Flutter**：`flutter test`（模型解析、Controller 用 Fake ApiClient、页面空态/列表/下载态 widget 测试）；音频播放与代理流为手动实际运行确认。
- **接口**：FastAPI `/openapi.json` 导入 Apifox，按模块建正常/边界/异常用例，本地起 sidecar 跑通；接口变更先改契约再同步用例。
- **验收**：按 `docs/requirements.md` AC-01~AC-08 逐项勾验，留存命令输出/截图。

## 11. 里程碑（编码顺序，小步迭代）

1. **M1** Python 脚手架 + 配置 + SQLite 迁移 + 领域模型 + 测试。
2. **M2** `MusicSource` 契约 + 注册表 + `HttpSource` + Audius、ccMixter 适配器（mock 测试）。
3. **M3** FastAPI 服务：token 鉴权、sources/search/library/settings + 测试。
4. **M4** 下载管理器 + 流代理 + 基础 CLI + 测试。
5. **M5** 五家主流平台适配器：逐个 spike 实测并实现（网易云 → QQ 音乐 → 酷狗 → 酷我 → 咪咕）+ mock 测试。
6. **M6** Flutter 应用：SidecarManager、搜索页、曲库页、播放器、设置页。
7. **M7** 打包脚本（PyInstaller + Flutter + sidecar 合并）与干净目录/无 Python 环境验证。
8. **M8（P1）** 外部插件目录加载。

## 12. 编码前/中待验证 spike

1. ~~五家平台“搜索 → 解析播放地址 → 实际取流”匿名可用性与免费范围~~ **已完成（2026-12-20）**：网易云（fee 0/8）、QQ 音乐（payplay 0 + vkey）、酷我（PAY 0 + anti.s）、咪咕（vipType 空/0 + listenSong 302）可匿名搜索并取流 206；酷狗仅搜索匿名可用，取流需登录（err_code 30020）→ 仅元数据适配器。
2. Flutter Windows + `audioplayers` 播放本地代理 HTTP 流、`Range` 拖动进度。
3. PyInstaller `--windowed` sidecar 被 Flutter 拉起、健康检查、退出清理、日志落盘。
4. 环境准备：安装 Flutter SDK、Visual Studio C++ 桌面开发组件、Inno Setup（可选）。
