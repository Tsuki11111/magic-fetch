# 0004 在线试听历史、清空历史、搜索会话不落库与搜索页下载交互（v1.6）

- 日期：2026-12-22
- 状态：**已确认并实现**（方案 A，2026-12-22；需求见 `docs/requirements.md` v1.6 §5.11–§5.14、AC-13～AC-17）
- 关联：`docs/design/0001-mvp-architecture.md`、`docs/design/0002-bilibili-audio-export.md`、`docs/design/0003-bilibili-video-mp4-export.md`

## 1. 背景与目标

v1.5 及之前，「历史」页展示的是 `tracks` 全表——搜索时 `SearchService` 就把所有抓取结果 `upsert_tracks` 落库，导致搜过没播过的歌也一直留在历史与数据库里。v1.6 要完成四件事：

1. **历史 = 在线试听历史**：只有未下载曲目经本地代理在线试听（`GET /api/stream/{track_id}` 成功拉流）才计入历史；本地文件播放（已下载曲目、本地页文件、B 站导出 m4a）不写入、不更新历史；旧数据不回溯，升级后历史初始为空。
2. **清空历史**：历史页新增「清空历史」（带确认），清空全部试听记录，并删除数据库中「未下载且无下载记录」的曲目数据；不删除任何本地文件、导出文件、下载记录。
3. **搜索结果不落库（方案 A）**：搜索抓取结果只保留在服务端内存的「待定曲目会话」中；仅在线试听成功或加入下载队列时落库；新搜索 / 离开搜索页 / 服务重启自动丢弃未持久化结果。
4. **搜索页下载交互**：默认每行最右「下载」按钮单曲入队；列表上方「多选」开关进入多选模式（复选框 + 选中条），「下载所选」入队成功后自动退出多选。
5. **设置页数据目录**：「数据目录」行新增「打开本地目录」按钮。

## 2. 方案 A 摘要

- 新增内存结构 `PendingTrackStore`（每个服务进程一份）：保存本轮搜索抓取、尚未落库的曲目，键为保留负区间的临时 ID：`PENDING_ID_BASE = -(1 << 52)`，每次分配递减 1（SQLite / Dart VM 的 64 位整数范围内，且远离 Dart 本地页 `-(path.hashCode+1)` 的取值区间）。
- 搜索时：命中数据库中已有曲目（按 `(source, source_track_id)`）直接复用数据库记录（保留原 id、已下载/历史状态）；新曲目分配临时 ID 存入待定会话。**不写库**。
- 持久化时机只有两种：
  - 在线试听：`StreamProxy.open_stream` 对临时 ID 先只读解析并向上游拉流（不提前落库、HEAD 不落库不记历史）；`GET` 成功打开上游流（上游状态 < 400）后，按**原临时 ID 作为显式 rowid** 写入 `tracks` 并写 `played_at`。Flutter 侧 `track.id` 全程不变。
  - 加入下载队列：`DownloadManager.create_tasks` 对每个 id 先查库，再查待定会话；待定曲目按原 ID 落库后再创建下载任务。任务 `track_id` 与搜索行 id 一致，下载轮询进度匹配零改动。
- 会话生命周期：`SearchService.search` 开始新一轮时清空上一轮待定会话（单调递增临时 ID，旧 ID 不复用）；`DELETE /api/search/session` 清空当前会话（Flutter 离开搜索页时调用）；服务进程退出时内存自然释放。
- 历史与清空：`tracks` 增加 `played_at`；`GET /api/library` 只查 `played_at IS NOT NULL`，按 `played_at DESC, id DESC`；`DELETE /api/library/history` 清空 `played_at` 并删除无下载记录的曲目。
- CLI：`search` 不再落库，新增 `--download 序号[,序号]` 在同一进程内完成下载；`download <track_id>` 仍可用于已落库曲目 ID。

## 3. 数据模型与迁移

### 3.1 迁移 `magic_fetch/library/migrations/0004_play_history.sql`

```sql
-- 0004 在线试听历史：记录最近试听时间；清理历史遗留的「仅搜索、无下载记录」曲目
ALTER TABLE tracks ADD COLUMN played_at TEXT;
CREATE INDEX IF NOT EXISTS idx_tracks_played_at ON tracks(played_at);
DELETE FROM tracks WHERE id NOT IN (SELECT DISTINCT track_id FROM downloads);
```

- `played_at`：UTC ISO8601（与现有 `_utc_now()` 一致），`NULL` 表示未试听；每次在线试听成功拉流更新为当前时间（重复试听只保留一条记录，更新时间并置顶）。
- 旧数据：所有旧曲目 `played_at` 均为 `NULL`，不回溯；迁移同时删除既未下载、也无任何下载记录（`downloads` 表中无该 `track_id`）的旧搜索遗留行（符合「旧历史从空开始」与「搜索数据不留库」）；有下载记录（含失败/取消/已下载）的曲目保留。
- `TrackRecord` 不新增 `played_at` 字段（列表/详情不需要展示时间）；`_row_to_track` 忽略新列。如后续需展示播放时间再扩展 DTO。

### 3.2 负 ID 写入说明

- SQLite 普通 `INTEGER PRIMARY KEY` 允许显式负 rowid；`AUTOINCREMENT` 只影响自动分配的正向序列，显式插入负值不会改变后续自增。`insert_track_with_id(id, track)` 显式带上 `id` 列插入，`played_at` 初始为 `NULL`。
- 需要在仓储测试中验证：插入负 ID 后，下一次普通 `upsert_tracks` 新曲目仍获得大于既有值的正 ID；`get_track(负 ID)` 可正常读取。

## 4. Python 端设计

### 4.1 新模块 `magic_fetch/service/pending_tracks.py`

```python
PENDING_ID_BASE = -(1 << 52)

@dataclass(frozen=True)
class PendingTrack:
    id: int
    track: Track

class PendingTrackStore:
    def begin_session(self) -> int: ...      # 清空上一轮，返回丢弃数量
    def add(self, track: Track) -> int: ...  # 同会话内按 (source, source_track_id) 去重，返回临时 ID
    def get(self, track_id: int) -> Track | None: ...
    def clear(self) -> int: ...              # 清空当前会话，返回移除数量
    def persist(self, track_id: int, repository: Repository) -> TrackRecord | None:
        """临时曲目按原 ID 写入 tracks 并移出待定表；不存在返回 None。"""
    def __len__(self) -> int: ...
```

- 实例由 `create_app` 创建并注入 `SearchService`、`DownloadManager`、`StreamProxy`（各构造函数增加可选参数 `pending_store`，缺省自动新建，兼容既有单测）。
- 单进程单事件循环访问，无锁；搜索会话仅保存一轮结果（7 源 × limit ≤ 350 条），内存开销可忽略。

### 4.2 仓储 `magic_fetch/library/repository.py`

- `get_track_by_key(source, source_track_id) -> TrackRecord | None`。
- `insert_track_with_id(track_id: int, track: Track) -> TrackRecord`：显式 `id` 插入（若该 id 已存在返回现有记录；唯一键冲突时抛 `sqlite3.IntegrityError`，正常流程不会发生）。
- `mark_track_played(track_id: int, played_at: str | None = None) -> None`：`UPDATE tracks SET played_at = ? WHERE id = ?`。
- `list_tracks(..., played_only: bool = False)`：`played_only=True` 时加 `t.played_at IS NOT NULL`，排序改为 `t.played_at DESC, t.id DESC`；其余关键词/来源/下载状态筛选与分页逻辑不变（`status` 的 `_DOWNLOADED_EXISTS` 沿用）。
- `clear_history() -> tuple[int, int]`：单事务内
  1. `UPDATE tracks SET played_at = NULL WHERE played_at IS NOT NULL` → `cleared`；
  2. `DELETE FROM tracks WHERE id NOT IN (SELECT DISTINCT track_id FROM downloads)` → `removed_tracks`（此时所有剩余曲目均为未试听，无下载记录的即「未下载且无下载记录」；有任意下载记录——含失败/取消/已下载——的保留）。
  - 不触碰 `downloads`、`settings`、`video_exports`、本地文件。

### 4.3 搜索 `magic_fetch/service/search_service.py`

- `SearchService(repository, registry, *, pending_store=None, per_source_timeout=8.0)`。
- `search()`：并发抓取、失败隔离、排序与过滤不变；抓取结束后：
  1. `pending_store.begin_session()` 丢弃上一轮临时曲目；
  2. 对每个 `Track` 查 `repository.get_track_by_key`：
     - 已存在：复用 `TrackRecord`（可调用 `upsert_tracks` 刷新元数据但不改变 id 与 `played_at`；实现上直接用已有记录或刷新非关键字段，行为与旧版一致地更新元数据，保留 `played_at`）；
     - 不存在：`temp_id = pending_store.add(track)`。
- 返回 `SearchResult.items: list[SearchTrack]`（`SearchTrack` 含 `id`、`track: Track`、`record: TrackRecord | None`；`record is None` 表示待定曲目），保留 `failures`。
- API 路由 `GET /api/search`：`record` 非空走 `library_service.to_dtos([record])`；待定为 `TrackDTO(id=临时ID, …, downloaded=False, download_status=None, local_path=None)`。

### 4.4 流代理 `magic_fetch/streaming/proxy.py`

- 构造函数增加 `pending_store: PendingTrackStore | None = None`。
- `open_stream(track_id, ...)`：
  1. 取曲目：`repository.get_track(track_id)`；不存在时只读取 `pending_store.get(track_id)`（临时曲目不提前落库；`HEAD` 探测也走此路径且不落库）；
  2. 既有可播校验、上游解析/重试/Range/HEAD 逻辑不变；
  3. 上游成功打开且 `method.upper() != "HEAD"` 时：临时曲目先 `pending_store.persist(track_id, repository)` 按原 ID 落库，再调用 `repository.mark_track_played(track_id)`（Range 续传/拖动再次拉流会更新最近试听时间，仍只保留一条记录）；HEAD 探测与上游失败均不落库、不记历史。
- 已下载曲目（Flutter 直接播本地文件）不经过本接口，因此不会写入或更新历史，符合「仅在线试听」。

### 4.5 下载管理 `magic_fetch/download/manager.py`

- 构造函数增加 `pending_store: PendingTrackStore | None = None`。
- `create_tasks(track_ids)`：每个 id 先 `repository.get_track`；不存在则 `pending_store.persist(id, repository)`；再按既有逻辑校验 `downloadable`、复用/创建任务。落库后 `downloads.track_id` 与临时 ID 相同，`_to_dto`、轮询、重试、取消、删除本地文件均无需改动。
- 任务失败/取消后曲目仍在 `tracks`（有下载记录），不被清空历史以外逻辑删除。

### 4.6 历史与清空服务 `magic_fetch/service/library_service.py`

- `list_tracks(...)` 传 `played_only=True`。
- `clear_history() -> CleanupResult`：调用 `repository.clear_history()`，返回 `{cleared, removed_tracks}`。

### 4.7 服务与路由 `magic_fetch/service/app.py`、`context.py`、`schemas.py`

- `create_app` 创建 `pending_store = PendingTrackStore()`，注入 `SearchService`、`StreamProxy`、`DownloadManager`；`AppContext` 保存 `pending_store`（供路由使用）。
- 新增 DTO：
  - `SearchSessionClearDTO(removed: int)`
  - `HistoryClearDTO(cleared: int, removed_tracks: int)`
- 新增路由（均需 `require_token`）：
  - `DELETE /api/search/session` → 清空待定会话，返回 `{"removed": n}`（幂等）。
  - `DELETE /api/library/history` → 清空试听历史并清理未下载且无下载记录的曲目，返回 `{"cleared": n, "removed_tracks": m}`。
- 既有 `GET /api/search`、`POST /api/downloads`、`GET/HEAD /api/stream/{track_id}`、`GET /api/library` 路径与字段保持兼容；`GET /api/library` 语义变为「在线试听过的曲目」。

### 4.8 CLI `magic_fetch/cli/main.py`

- `search`：不再落库；打印结果（序号、来源、歌名、歌手、时长、试听、下载、曲目 ID 列显示临时 ID 或数据库 ID 并标注来源）；新增 `--download` 选项，接受逗号分隔序号（如 `--download 1,3`），在同一进程内将对应待定/已存在曲目入队下载并等待完成（复用 `_download` 的等待逻辑），进程结束未下载的待定曲目自然丢弃。
- `download <track_id...>`：仍按数据库已落库曲目下载；帮助文案注明「按曲目 id 下载（仅已落库曲目）」。
- `search` 说明文案由「搜索曲目并写入本地曲库」改为「搜索曲目（结果不落库，可用 --download 直接下载）」。

## 5. Flutter 端设计

### 5.1 模型与 API 客户端

- `core/models.dart`：新增 `HistoryClearDto { int cleared; int removedTracks; }`（`fromJson` 兼容 `cleared` / `removed_tracks`）。
- `core/api_client.dart`：
  - `Future<int> clearSearchSession()` → `DELETE /api/search/session`，返回 `removed`；
  - `Future<HistoryClearDto> clearHistory()` → `DELETE /api/library/history`。

### 5.2 控制器

- `SearchController.endSession()`：调用 `clearSearchSession()`，异常静默（不影响切页）；`search()` 行为不变（服务端自动开启新会话）。
- `LibraryController`：新增 `Future<HistoryClearDto?> clearHistory()`：调用 API；成功则重置 `query=''`、`sourceFilter=null`、`statusFilter='all'`、清空列表并重新加载（或直接用返回值置空列表与 `total=0`）；失败设置 `error` 并返回 `null`。

### 5.3 搜索页 `features/search/search_page.dart`

- 状态新增 `bool _multiSelect = false`。
- 结果计数行（`搜索结果 · N 首可下载` + `关键词「…」`）：右侧新增文字按钮「多选」；处于多选模式时文案为「完成」。切换：
  - 进入：`_multiSelect = true`；
  - 退出（点「完成」/再次点开关）：`_multiSelect = false` 且清空 `_selectedIds`。
- 行布局：
  - 仅 `_multiSelect == true` 时行首显示 `Checkbox`（下载中/已下载不可选，禁用样式同旧版）；默认模式不显示复选框。
  - 行尾（最右侧）：
    - 有活跃下载任务：状态文字 + 进度条 + 取消按钮（沿用）；
    - 已下载：绿色「已下载」胶囊；
    - 下载失败/已取消：状态文字 +「重试」；
    - 其余（可下载且无任务）：新增小号胶囊按钮「下载」，点击 `downloads.enqueue([track.id])`，成功提示「已加入下载队列」，失败提示 `downloads.error`。
  - 多选模式下行尾保持上述状态/「下载」按钮不变。
- 选中提示条：仅在 `_multiSelect && _selectedIds.isNotEmpty` 时显示（已选 N 首 / 取消选择 / 下载所选）；「下载所选」入队成功后清空勾选并退出多选；「取消选择」只清空勾选保持多选。
- 发起新搜索 `_submit()`：清空勾选并退出多选。

### 5.4 应用外壳 `app/lib/app.dart`

- `HomeShell._onSelect`：
  - 离开搜索页（`previous == 0 && value != 0`）：`unawaited(app.search.endSession())`；
  - 切到历史页（`value == 1`）：`unawaited(app.library.reload())`，让在线试听后切到历史即可看到新记录。
- 其余布局、侧栏、播放条不变。

### 5.5 历史页 `features/library/library_page.dart`

- 头部（计数胶囊左侧或右侧）新增 `TextButton`「清空历史」：`library.total == 0 || library.loading` 时禁用。
- 点击弹 `AlertDialog`：标题「清空历史」，说明「将清空全部播放历史，并清理未下载且无下载记录的曲目数据。\n\n不会删除任何本地文件、导出文件与下载记录。」；操作「取消」/ `FilledButton`「清空」。
- 确认后调用 `library.clearHistory()`：成功清空输入框并提示 `已清空历史` 或 `已清空历史，清理 N 首曲目`（`removedTracks > 0` 时）；失败沿用错误提示。空状态沿用「还没有历史记录，去「搜索」页搜首歌吧」。
- 行内展示、筛选、分页、打开本地目录、删除本地文件、播放保持不变（数据源已由服务端过滤为试听历史）。

### 5.6 设置页 `features/settings/settings_page.dart`

- 「数据目录（数据库与日志）」行尾部新增 `OutlinedButton.icon`「打开本地目录」（`Icons.folder_open_rounded`）：`_loading || _settings == null` 时禁用；点击调用 `app.folderOpener.openDirectory(_settings!.dataDir)`，失败提示「无法打开数据目录，请检查目录是否存在」。不提供「选择目录」。

## 6. 测试计划

### 6.1 Python（pytest）

- 迁移/仓储：`0004` 后 `played_at` 列与索引存在；旧的无下载记录曲目被清理、有下载记录的保留且 `played_at IS NULL`；`insert_track_with_id` 负 ID 可读且后续自增仍为正；`mark_track_played` 更新时间；`list_tracks(played_only=True)` 只返回已试听且按最近试听倒序，叠加关键词/来源/状态筛选与分页；`clear_history` 返回 `(cleared, removed_tracks)`，保留有下载记录曲目（含失败/取消），不删除 `downloads` 行。
- 待定会话：`PendingTrackStore` begin_session 覆盖旧会话、add 去重与单调负 ID、get、clear、persist 后移出待定表且 id 保持。
- 搜索：`SearchService.search` 不新增数据库曲目；与库中已有曲目重复时复用库记录（保留已下载状态与 id）；新曲目返回临时负 ID；上一轮待定会话被覆盖。
- 下载/流：从临时 ID 创建下载任务会按原 id 落库并返回同一 `track_id`；`GET /api/stream/临时ID` 成功拉流后曲目落库且 `played_at` 写入，`HEAD` 不写；重复 GET 更新时间；本地文件播放（不经过 stream）不产生 `played_at`。
- API：`GET /api/library` 只返回试听过曲目并按最近试听倒序；`DELETE /api/search/session` 返回 removed 且幂等/需 token；`DELETE /api/library/history` 返回计数/需 token；既有路由契约不破坏。
- CLI：`search` 不落库；`search --download 1` 同进程下载完成并落库；`download <id>` 对已落库曲目仍可用；序号越界给中文错误。
- 更新既有测试：原先断言「搜索即入库」的用例改为通过试听/下载入队落库或断言不落库。

### 6.2 Flutter（flutter test）

- 搜索页：默认不渲染 `Checkbox`，可下载行显示「下载」按钮，点击调用 `POST /api/downloads` 入队并提示；已下载显示胶囊、失败显示重试；点「多选」进入后出现复选框与选中条，勾选后「下载所选」入队成功自动退出多选并按新复选框消失断言；手动「完成」与重新搜索会清空勾选并退出。
- 历史页：有数据时显示「清空历史」，点击弹窗确认后调用 `DELETE /api/library/history`，提示包含清理数量并显示空状态；取消不调用；空历史时按钮禁用。
- 设置页：数据目录行有「打开本地目录」按钮，点击调用 `FolderOpener.openDirectory(dataDir)`；失败提示；下载目录行按钮仍工作（更新既有测试中「打开本地目录」按钮定位）。
- API/控制器：`clearSearchSession` / `clearHistory` 请求方法与解析；`SearchController.endSession` 异常静默；`LibraryController.clearHistory` 重置筛选与列表。
- 壳：离开搜索页触发 `DELETE /api/search/session`；切到历史页触发 `GET /api/library` 刷新（测试 Mock 增加对应路由）。

### 6.3 实际运行

- 打包 Windows 应用并部署 `D:\MusicFetch`，真实网络搜索 → 查 SQLite：`tracks` 不新增、历史为空；在线试听一首 → `tracks` 出现该曲目且 `played_at` 非空、历史页出现并置顶；重复试听同一首仍一条；播放本地文件不改变历史；删除/清空历史后 `tracks` 仅留下载相关曲目、本地文件仍在；搜索页单曲「下载」与多选批量入队正常；设置页两个「打开本地目录」按钮分别打开下载目录与数据目录。

## 7. 风险与边界

- **迁移删除旧数据**：迁移 `0004` 会删除旧的仅搜索无下载记录曲目（不可恢复，但符合 v1.6 决策）；已下载/有下载记录的曲目不动。
- **服务重启使待定结果失效**：搜索结果对应的临时 ID 在服务重启后失效，再点下载/试听会得到 `404 TRACK_NOT_FOUND`，Flutter 提示「曲目不存在」；重新搜索即可。Flutter 侧错误文案沿用服务端中文消息。
- **试听请求计数口径**：以 `GET /api/stream/{id}` 成功打开上游流为准；Range 续传/拖动只更新时间戳（单条记录）；HEAD 不记；起播失败（上游报错/超时）不记。
- **临时 ID 冲突**：保留区间 `-(2^52)` 起单调递减，不会与数据库正 ID 或 Dart 本地页负 ID 冲突；单轮搜索 id 数量有限。**（2026-12-23 修复补充）** 待定曲目落库后负 ID 会长期保留，而 `_next_seq` 进程重启后会从 0 重来，可能与历史负 ID 撞号：`PendingTrackStore.for_repository(repository)` 通过 `Repository.lowest_negative_track_id()` 取 `tracks.id` 与 `downloads.track_id` 的最小负值，在其之下续号；`create_app`、`SearchService` 默认构造与 CLI `search` 均使用该方式。
- **列表/轮询一致性**：临时 ID 落库后保持不变，下载任务 `track_id` 与搜索行一致，避免额外别名映射。
- **兼容性**：`GET /api/library` 语义变更（只返回试听历史）为产品需求变更；`SearchResponse`、`DownloadDTO` 字段不变。

## 8. 实施顺序

1. 迁移 `0004` + 仓储方法（含单测）；
2. `PendingTrackStore` + `SearchService` 改造 + 下载/流代理注入 + DTO/路由（含 API 单测）；
3. CLI 适配 `search --download`（含 CLI 测试）；
4. Flutter 模型/API/控制器 → 搜索页、历史页、设置页、HomeShell（含组件测试）；
5. 全量测试 + analyze + 构建部署实机验证 + 文档（README/CLAUDE/architecture/BACKLOG）同步。
