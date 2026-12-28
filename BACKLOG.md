# BACKLOG

## 当前状态

- v1.7 运行环境自助下载与修复已完成（2026-12-27；需求 `docs/requirements.md` §5.15、AC-18～AC-22，设计 `docs/design/0005-runtime-components-download.md` 方案 A）：
  - 版本号统一 `1.7.0`：`pyproject.toml`、`magic_fetch/__init__.py`、`app/pubspec.yaml`（`1.7.0+1`）、`app/lib/core/app_version.dart`；侧栏徽标/状态改读 `appVersion`，`tests/test_version.py` 与构建脚本校验四处一致；
  - Python：`SystemMediaToolchain(data_dir=...)` 每次动态解析（显式/环境变量 → `<data_dir>/runtime.json` 的 `managed_ffmpeg/managed_ffprobe` → PATH），`/api/video/tools` 新增 `ffmpeg_source/ffprobe_source/ffmpeg_path/ffprobe_path/ffprobe_version`；`runtime.json` 损坏时忽略；
  - Flutter core（`app/lib/core/components/`）：`ComponentSpec`/`ComponentManifest`（URL 白名单仅 https + 回环 http、镜像前缀校验与拼接）、`RuntimeConfigStore`、`ComponentDownloader`（流式下载 + sha256 + 大小上限 + 重试/换源/取消）、`ComponentInstaller`（后台 isolate、`archive` 校验解压、成员白名单/路径穿越/符号链接/大小上限、原子替换与回滚、ffmpeg 冒烟）、`ComponentManager`（安装/校验/删除/同盘与跨盘迁移/自定义目录校验（固定盘、空间、可写、空目录或标记）/镜像设置/日志 `<data_dir>/logs/components.log`）；新增直接依赖 `archive`、`crypto`、`ffi`；
  - Flutter UI：设置页「运行环境」区（组件安装目录更改/默认与自定义标记、ffmpeg 套件与 sidecar 本地服务状态/下载/重新校验/重新安装/删除/在本地目录打开、来源与许可证说明、下载镜像设置）；确认/进度/结果弹窗（下载中可取消、失败可重试）；视频页 ffmpeg 缺失横幅新增「下载 ffmpeg」；启动失败页新增「重新下载 sidecar」并重启服务；`AppController.repairSidecar()`、ffmpeg 安装后自动刷新视频工具状态、`SidecarManager.fetchVersion()` 以 `/api/health` 版本判 sidecar 是否失配；
  - 发布侧：`scripts/build_components.py`（抽取重打包 ffmpeg 三文件、打包 sidecar 修复包、计算大小/SHA-256、生成 `app/lib/core/components/component_manifest.g.dart`）与 `scripts/build_components.ps1`（UTF-8 BOM，锁上游 `BtbN/FFmpeg-Builds autobuild-2026-11-30-12-45` / `ffmpeg-N-129410-g7deb6639f9-win64-gpl.zip`，缓存校验复用，重试下载，四处版本校验）；`scripts/build_windows.ps1` 在 PyInstaller 后、Flutter 构建前调用它；
  - 验证：Python 256 项 pytest 通过；Flutter 167 项测试通过（新增清单/下载器/安装器/管理器/配置/弹窗/运行环境区/控制器 66 项）、`flutter analyze` 0 问题；真实回环 E2E（真 ffmpeg 包 135,627,987 字节 + 真 sidecar 包 23,910,286 字节）：下载→校验→解压→真实 ffmpeg 冒烟→`runtime.json`/凭据/标记→重启识别→深度校验→非空目录拒绝→跨盘迁移 C:→D:→sidecar 安装/目录缺失重装/真实启动→`/api/health` version 1.7.0→`/api/video/tools` 返回 `ffmpeg_source=managed` 且路径指向迁移后托管 ffmpeg；截断包被拒「校验失败：文件不完整或已损坏」且无 `.part` 残留；`build_windows.ps1` 一键打包产出 `dist/magic-fetch-windows-x64.zip`（36,642,202 字节）并覆盖部署 `D:\MusicFetch`（74 个文件），启动后新进程正常、`/api/health` 返回 1.7.0、设置页「运行环境」区实机显示正确。
- 窗口外观与运行环境发版（2026-12-27）：无边框窗口 + 自绘标题栏（最小化/最大化/关闭按钮，悬停灰底/关闭红色 140ms 过渡，标题栏与侧栏品牌行可拖动、双击最大化）；修复无标题栏厚边框窗口最大化覆盖任务栏（`FlutterWindow::MessageHandler` 在 `WM_GETMINMAXINFO` 按当前显示器 `rcWork` 设置 `ptMaxPosition`/`ptMaxSize`，实测最大化矩形 `(0,0,2560,1528)` 等于工作区）；侧栏品牌图标改为应用图标（透明背景 `app/assets/images/app_icon.png`）。验证：`flutter analyze` 0 问题、Flutter 171 项测试通过（新增 `window_chrome_test.dart` 4 项）；重新打包 `dist/magic-fetch-windows-x64.zip`（36,754,383 字节）并覆盖部署 `D:\MusicFetch`，实机验证最大化（任务栏可见、图标变还原）、还原、拖动、双击最大化/还原、最小化、关闭；创建 GitHub Release `v1.7.0`（tag 指向 `d81de53`，Latest）并上传三个资产，GitHub API 记录的 SHA-256 与大小均与 `component_manifest.g.dart` 一致。
- 修复 ffmpeg 套件下载卡 0 MB/s 且取消无响应并发布 v1.7.1（2026-12-28）：根因是 `ComponentDownloader` 缺少等待响应头 / 下载无数据超时，且建连阶段（DNS/TCP/TLS）取消只靠 `HttpClient.close(force: true)`，并不能中断挂起的建连，要等 15s `connectionTimeout` 才生效（本机探测：Dart `HttpClient` 偶发连 release-assets.githubusercontent.com 超时 15s，curl 正常、下一次重试即 3–18MB/s）。修复：新增 `responseTimeout`（20s）与 `stallTimeout`（30s），超时按可重试网络失败处理（重试耗尽报「等待服务器响应超时」/「下载超时：长时间未收到数据」）；`getUrl`/`request.close()` 经 `_cancelable` 与 `CancelToken` 竞速，建连阶段点击取消立即抛 `DownloadCancelled`；新增 5 项下载器测试（Flutter 176 项全过、`flutter analyze` 0 问题）；发版 v1.7.1：四处版本号升 `1.7.1`（`app/pubspec.yaml` `1.7.1+1`）、重新 PyInstaller 构建 sidecar、重跑 `build_components.ps1` 生成 `dist/magic-fetch-server-windows-x64-1.7.1.zip`（23,910,793 字节，SHA-256 `47fc7ac1…`）与新版 `component_manifest.g.dart`（ffmpeg 套件包内容不变，仍 135,627,987 字节、SHA-256 `7ed620b1…`，清单 URL 指向 `v1.7.1`），重新打包 `dist/magic-fetch-windows-x64.zip`（36,758,075 字节）并覆盖部署 `D:\MusicFetch`（启动后侧栏/状态 v1.7.1、`/api/health` version 1.7.1、设置页 ffmpeg「已下载」、sidecar 版本 1.7.1）；修复版本实机点击下载：2.3 MB/s 进度正常，点取消 1 秒内关闭对话框、无 `.part` 残留、日志「已取消」；再次下载完成，安装到 `%LOCALAPPDATA%\magic-fetch\tools\ffmpeg\N-129410-g7deb6639f9`（`runtime.json` 已写入、设置页显示「已下载」）。
- 阶段：**M1–M7 + v1.1 + v1.3 + v1.4 + 播放卡顿修复 + 单实例 + 白名单修复 + 视频页定位 + 风控提示 + v1.5 MP4 导出/批量 + 视频导出记录删除/清理 + 「曲库」更名「历史」 + 简约蓝白粉 UI 改版 + v1.6 播放历史/搜索会话 + magic-fetch 更名/图标/仓库更名 + v1.6.2 + 启动提速 + QQ 音乐搜索接口迁移 + v1.7 运行环境自助下载与修复 + 无边框自绘标题栏 + v1.7.1 下载器修复 已完成**（2026-12-28；当前 Python 端 256 项测试、Flutter 176 项测试通过，`flutter analyze` 0 问题；一键打包产出 `dist/magic-fetch-windows-x64.zip`（36,758,075 字节），已覆盖部署 `D:\MusicFetch` 并启动验证（v1.7.1）；GitHub Release `v1.7.0` 已发布）
- QQ 音乐搜索超时修复已完成（2026-12-27）：根因是适配器使用的旧搜索接口 `c.y.qq.com/soso/fcgi-bin/client_search_cp` 已被 QQ 下线（固定返回 HTTP 500 空响应，慢节点 5.7s，叠加 `HttpSource` 5xx 重试与 `SearchService` 每源 8s 超时才表现为「QQ 音乐 搜索超时」）。`magic_fetch/sources/qqmusic.py` 改为多路由：主用 `https://shc.y.qq.com/soso/fcgi-bin/client_search_cp`（Web 侧同路径接口，返回结构与旧接口一致，`pay.payplay == 0` 免费判定不变）；失败回退 `POST https://u.y.qq.com` / `https://u6.y.qq.com` `/cgi-bin/musicu.fcg`（`music.search.SearchCgiService` / `DoSearchForQQMusicDesktop`，字段 `mid/name/album{name,mid}/pay.pay_play` 先规范成旧接口形状再复用 `_to_track`；`req.code=2001` 或 `code=0` 但 `is_filter` 非 0 的假空结果视为被限流，换下一路由）；记住上次成功的路由，下次优先使用。验证：Python 251 项 pytest 通过（`tests/sources/test_qqmusic.py` 更新 URL 断言并新增 4 项：旧接口 500 回退网关字段映射、u.y 2001 回退 u6 并记住路由、假空 `is_filter=-2` 视为限流、所有路由被限流时报「QQ 音乐搜索被限流，请稍后重试」）；真实网络实测 `QQMusicSource.search` 三个关键词各 1–2s 返回 5 首；重新构建 sidecar（Flutter Release 复用 12-27 12:20 构建）重建 zip，冻结 sidecar CLI 搜索与部署后 sidecar `GET /api/search?q=晴天&limit=5&sources=qqmusic` 200（1.8s、5 条、failures 空、免费判定正确）；覆盖部署 `D:\MusicFetch` 并启动（新进程与 sidecar 日志正常）。
- 启动提速（服务端 + 界面）已完成（2026-12-27）：
  - 服务端：新增 `magic_fetch/tls.py` 的 `shared_ssl_context()`（进程级缓存 SSLContext），7 个音源、流代理、下载管理、视频下载器、视频链接规范化的默认 `httpx.AsyncClient` 全部传 `verify=shared_ssl_context()`（原来每个客户端各自加载 CA 证书约 0.3s，共 11 个约 3s）；`video/resolver.py` 的 `yt_dlp` 改为在 `_default_extract` 内延迟导入（省约 0.5–0.8s）；`venv` 内 `create_app()` 3.18s→0.42s；打包版 sidecar 启动到 `/api/health` 200 实测 4.19s→1.46–2.05s。
  - 界面：`AppStatus.starting` 不再整屏显示「正在启动本地服务…」，直接渲染主界面（侧栏状态点显示「本地服务启动中…」，就绪后变「本地服务已连接」）；`_scheduleReadyRefresh` 就绪后统一刷新音源/历史/本地/下载/视频；`SearchController` 在服务未就绪时等待客户端就绪再发请求（默认 8s 超时，可注入 `searchClientWaitTimeout`）；`SettingsPage` 在就绪后若启动期加载失败会自动重载；`SidecarManager._waitReady` 轮询间隔 250ms→80ms。
  - 验证：Python 247 项 pytest 通过（新增 `tests/test_tls.py` 2 项、`tests/video/test_resolver.py` 2 项延迟导入测试）；Flutter 101 项测试通过、`flutter analyze` 0 问题（新增 home_shell 启动期直接进主界面 1 项、search_controller 启动期等待 1 项并调整超时用例）；重建 `dist/magic-fetch-windows-x64.zip`（37,173,704 字节）并覆盖解压部署 `D:\MusicFetch`，新进程启动与 sidecar 日志正常。
- 搜索待定曲目临时 ID 重启撞号防御修复已完成（2026-12-23）：`Repository.lowest_negative_track_id()` 返回 `tracks.id` / `downloads.track_id` 中已落库的最小负值（库未初始化返回 None）；`PendingTrackStore.for_repository(repository)` 按其续号（新临时 ID 严格小于历史最小负 ID），`create_app`、`SearchService` 默认、CLI `search` 全部改用该构造；修复前服务重启后 `_next_seq` 从 0 重来，若历史有待定落库曲目（负 ID 下载记录），新搜索临时 ID 会与之撞号（旧下载误显示为新行已下载，下载/试听还会命中旧曲目）。验证：Python 243 项 pytest 通过（新增 `tests/service/test_pending_tracks.py` 2 项、`tests/library/test_repository.py` 1 项、`tests/service/test_api.py` 1 项重启撞号回归）；重新打包 `dist/magic-fetch-windows-x64.zip`（37,170,589 字节）并覆盖解压部署 `D:\MusicFetch`，新进程启动与 sidecar 日志正常。
- v1.6.2 搜索页已下载曲目打开本地目录已完成（2026-12-23）：搜索页下载完成后在绿色「已下载」徽标右侧新增文件夹图标按钮（tooltip「在本地目录打开」，与历史/视频页一致），点击经 `FolderOpener.revealFile` 在资源管理器定位本地文件（优先取最新下载记录 `filePath`，回退曲目 `local_path`），失败提示「无法打开本地目录，请确认文件仍存在」；搜索前已下载的曲目同样显示该按钮。验证：新增 2 项组件测试，Flutter 99 项测试通过、`flutter analyze` 0 问题；重建 `dist/magic-fetch-windows-x64.zip`（37,171,763 字节）并覆盖部署 `D:\MusicFetch` 启动验证，创建 Release v1.6.2。
- 仓库与代码包彻底更名已完成（2026-12-22，v1.6.1）：GitHub 仓库 `Tsuki11111/music-fetch` → `magic-fetch`（旧链接自动重定向）；Python 包目录 `music_fetch/` → `magic_fetch/`（全部 import、`pyproject.toml`、PyInstaller spec、测试与脚本同步）；Flutter 包 `music_fetch_app` → `magic_fetch_app`（全部 `package:` 导入）、类 `MusicFetchApp`/`MusicFetchRoot`/`MusicFetchError` → `MagicFetchApp`/`MagicFetchRoot`/`MagicFetchError`；请求头 `X-Music-Fetch-Token` → `X-Magic-Fetch-Token`（服务端兼容旧头）、环境变量 `MUSIC_FETCH_*` → `MAGIC_FETCH_*`（Python 与 Flutter 均兼容读取旧变量，新变量优先）；CLI/日志/文档同步。验证：Python 239 项 pytest、Flutter 98 项测试通过、`flutter analyze` 0 问题；重建 `dist/magic-fetch-windows-x64.zip` 并部署 `D:\MusicFetch`，创建 Release v1.6.1。
- magic-fetch 更名与图标已完成（2026-12-22）：对外品牌改为 **magic-fetch**（侧栏 `magic·fetch`、MaterialApp title、窗口标题、exe `magic-fetch.exe`、sidecar `magic-fetch-server.exe`、绿色包 `magic-fetch-windows-x64.zip`、Runner.rc 元数据、CLI prog、README/CLAUDE 同步）；exe/窗口图标替换为用户提供的头像图（裁剪掉右下角「AI生成」水印、圆角透明、16/24/32/48/64/128/256 多尺寸 ICO）；数据目录默认改为 `%LOCALAPPDATA%\magic-fetch`，`SidecarManager.start()` 首次启动自动把旧 `%LOCALAPPDATA%\music-fetch` 重命名迁移（失败则复制并清理半成品；目标已存在不动、显式参数/旧环境变量优先）；当时仅对外品牌改名，内部 Python 包 `music_fetch`、环境变量 `MUSIC_FETCH_*`、GitHub 仓库名保持不变；随后已彻底更名为 `magic_fetch` / `magic-fetch`（见上条）。验证：Flutter 新增 2 项数据迁移测试，98 项测试通过、`flutter analyze` 0 问题；重建 `dist/magic-fetch-windows-x64.zip` 并部署 `D:\MusicFetch`，实机核对图标（exe 内嵌资源与窗口图标）、品牌与旧数据迁移。
- v1.6 播放历史与搜索会话已完成（2026-12-22；需求 `docs/requirements.md` v1.6 §5.11–§5.14、AC-13～AC-17，设计 `docs/design/0004-play-history-and-search-session.md` 方案 A）：
  - 数据与仓储：迁移 `0004_play_history.sql` 给 `tracks` 增加 `played_at`（UTC ISO）与索引，并清理旧版仅搜索、无下载记录的遗留曲目（有下载记录的保留、`played_at` 为空，不回溯）；`Repository` 新增 `get_track_by_key` / `insert_track_with_id`（显式负 rowid 保持临时 ID、不影响后续自增）/ `mark_track_played` / `list_tracks(played_only=True)`（按最近试听倒序）/ `clear_history()`（清 `played_at` 并删除无下载记录曲目，保留下载记录与本地文件）；
  - 搜索会话与试听：新增 `magic_fetch/service/pending_tracks.py` 的 `PendingTrackStore`（临时 ID 自 `-(2^52)` 递减，同会话去重、单调不复用；空实例为假值，判断传入须用 `is not None`）；`SearchService` 不再写库，库中已有曲目复用原记录并刷新元数据，新曲目只进内存待定会话；`StreamProxy.open_stream` 非 HEAD 且上游成功后按原临时 ID 落库并写 `played_at`（HEAD/上游失败不落库不记历史）；`DownloadManager.create_tasks` 对待定曲目按原 ID 落库后建任务；新搜索覆盖上一轮会话，新增 `DELETE /api/search/session`（Flutter 离开搜索页时调用）；`GET /api/library` 只返回在线试听过的曲目，新增 `DELETE /api/library/history`；
  - CLI：`search` 不再落库，新增 `--download 1,3`（同一进程内按结果序号下载）；`download <track_id>` 仅对已落库曲目生效；
  - Flutter：搜索页默认不显示复选框、每行最右「下载」按钮单曲入队；结果计数行「多选 / 完成」开关进入多选模式（复选框 + 选中条，下载所选入队后自动退出，手动完成或新搜索清空勾选）；历史页头部「清空历史」（确认弹窗、提示清理数量、重置筛选）；设置页数据目录行新增「打开本地目录」；`HomeShell` 离开搜索页调用 `endSession`、切到历史页刷新列表；侧栏版本徽标更新为 v1.6、搜索页副标题文案更新；
  - 验证：Python 239 项 pytest 通过（新增 `tests/library/test_play_history.py` 4 项、`tests/service/test_pending_tracks.py` 2 项、`tests/service/test_v16_api.py` 5 项、`tests/test_cli.py` 新增 2 项并更新既有搜索/下载/API 用例）；Flutter 96 项测试通过、`flutter analyze` 0 问题；冻结 sidecar 真实网络 E2E：搜索 5 条不落库 → Range 试听落库并写 `played_at`、历史 1 条 → 二次搜索复用已落库 id、旧会话临时 ID 404、未试听不落库 → 清空会话/清空历史计数与删库正确 → HEAD 探测不落库不记历史；重建绿色包并覆盖部署 `D:\MusicFetch`，实机启动核对界面。
- 简约蓝白粉 UI 改版已完成（2026-12-22）：按评审通过的 `design-preview/ui-preview-minimal.html` 落地到 Flutter：
  - 主题：新增 `app/lib/theme/app_theme.dart`（`AppPalette` 调色板 `ThemeExtension` + `buildAppTheme`），白底 + 浅灰蓝面板（`#F6F8FB`）、蓝色用于主操作/激活项/进度（`#2563EB`）、粉色只用于播放中/已选中/徽标等强调（`#EC4899`），同步配置浅/深两套主题及各组件 ThemeData；`AppPalette.of` 带亮/暗回退；
  - 外壳：`app.dart` 用 224px 浅色 `AppSidebar`（蓝色品牌标、`music·fetch` + 版本粉胶囊、浅蓝激活导航项、底部服务状态）替换 `NavigationRail`；`PlayerBar` 移到右侧内容列底部（白色 + 顶部细线、粉色播放键、粉色滑块）；
  - 页面：搜索/历史/本地/视频/设置五页统一为面板式连续列表（1px 行分隔）、浅色字母封面、胶囊按钮与筛选、粉色选中/播放态、蓝色主操作与进度、分段状态筛选（历史页）+ 来源下拉、视频页渐变占位封面；
  - 验证：Flutter 86 项测试通过（`home_shell_test` 改查 `AppSidebar` 并新增状态/v1.5 断言；`library_page_test` 因分段筛选新增「已下载」文案改为 `findsNWidgets(2)`；`test_app.dart` 包装真实 `buildAppTheme`）、`flutter analyze` 0 问题；临时离屏渲染核对了五页浅色 + 搜索页深色（`design-preview/screenshots-app/`），重建 35.3MB 绿色包并覆盖部署 `D:\MusicFetch`，实机启动确认侧栏/设置页/播放条样式正常
- 导出记录删除/清理已完成（v1.5 体验补丁，2026-12-22）：
  - 后端：`VideoExportManager.delete_export(id, delete_file=False)`（进行中任务先取消再删记录；`delete_file=True` 同时删除本地文件，文件删除失败保留记录并报 500 `FILE_DELETE_FAILED`）、`clear_finished_exports()`（只清理 failed/cancelled 及 done 但 file_path 为空或磁盘文件不存在的记录，不删除本地文件）；API `DELETE /api/video/exports/{export_id}?delete_file=0|1`（返回 `{"removed": true}`，不存在 404 `VIDEO_EXPORT_NOT_FOUND`）、`POST /api/video/exports/cleanup`（返回 `{"removed": n}`）；
  - Flutter：导出记录每行新增「删除导出记录」按钮（有本地文件时弹窗可选「仅删记录」/「一起删除」，进行中任务提示会先取消）；「导出记录」标题栏新增「清理记录」按钮（确认弹窗说明不会删除任何本地文件，完成后提示清理条数）；控制器新增 `deleteExport` / `clearFinishedExports`，`ApiClient` 新增 `deleteVideoExport` / `clearFinishedVideoExports`；
  - 验证：`test_manager` 新增 4 项（pending 删除、done 记录保留/删除文件、下载中删除并清理临时文件、清理记录范围与保留有文件/活跃记录），`test_video_api` 新增 1 项（删除记录、带文件删除、404/401、cleanup 数量与 401），全量 227 passed；Flutter 新增 api_client/controller/widget 共 7 项测试，86 项通过、`flutter analyze` 0 问题；冻结 sidecar 冒烟（cleanup 空库返回 `{"removed": 0}`、删除不存在记录 404、OpenAPI 含新路由）通过；重建 35.3MB 绿色包并覆盖部署 `D:\MusicFetch`，启动健康检查 ok
- 「曲库」更名「历史」已完成（2026-12-22）：侧边导航标签改为「历史」（图标 `Icons.history_rounded`）、页面标题改为「历史」（副标题「搜索过的全部曲目与下载状态」）、搜索框提示「在历史记录中搜索（歌名/歌手）」、空状态文案「还没有历史记录，去「搜索」页搜首歌吧」、播放器空态提示「搜索页、历史页或本地页」；README/CLAUDE/架构文档同步，历史需求与设计文档保留原术语；Flutter 86 项测试通过、`flutter analyze` 0 问题，重建绿色包并覆盖部署 `D:\MusicFetch`
- v1.5 已完成：**B 站视频 MP4 导出与多 P/合集批量**——需求 `docs/requirements.md` v1.5 §5.10、AC-12；设计 `docs/design/0003-bilibili-video-mp4-export.md`（方案 A 演进现有管线）已确认并实现：
  - Python：迁移 0003 扩展 `video_exports`（`format`/`batch_id`/`batch_index`/`video_codec`/`video_width`/`video_height`/`video_bitrate_kbps`）；`video/` 新增 `pipelines.py`（`AudioExportPipeline`/`VideoExportPipeline`），`resolver.py` 支持视频流筛选排序、多 P/公开合集 flat 列表，`url.py` 支持合集链接并拒绝空间/系列/收藏夹，`tools.py` 新增 `mux_to_mp4`/`inspect_mp4`；API 新增 `POST /api/video/exports/batch`、`POST /api/video/exports/batch/{batch_id}/cancel`、`/api/video/exports` 支持 `format`、`/api/video/resolve` 返回单条/多 P/合集预览且合集 >50 报 422；CLI `video --format m4a|mp4`（多 P/合集逐条进度与汇总）；
  - Flutter：「视频」页单条画质 chip + 导出 m4a/导出 mp4 双按钮、多 P/合集卡片与「导出 m4a（P1）」/「导出全部 MP4 (N)」、导出记录格式/清晰度/批次标签、批次汇总条与「取消整批」、mp4 状态文案「合并中…」；
  - 验证：`test_url`/`test_resolver`/`test_downloader`/`test_tools`/`test_manager`/`test_repository_video`/`test_video_api`/`test_cli` 离线单测通过（全量 222 passed）；Flutter 79 项测试通过、`flutter analyze` 0 问题；真实网络 E2E：`video BV1h7C1z6E3c --format mp4` 导出成功，ffprobe 确认 H.264 1080×1920 + AAC 208.8kbps、时长 57.887s、`moov` 位于 `mdat` 之前；多 P `BV1bK411W797` 解析 23 项、合集 `lists/3662502` 解析 64 项（>50 被 422 拦截）、系列/收藏夹/空间链接中文拒绝；冻结 sidecar 冒烟（健康/工具/解析/422/404/400 与迁移后列结构）通过；覆盖部署 `D:\MusicFetch`，历史库 3 条记录迁移后均为 `format=m4a`，新实例健康检查 ok
- 发布版验证（M1–M7）：zip 解压到干净 ASCII 路径可直接运行；经用户实测多关键词搜索（全部 7 源聚合，ccMixter 偶发超时会在页面提示）与多源在线试听（Audius、网易云、咪咕）正常，播放进度走时，sidecar 全程健康 200 未再重启；下载/曲库/设置页由 Flutter 测试与 Python 端真实网络 E2E 覆盖
- v1.1 视频音频导出验证：
  - 真实网络 CLI：`magic-fetch video BV1h7C1z6E3c` 成功导出 `建安叹 - ... [B站].m4a`（1,522,259 字节），ffprobe 确认仅一条 `audio/aac` 流（208.8 kbps、57.887s，与视频时长一致，title/artist 元数据正确）；
  - 真实网络 API（TestClient 走完整 FastAPI 应用）：`/api/video/tools` 200、无 token 401、`resolve` 200、`exports` 创建→轮询→done、同 URL 复用返回同一 done 记录、非 B 站 URL 400 `INVALID_VIDEO_URL`、删除文件 200 且记录保留；
  - Flutter：`flutter analyze` 0 问题、53 项测试通过（新增视频模型/API/控制器/页面/四导航测试）；用临时 golden 截图检查浅色与深色下搜索/曲库/视频/设置四页视觉（临时文件已删）；
  - 打包后冻结 sidecar 冒烟见下方「已完成」。
- 需求已定稿：`docs/requirements.md` v1.1（新增 §5.9、AC-09、B 站合规底线）
- 方案已敲定：方案 A 本地 HTTP Sidecar（`docs/adr/0001-python-sidecar-http.md`）；视频导出选方案 A「yt-dlp 解析 + 自研下载/封装」
- 设计文档：`docs/design/0001-mvp-architecture.md`（已确认）；`docs/design/0002-bilibili-audio-export.md`（已确认并实现）；`docs/design/0003-bilibili-video-mp4-export.md`（已确认并实现）

## 待办（P1）

- [x] v1.7.0 发版（2026-12-27）：创建 GitHub Release `v1.7.0`（tag 指向 `d81de53`，标记 Latest）并上传 `magic-fetch-windows-x64.zip`、`magic-fetch-ffmpeg-windows-x64-N-129410-g7deb6639f9.zip`、`magic-fetch-server-windows-x64-1.7.0.zip`；通过 GitHub API 的资产 `digest`/大小核对，三个资产的 SHA-256 与 `app/lib/core/components/component_manifest.g.dart` 一致
- [ ] 用真实 GitHub Release 资产走一次应用内下载验证（本机直连 Release 资产约 10KB/s、`ComponentDownloader` 未走系统代理，未在本机做）
- [ ] 发 v1.7.1（或重发 v1.7.0 资产）：把下载器修复后的绿色包发布到 GitHub Release（需同步升四处版本号、重建 sidecar 与组件包/清单并上传三个资产）
- [ ] M8（P1）：外部插件目录
- [ ] P1 候选：Jamendo（需 `client_id`）、歌单/收藏、封面/歌词、音质偏好、Python lint/类型检查
- [ ] 接口测试用例导入 Apifox（M3 契约已稳定）

## 风险 / 备注

- 酷狗匿名取流需登录（`err_code 30020`），当前仅元数据适配器；平台若开放匿名免费取流再补解析。
- 咪咕搜索接口忽略 `pageSize`，适配器按 `limit` 截断；搜索无时长字段。
- QQ 音乐 vkey 有时效（`expires_at` 20 分钟），由流代理缓存 + 过期重试兜底；搜索入口不稳定（旧 `c.y.qq.com` 2026-12-27 已 500，现主用 `shc.y.qq.com`，回退 `u.y.qq.com`/`u6.y.qq.com` 的 `musicu.fcg` 网关，网关按 IP 间歇 2001 风控）。
- 五家平台均为非官方接口，可能随平台改动失效；单源失效不影响其他源与本地曲库。
- ccMixter CDN 实测约 13KB/s，下载大文件耗时较长；搜索偶发超时会在界面顶部提示「部分音源暂不可用」。
- **Flutter 启动 sidecar 后必须持续消费子进程 stdout/stderr**：`Process.start` 默认接管道，不读取的话 sidecar 写日志（httpx 每次请求一条 INFO）很快把管道写满并阻塞事件循环，表现为搜索后健康检查超时、应用自动重启 sidecar。已在 `SidecarManager._attachOutputDrain` 修复并保留控制台尾部作失败日志兜底。
- **路径含中文时 Flutter Windows 构建失败**：`scripts/build_windows.ps1` 自动把 `app/` 复制到 `%TEMP%\magic-fetch-build\app` 构建后拷回；PowerShell 5.1 要求脚本带 UTF-8 BOM 才能正确显示中文提示。
- v1.7 起 ffmpeg 套件由用户在应用内「设置 > 运行环境」或视频页横幅触发下载（GitHub Release 资产，不内嵌绿色包）；解析优先级为 `MAGIC_FETCH_FFMPEG`/`MAGIC_FETCH_FFPROBE`（兼容旧 `MUSIC_FETCH_*`）> `<data_dir>/runtime.json` 托管路径 > 系统 PATH。都没有时「视频」页横幅提示（可点「下载 ffmpeg」）并禁用导出。内置清单 `component_manifest.g.dart` 的 URL/SHA-256/大小由 `scripts/build_components.ps1` 生成，发版上传资产后必须与其一致；上游 BtbN 包锁定 tag/SHA-256（205,975,192 字节），本机直连 GitHub Release 仅约 10KB/s，缓存文件放在 `dist/components/cache/`（已 gitignore）。sidecar 修复包随应用版本重建（当前 1.7.0）。
- yt-dlp 固定在 `2026.12.12`：接口/格式字段随版本可能变化，升级需回归 `tests/video/test_resolver.py`；B 站风控（`v_voucher`/412/`-352`）会解析失败，只提示中文原因不绕过。
- 加入 yt-dlp 后 sidecar 约 38MB、绿色包约 34MB（比 M7 约 +4MB）；`packaging/server.spec` 必须保留 `collect_submodules("yt_dlp")`。

## 已完成

- [x] 同类产品与合规边界调研（2026-12-20）
- [x] 需求评审与定稿 `docs/requirements.md`（2026-12-20）
- [x] 方案调研与架构敲定（方案 A Sidecar，2026-12-20）
- [x] 设计文档 `docs/design/0001-mvp-architecture.md`、ADR、`docs/architecture.md`（2026-12-20）
- [x] 设计评审确认，进入编码（2026-12-20）
- [x] M1：Python 脚手架 + 配置 + SQLite 迁移 + 领域模型 + 测试（2026-12-20）
- [x] M2：`MusicSource` 契约 + 注册表 + `HttpSource` + Audius、ccMixter 适配器 + mock 测试（2026-12-20）
- [x] M3：FastAPI 服务（token 鉴权、sources/search/library/settings）+ 测试（2026-12-20）
- [x] M4：下载管理器 + 流代理 + 基础 CLI + 测试；真实网络冒烟通过（2026-12-20）
- [x] M5：五家主流平台适配器（网易云/QQ/酷狗/酷我/咪咕）spike 实测 + 实现 + mock 测试；端到端试听冒烟通过（2026-12-20）
- [x] 环境准备：Flutter SDK 3.50.3（`D:\flutter-sdk\flutter`）+ Visual Studio Build Tools 2022 C++ 桌面工作负载（2026-12-20）
- [x] M6：Flutter Windows 应用（SidecarManager、搜索、曲库、下载、播放器、设置），39 项测试 + analyze 0 问题（2026-12-20）
- [x] M7：PyInstaller windowed sidecar（33MB，含 migrations）+ Flutter release + `scripts/build_windows.ps1` 一键打包 → `dist/magic-fetch-windows-x64.zip`（约 30MB）；解压到干净目录启动即用（2026-12-20）
- [x] 修复发布版搜索后 sidecar 冻结：`SidecarManager` 排空子进程 stdout/stderr 管道；重建后解压 zip 实测搜索正常、健康检查持续 200，用户实测多源在线试听正常（2026-12-20）
- [x] v1.1 需求与设计：`docs/requirements.md` v1.1（§5.9 / AC-09）；方案调研选定 yt-dlp 解析 + 自研封装；`docs/design/0002-bilibili-audio-export.md` 经用户确认（2026-12-20）
- [x] v1.1 Python：`magic_fetch/video/`（url/resolver/downloader/tools/manager）、迁移 0002 `video_exports`、Repository 方法、`VideoService`、7 个 `/api/video/*` 路由、CLI `video`；离线单测 + 真实网络 E2E 通过（2026-12-20）
- [x] v1.1 Flutter：「视频」页（解析预览、导出记录、进度/取消/重试/删除文件、ffmpeg 缺失横幅）+ `VideoController` + 导航第 3 项 + 测试（2026-12-20）
- [x] UI 打磨：全局 `_buildTheme`（圆角输入框/按钮/卡片/芯片/对话框/进度条/滑块/滚动条、导航栏）、品牌标识、四个页面统一 1040 宽布局与卡片式列表、空态/错误横幅/播放条重绘、深色模式对比度修正（2026-12-20）
- [x] 搜索页只展示可下载曲目：过滤掉 `downloadable=false`（VIP/付费/酷狗仅元数据等），全部不可下载时提示「未找到可下载的曲目，换个关键词或音源试试」；API/CLI 保持完整结果（需求 v1.2，2026-12-20）
- [x] 退出联动：父进程看门狗检查间隔 2s → 0.5s，关闭应用窗口 / 应用崩溃后 sidecar 在 1 秒内自动退出（已用第二实例实测：关窗口后 app 立即退出、sidecar 不残留）
- [x] v1.1 打包：`server.spec` 收集 yt-dlp；重建 `dist/magic-fetch-windows-x64.zip`（34.5 MB）；冻结 sidecar 冒烟（2026-12-20）
- [x] 中文字体修复：`_buildTheme` 显式指定 `Microsoft YaHei UI`（回退 `Microsoft YaHei`、`Segoe UI`），不再依赖 Flutter 默认中文回退字体（原先标题字形偏细、笔画观感异常）；重建绿色包并覆盖部署 `D:\MusicFetch`，实机抓图确认标题为微软雅黑 UI 粗体（2026-12-20）
- [x] v1.3 本地目录打开与删除修复：曲库页已下载曲目新增「在本地目录打开」（`explorer.exe /select,` 定位文件）；设置页下载目录新增「打开本地目录」；删除本地文件与视频导出文件不再校验当前下载目录（按记录 `file_path` 删除，改目录后旧文件仍可删）；Python 146 项、Flutter 59 项测试通过，实机验证资源管理器定位中文文件名（2026-12-20）
- [x] v1.4「本地」页：侧边导航新增「本地」入口，扫描当前下载目录顶层音频文件（mp3/m4a/aac/flac/wav/ogg/opus/wma，按修改时间倒序），解析 `歌手 - 歌名 [来源]` 文件名展示，支持播放/暂停与队列切歌、在本地目录打开、打开下载目录、刷新；目录为空/不存在有引导；Flutter 67 项测试通过（2026-12-20）
- [x] 播放卡顿修复：定位 audioplayers 默认 `FramePositionUpdater` 每帧（约 60 次/秒）经平台通道查进度并触发 `PlayerController.notifyListeners`，而搜索/曲库/本地页在 `IndexedStack` 中始终挂载且整页 `watch<PlayerController>()`，导致播放时每帧重建全部页面；改为 `TimerPositionUpdater(250ms)`、控制器对重复事件去重、列表页改用 `context.select` 只订阅当前曲目与播放状态（进度只刷新底部播放条）；Flutter 69 项测试通过、analyze 0 问题（2026-12-20）
- [x] 单实例限制：Windows runner 入口（`app/windows/runner/main.cpp`）用命名互斥量 `Local\MagicFetchApp_SingleInstance` 保证只允许一个应用窗口；重复启动时第二实例激活/恢复已有窗口后退出（不创建窗口、不拉起 sidecar），关闭已有窗口后互斥量随进程释放。实机验证：重复启动仍只有 1 个 app + 1 个 sidecar、第二实例退出码 0；最小化已有窗口后被第二实例恢复；关闭后可正常重新启动（2026-12-20）
- [x] 音轨域名白名单修复：B 站部分视频（如 BV1Tc5i6JEQJ、BV1n8CXz1EkH）的音轨被分配到 B 站自有 PCDN 域名 `*.edge.mountaintoys.cn`，原白名单只含 `bilivideo.com`/`bilivideo.cn`/`akamaized.net`/`acgvideo.com` 导致报「音轨下载地址不在允许的域名范围内」；白名单新增 `mountaintoys.cn`，且 `VideoExportManager` 改为优先选择码率最高且在允许域名内的音轨（最高码率在未知 CDN 时回退到较低码率白名单流）。新增下载器白名单单测与 2 项 manager 测试（Python 165 项通过），真实网络 CLI 复测两个视频均导出成功（2026-12-21）
- [x] 视频页导出文件定位：视频页已完成且有文件的导出记录新增「在本地目录打开」按钮（`explorer.exe /select,` 定位 `.m4a`，与曲库页/本地页一致，失败提示无法打开本地目录）；Flutter 71 项测试通过、analyze 0 问题（2026-12-21）
- [x] 风控/限流错误提示补全：yt-dlp 的 `You have exceeded the rate limit. Try again later`、`Request is blocked by server (412)` 等限流/412 报错原先会原样露出英文；统一映射为中文风控提示，并说明原因（当前网络可能被限流或正在使用代理）与建议（稍后或关闭代理后重试），仍遵守不传 Cookie、不绕过风控的约束。新增 3 项映射测试（Python 168 项通过）；重新打包并部署（2026-12-21）
- [x] v1.5 B 站视频 MP4 导出与多 P/合集批量：需求（§5.10、AC-12）与设计 0003（方案 A）确认后实现——迁移 0003、`pipelines.py` 双流水线、视频流筛选/多 P/合集解析、`mux_to_mp4`/`inspect_mp4`、批量与整批取消 API、CLI `--format`、Flutter「视频」页双导出按钮/批量卡片/批次条/格式标签；Python 222 项、Flutter 79 项测试通过，真实网络单视频 mp4 E2E + 多 P/合集解析 + 冻结 sidecar 冒烟通过；重建 35.3MB 绿色包并覆盖部署 `D:\MusicFetch`（2026-12-21）
- [x] 视频导出记录删除与清理：新增单条删除（可选同时删除本地文件，进行中任务先取消）与「清理记录」（失败/已取消/无本地文件记录，不删文件）的 API、控制器与界面；Python 227 项、Flutter 86 项测试通过，重建绿色包并部署验证（2026-12-22）
- [x] 「曲库」更名「历史」：导航、页面标题/副标题、搜索提示、空状态与播放器提示统一改名并改用历史图标；文档同步；Flutter 86 项测试通过、analyze 0 问题，重建绿色包并部署（2026-12-22）
