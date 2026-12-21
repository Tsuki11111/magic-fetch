# ADR 0001 — Python 端以本地 HTTP Sidecar 与 Flutter 集成

- 日期：2026-12-20
- 状态：已接受（用户 2026-12-20 敲定）
- 相关：`docs/requirements.md`、`docs/design/0001-mvp-architecture.md`

## 背景

- 需求：Windows 桌面优先；Python 负责多源搜索/解析/下载与 SQLite 存储；Flutter 应用负责搜索、未下载试听、勾选下载、本地曲库播放；最终打包成用户侧双击即用的可执行程序。
- 未下载试听与内置主流平台适配器涉及自定义请求头（UA/Referer）、302 跳转、临时直链过期、Range 拖动，不能假设客户端音频引擎能直接处理。
- 候选方案：
  - A. 本地 HTTP sidecar（Python FastAPI 仅监听 127.0.0.1，Flutter 以 HTTP 调用，随包 sidecar 由 Flutter 拉起）。
  - B. 共享 SQLite + CLI 子进程（Flutter 用 `sqflite_common_ffi` 直读库，调 Python CLI 搜索/下载）。
  - C. Flutter WebView 壳 + Python 本地 Web UI。

## 决定

采用 **方案 A**：Python 端提供 FastAPI 本地服务作为 sidecar，SQLite 由 Python 独占读写；Flutter 通过 `http://127.0.0.1:<port>/api/*` 调用并校验随机 token；试听统一走服务端 `/api/stream/{track_id}` 流代理；打包时 PyInstaller `--onedir` 生成 sidecar，随 Flutter release 目录分发，由 Flutter 启动并做健康检查与退出清理。

## 理由

- **单一写者**：SQLite 只由 Python 写入，无跨语言并发与 schema 直接耦合；接口契约清晰，可用 OpenAPI/Apifox 管理并生成用例。
- **试听最稳**：headers、防盗链、302、Range、过期直链刷新全部集中在服务端，Flutter 只播本地稳定代理地址，客户端保持轻量（无需 `media_kit` 等重库）。
- **任务可靠**：下载队列、重试、取消、进度在服务端调度，关闭页面不影响；Flutter 轮询即可。
- **延展性**：后续 P1 插件只需在 Python 侧扩展；未来 Android/局域网模式可复用同一 API。

## 替代方案与放弃原因

- **B 共享 SQLite + CLI**：组件最少、无常驻服务；但试听需 Dart 端重做请求头/防盗链/过期刷新（`audioplayers` 不支持自定义头，`just_audio` 的 Windows 实现为社区维护），双端 schema 迁移需同步，下载进度/取消需轮询 DB 或解析 stdout，后续移动端无法复用。
- **C WebView 壳 + Web UI**：开发最快，但不是原生 Flutter 体验，依赖 WebView2 运行时，内存与体积更大，与“轻量 Flutter 应用”目标冲突。

## 后果

- **正面**：边界清晰、可测试、试听与下载体验稳定、轻量客户端、易于打包和后续扩展。
- **成本与风险**：需管理子进程生命周期（端口、孤儿进程、健康检查、退出清理）、本地 token 安全（仅 127.0.0.1 + 每会话随机 token）、打包链路多一步（PyInstaller 隐式导入）、HTTP 契约变更需双端同步。已在设计中以 `SidecarManager`、父进程存活检测、日志落盘与契约测试覆盖。
