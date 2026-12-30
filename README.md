# magic-fetch

个人用的音乐搜索聚合、在线试听、选择性下载、本地曲库播放与 B 站视频导出工具（Python 3.12 + SQLite + Flutter Windows）。

> 仅限个人学习研究使用；请遵守所在地法律与音乐平台条款，下载内容不得传播、商用或公开分享。

## 界面预览

> 以下画面截取自产品宣传片（1920×1080 · 30fps）。

![magic·fetch 宣传片片尾](docs/images/promo/00-endcard.jpg)

<table>
  <tr>
    <td width="50%" align="center"><img src="docs/images/promo/01-search.jpg" alt="搜索"><br><b>搜索</b> · 7 个音源一次聚合</td>
    <td width="50%" align="center"><img src="docs/images/promo/02-listen.jpg" alt="试听"><br><b>试听</b> · 点一下，在线试听</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/promo/03-download.jpg" alt="下载"><br><b>下载</b> · 挑几首，批量下载</td>
    <td align="center"><img src="docs/images/promo/04-video-export.jpg" alt="视频导出"><br><b>视频导出</b> · 粘贴 B 站链接，m4a / mp4 一键导出</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/promo/05-mp4-export.jpg" alt="MP4 导出"><br><b>MP4 批量导出</b> · 最高 1080P，H.264 + AAC 无损封装</td>
    <td align="center"><img src="docs/images/promo/06-runtime.jpg" alt="运行环境"><br><b>运行环境</b> · ffmpeg 套件、sidecar 修复包，应用内一键下载校验</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/promo/07-history.jpg" alt="历史"><br><b>历史</b> · 每一次试听，自动记入历史</td>
    <td align="center"><img src="docs/images/promo/08-five-pages.jpg" alt="五页直达"><br><b>五页直达</b> · 一个窗口，五页直达</td>
  </tr>
</table>

## 下载安装（Windows 一键绿色包）

本仓库的 [Releases](https://github.com/Tsuki11111/magic-fetch/releases/latest) 页面提供可直接运行的绿色包 `magic-fetch-windows-x64.zip`（约 35.1 MB）：

1. 下载并解压到任意目录（建议使用不含中文或空格的英文路径）。
2. 双击 `magic-fetch.exe` 即可运行，无需安装 Python 或其他依赖。
3. 应用会自动启动随包的本地服务（仅监听 `127.0.0.1`），数据保存在 `%LOCALAPPDATA%\magic-fetch`（首次启动会自动迁移旧版 `%LOCALAPPDATA%\music-fetch` 中的历史与设置）。

系统要求：Windows 10 / 11 x64（绿色包已自带 VC++ 运行时 DLL，无需另装 Microsoft Visual C++ Redistributable）。B 站音频/视频导出需要 `ffmpeg` 与 `ffprobe`：可在应用内「设置 > 运行环境」一键下载（来自本仓库 GitHub Release 的 ffmpeg 套件，自动校验 SHA-256，可改安装目录/迁移，不内嵌在绿色包里），也可使用系统已安装并加入 `PATH` 的版本。

### 快速使用

- 左侧导航依次为：搜索、历史、本地、视频、设置。
- 「搜索」页结果默认每行最右有「下载」按钮可直接单曲入队；点结果行上方「多选」进入多选模式（行首出现复选框与选中条），「下载所选」入队后自动退出多选。搜索结果本身不会留在数据库，只有在线试听过或加入下载队列的曲目才会保存。
- 「历史」页只保留在线试听过的曲目（按最近试听倒序），支持筛选、打开本地目录、删除本地文件；右上角「清空历史」会清空试听记录并清理未下载且无下载记录的曲目数据，不会删除本地文件与下载记录。
- 「视频」页粘贴链接后点击「解析」：单条视频可「导出 m4a」或「导出 mp4」；多 P 投稿可「导出 m4a（P1）」或「导出全部 MP4 (N)」；公开合集链接只支持「导出全部 MP4 (N)」。
- 支持链接：`https://www.bilibili.com/video/BV...`（可带 `?p=N`）、`BV号`、`av号`、`b23.tv` 短链；合集链接 `https://space.bilibili.com/{mid}/lists/{sid}?type=season` 或 `https://space.bilibili.com/{mid}/channel/collectiondetail?sid={sid}`。
- 「设置 > 运行环境」可查看/下载 ffmpeg 套件与 sidecar 本地服务修复包、更改并迁移组件安装目录、重新校验/删除组件、设置下载镜像前缀；本地服务启动失败时失败页提供「重新下载 sidecar」。
- 不支持：VIP/付费/充电/登录可见内容、风控校验内容、UP 主空间批量、系列、收藏夹、直播、番剧等。

## 功能

- **多源聚合搜索**：公开授权源（Audius、ccMixter）+ 五家主流平台（网易云、QQ 音乐、酷狗、酷我、咪咕）。只调用公开可访问的免费接口；VIP/付费内容一律标记不可试听/不可下载，不做任何绕过。酷狗匿名取流需登录，当前仅提供搜索元数据。搜索页只展示可下载的曲目，不可下载条目不展示。
- **在线试听**：未下载的曲目也可试听；由 Python 端流代理统一处理 Referer/UA、302、临时直链过期刷新与 Range 拖动。在线试听成功开始即计入「历史」。
- **选择性下载**：搜索页默认每行最右「下载」按钮单曲直接入队；列表上方「多选」开关可选进入多选模式批量入队（完成后自动退出）；进度、取消、重试；下载完成后「已下载」旁提供「在本地目录打开」按钮定位文件；文件名清洗并防路径穿越；支持失败重试与去重。
- **历史**：只保留在线试听过的曲目（本地文件播放不计入、不更新历史），按最近试听时间倒序；支持关键词/来源/下载状态筛选、分页加载、在本地目录打开（资源管理器定位文件）、删除本地文件（保留曲目记录；更改下载目录后旧文件仍可删除）；「清空历史」带确认，清空试听记录并删除未下载且无下载记录的曲目数据，不删除本地文件、导出文件与下载记录。
- **本地页**：读取当前下载目录，直接列出目录中的音频文件（含手动放入的音频与 B 站导出的 `.m4a`），支持播放/暂停、在本地目录打开、刷新与打开下载目录。
- **播放器**：已下载曲目优先播放本地文件，否则播放本地代理流；上一首/下一首、进度、音量、底部常驻播放条。
- **B 站视频导出**：粘贴 B 站视频链接、BV 号、av 号、b23.tv 短链、多 P 投稿或公开合集链接（`space.bilibili.com/{mid}/lists/{sid}` / `collectiondetail?sid=`）：
  - **m4a 音频**：把视频里的 AAC 音轨无损封装为纯音频 `.m4a`（不重编码、不含视频流），文件名 `UP主 - 标题 [B站].m4a`；`?p=N` 指定分 P，多 P 链接不带 `?p=` 时导出 P1。
  - **mp4 视频**：自动选择匿名可得最高画质（同分辨率 AVC/H.264 优先，无 AVC 回退 HEVC，忽略 AV1），视频流 + AAC 音轨经 ffmpeg 无损合并为 `.mp4`（`faststart`，写 title/artist 元数据），ffprobe 校验含 H.264/HEVC 视频流 + AAC 音轨且时长一致。
  - **多 P / 合集批量**：从「视频」页一键导出全部 P/合集条目为 MP4（单次最多 50 项，串行处理、逐条进度、可整批取消，已导出文件自动复用）；不支持 UP 主空间、系列、收藏夹等批量抓取。
  - 需要 ffmpeg/ffprobe（应用内「设置 > 运行环境」可下载，或使用系统 `PATH`；见下方依赖）；VIP/付费/充电/登录可见/风控校验内容一律不支持，不做任何绕过。已完成且有本地文件的导出记录支持在本地目录打开定位与删除文件；导出记录支持单条删除（文件仍在时可选择「仅删记录」或「一起删除」本地文件，进行中任务会先取消）以及「清理记录」一键清理失败、已取消和无本地文件的记录（不删除本地文件）。
- **设置**：下载目录选择与打开本地目录、数据目录展示与打开本地目录、运行环境（组件安装目录、ffmpeg 套件、sidecar 本地服务、下载镜像）、音源启停、免责声明。
- **单窗口运行**：同一时间只允许运行一个应用窗口；重复启动会激活已有窗口（最小化时会恢复），不会多开窗口或重复拉起后台服务。

## 目录结构

```
magic-fetch/
  magic_fetch/            Python 端
    domain/               领域模型与 MusicSource 抽象、错误体系
    sources/              7 个音源适配器 + HttpSource 基类 + 注册表
    library/              SQLite Repository 与迁移脚本
    service/              FastAPI 路由、DTO、服务层
    download/             下载管理器与文件名清洗
    streaming/            试听流代理（Range / 过期重试）
    video/                B 站视频解析（单条/多 P/合集）、音视频流下载、ffmpeg 封装/合并、导出流水线与任务管理
    cli/                  命令行入口（serve / search / download / video / sources / init-db）
  tests/                  pytest 测试（适配器用 mock，不访问真实站点）
  app/                    Flutter Windows 应用
    lib/core/             ApiClient、模型、SidecarManager、AudioBackend、FolderOpener、AppController、components/（运行环境组件管理）
    lib/features/         search / library / local / downloads / player / video / components / settings
    test/                 单元与组件测试（MockClient + FakeAudioBackend）
  packaging/server.spec   PyInstaller 配置（onedir + windowed）
  scripts/build_windows.ps1  一键打包脚本
  scripts/build_components.ps1 (+ .py)  组件包（ffmpeg 套件 / sidecar 修复包）构建与内置清单生成
  docs/                   需求、设计、ADR、架构说明
```

## 开发运行

### Python 端

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements-dev.txt
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\python.exe -m magic_fetch search "晴天" --limit 5 --sources netease,qqmusic
.\.venv\Scripts\python.exe -m magic_fetch search "晴天" --limit 5 --download 1,3
.\.venv\Scripts\python.exe -m magic_fetch video "https://www.bilibili.com/video/BV1xx411c7mD"
.\.venv\Scripts\python.exe -m magic_fetch video "BV1xx411c7mD" --format mp4
.\.venv\Scripts\python.exe -m magic_fetch video "https://space.bilibili.com/2142762/lists/3662502" --format mp4
.\.venv\Scripts\python.exe -m magic_fetch serve --port 8765 --token <token>
```

B 站导出需要 `ffmpeg` 与 `ffprobe`：解析优先级为环境变量 `MAGIC_FETCH_FFMPEG` / `MAGIC_FETCH_FFPROBE` > 数据目录 `runtime.json` 中记录的托管路径（应用内下载的 ffmpeg 套件）> 系统 `PATH`；未检测到 ffmpeg 时「视频」页会给出提示并禁用导出。ffmpeg 不随绿色包分发。

本地服务默认只监听 `127.0.0.1`，除 `/api/health` 外都需要 `X-Magic-Fetch-Token`（流接口也接受 `?token=`）。数据目录默认 `%LOCALAPPDATA%\magic-fetch`（首次启动会把旧 `%LOCALAPPDATA%\music-fetch` 迁移过来），可用 `--data-dir` 或环境变量 `MAGIC_FETCH_DATA_DIR` 覆盖。

### Flutter 端

需要 Flutter SDK（3.50+，本机位于 `D:\flutter-sdk\flutter\bin`）与 Visual Studio Build Tools 2022（C++ 桌面开发工作负载）。国内网络建议设置：

```powershell
$env:PUB_HOSTED_URL = "https://pub.flutter-io.cn"
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"
```

```powershell
cd app
flutter pub get
flutter analyze
flutter test
```

开发模式运行（不打包 sidecar，用环境变量让应用拉起 venv 中的 Python 端）：

```powershell
$env:MAGIC_FETCH_SIDECAR_CMD = "D:\path\to\magic-fetch\.venv\Scripts\python.exe -m magic_fetch serve"
$env:MAGIC_FETCH_SIDECAR_CWD = "D:\path\to\magic-fetch"
flutter run -d windows
```

## 打包 Windows 绿色包

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1
```

脚本依次执行：PyInstaller 构建 `dist\magic-fetch-server\` → `scripts/build_components.ps1` 生成 `dist\magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip`、`dist\magic-fetch-server-windows-x64-<Version>.zip` 与内置清单 `app\lib\core\components\component_manifest.g.dart`（首次会下载约 205MB 的上游 ffmpeg 压缩包到 `dist\components\cache\`，校验哈希后复用）→ `flutter build windows --release` → 把 sidecar 复制到 `app\build\windows\x64\runner\Release\sidecar\` → 压缩为 `dist\magic-fetch-windows-x64.zip`。

发版时同一个 GitHub Release（`v<Version>`）需上传三个资产：`magic-fetch-windows-x64.zip`（绿色包）、`magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip`（ffmpeg 套件）、`magic-fetch-server-windows-x64-<Version>.zip`（sidecar 修复包）；内置清单里的 SHA-256 必须与实际上传资产一致。

用户侧：解压后双击 `magic-fetch.exe`，应用会自动探测空闲端口、拉起 `sidecar\magic-fetch-server.exe` 并做健康检查；退出时结束子进程。数据写入 `%LOCALAPPDATA%\magic-fetch`（`music.db`、`downloads\`、`logs\sidecar.log`），应用目录可只读。

## 数据与隐私

- 全部数据本地存储；无账号、无云同步、无遥测。
- 本地服务仅绑定 `127.0.0.1`，每次启动生成随机 token。
- 不内置、不收集任何第三方账号 Cookie/token。

## 合规声明

- 仅限个人学习研究使用；下载内容不得传播、商用或公开分享。
- 公开授权源（Audius、ccMixter）请遵守其 CC 等授权条款（部分 CC BY-NC 不可商用）。
- 主流平台适配器只调用公开可访问的搜索、元数据与免费试听接口，不做 VIP/付费绕过、DRM 解密、验证码/反爬对抗。
- B 站视频导出仅用于个人学习研究：只处理公开可访问的视频（单个视频、多 P 投稿或公开合集，批量单次最多 50 项）的音频轨/视频流，不内置或收集任何 Cookie/账号凭据，不绕过会员/付费/充电/登录内容或风控校验；导出内容请勿传播、商用或公开分享。
- 非官方平台接口可能随时失效，单源失效不影响其他源与本地曲库。

## 文档

- [docs/requirements.md](docs/requirements.md)：需求与验收标准
- [docs/design/0001-mvp-architecture.md](docs/design/0001-mvp-architecture.md)：架构与接口设计（含各平台实测口径）
- [docs/design/0002-bilibili-audio-export.md](docs/design/0002-bilibili-audio-export.md)：B 站视频音频导出设计
- [docs/design/0003-bilibili-video-mp4-export.md](docs/design/0003-bilibili-video-mp4-export.md)：B 站视频 MP4 导出与多 P/合集批量设计
- [docs/design/0004-play-history-and-search-session.md](docs/design/0004-play-history-and-search-session.md)：播放历史与搜索会话设计
- [docs/design/0005-runtime-components-download.md](docs/design/0005-runtime-components-download.md)：运行环境组件下载与修复设计
- [docs/adr/0001-python-sidecar-http.md](docs/adr/0001-python-sidecar-http.md)：架构决策记录
- [docs/architecture.md](docs/architecture.md)：模块职责与数据流
- [BACKLOG.md](BACKLOG.md)：当前状态与待办

## 许可证

本项目采用 [MIT License](LICENSE) 授权。
