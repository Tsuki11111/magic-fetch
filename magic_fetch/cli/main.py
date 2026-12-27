"""命令行入口：serve / search / download / video / sources / init-db。"""

from __future__ import annotations

import argparse
import asyncio
import logging
import os
import secrets
import sys
from dataclasses import replace
from logging.handlers import RotatingFileHandler
from pathlib import Path
from typing import Sequence

from magic_fetch.config import AppConfig
from magic_fetch.domain.errors import VideoUrlError
from magic_fetch.domain.models import DownloadStatus
from magic_fetch.download.manager import DownloadManager
from magic_fetch.library.repository import Repository
from magic_fetch.parent_watch import start_parent_watchdog
from magic_fetch.service.errors import ApiError
from magic_fetch.service.schemas import VideoExportDTO
from magic_fetch.service.search_service import SearchService
from magic_fetch.service.source_service import SourceService
from magic_fetch.sources.registry import create_default_registry
from magic_fetch.video.downloader import MediaStreamDownloader
from magic_fetch.video.manager import VideoExportManager
from magic_fetch.video.models import (
    ACTIVE_VIDEO_STATUSES,
    CollectionRef,
    VideoExportStatus,
    VideoRef,
)
from magic_fetch.video.resolver import YtDlpVideoResolver
from magic_fetch.video.tools import SystemMediaToolchain
from magic_fetch.video.url import VideoUrlNormalizer

logger = logging.getLogger("magic_fetch.cli")


def _format_duration(duration_ms: int | None) -> str:
    if not duration_ms or duration_ms <= 0:
        return "-"
    total_seconds = duration_ms // 1000
    return f"{total_seconds // 60:02d}:{total_seconds % 60:02d}"


def _display_width(text: str) -> int:
    """终端列宽估算：中日韩字符按 2 列计算，用于简单对齐。"""
    return sum(2 if ord(char) >= 0x2E80 else 1 for char in text)


def _pad(text: str, width: int) -> str:
    value = str(text or "")
    return value + " " * max(0, width - _display_width(value))


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="magic-fetch", description="音乐搜索聚合与下载工具（Python 端）")
    parser.add_argument("--data-dir", help="数据目录（默认 %%LOCALAPPDATA%%\\magic-fetch）")
    subcommands = parser.add_subparsers(dest="command", required=True)

    serve = subcommands.add_parser("serve", help="启动本地 HTTP 服务（供 Flutter 应用调用）")
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=8765)
    serve.add_argument("--token", help="访问 token（未提供时读取 MAGIC_FETCH_TOKEN 或自动生成）")
    serve.add_argument("--parent-pid", type=int, help="父进程 PID；父进程退出后自动退出")
    # 同时支持写在 serve 之后（Flutter/Sidecar 启动约定），SUPPRESS 避免覆盖全局 --data-dir
    serve.add_argument("--data-dir", default=argparse.SUPPRESS, help="数据目录（同全局 --data-dir）")

    search = subcommands.add_parser(
        "search", help="搜索曲目（结果不落库；可用 --download 按序号直接下载）"
    )
    search.add_argument("keyword")
    search.add_argument("--limit", type=int, default=10)
    search.add_argument("--sources", help="限定音源，逗号分隔，如 audius,ccmixter")
    search.add_argument(
        "--download", metavar="序号", help="在同一进程内下载指定结果序号，逗号分隔，如 1,3"
    )

    download = subcommands.add_parser("download", help="按曲目 id 下载到本地（仅已落库曲目）")
    download.add_argument("track_ids", nargs="+", type=int)

    video = subcommands.add_parser(
        "video", help="解析 B 站视频并导出 m4a 音频或 mp4 视频（支持多 P/合集批量）"
    )
    video.add_argument("url")
    video.add_argument(
        "--format", choices=("m4a", "mp4"), default="m4a", help="导出格式（默认 m4a）"
    )

    subcommands.add_parser("sources", help="列出内置音源与启停状态")
    subcommands.add_parser("init-db", help="初始化数据库")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except (OSError, ValueError):
                pass
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.command == "serve":
            return _serve(args)
        if args.command == "search":
            return asyncio.run(_search(args))
        if args.command == "download":
            return asyncio.run(_download(args))
        if args.command == "video":
            return asyncio.run(_video(args))
        if args.command == "sources":
            return asyncio.run(_sources(args))
        if args.command == "init-db":
            return _init_db(args)
    except KeyboardInterrupt:
        return 130
    return 0


def _configure_logging(logs_dir: Path, *, console: bool) -> None:
    logs_dir.mkdir(parents=True, exist_ok=True)
    root = logging.getLogger()
    root.setLevel(logging.INFO)
    for handler in list(root.handlers):
        root.removeHandler(handler)
    file_handler = RotatingFileHandler(
        logs_dir / "sidecar.log", maxBytes=2 * 1024 * 1024, backupCount=3, encoding="utf-8"
    )
    file_handler.setFormatter(
        logging.Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s")
    )
    root.addHandler(file_handler)
    if console and sys.stderr is not None:
        console_handler = logging.StreamHandler(sys.stderr)
        console_handler.setFormatter(logging.Formatter("%(levelname)s %(message)s"))
        root.addHandler(console_handler)


def _serve(args: argparse.Namespace) -> int:
    config = AppConfig.from_env(args.data_dir, args.token)
    generated_token = config.token is None
    if config.token is None:
        config = replace(config, token=secrets.token_hex(16))
    config.ensure_directories()
    _configure_logging(config.logs_dir, console=True)
    logger.info(
        "magic-fetch sidecar 启动：data_dir=%s host=%s port=%s",
        config.data_dir,
        args.host,
        args.port,
    )
    if generated_token and sys.stdout is not None:
        print(f"访问 token：{config.token}")
    if args.parent_pid:
        start_parent_watchdog(args.parent_pid)

    import uvicorn

    from magic_fetch.service.app import create_app

    app = create_app(config)
    uvicorn.run(app, host=args.host, port=args.port, log_level="warning", access_log=False)
    return 0


async def _search(args: argparse.Namespace) -> int:
    from magic_fetch.service.pending_tracks import PendingTrackStore

    config = AppConfig.from_env(args.data_dir)
    config.ensure_directories()
    repository = Repository(config.db_path)
    repository.initialize()
    registry = create_default_registry()
    pending_store = PendingTrackStore.for_repository(repository)
    service = SearchService(repository, registry, pending_store=pending_store)
    source_filter = (
        [item.strip() for item in args.sources.split(",") if item.strip()] if args.sources else None
    )
    try:
        result = await service.search(args.keyword, limit=args.limit, sources=source_filter)
        for failure in result.failures:
            print(f"[失败源] {failure.source}: {failure.message}", file=sys.stderr)
        if not result.items:
            print("没有找到结果")
            return 1

        header = (
            _pad("序号", 5)
            + _pad("来源", 12)
            + _pad("歌名", 34)
            + _pad("歌手", 20)
            + _pad("时长", 7)
            + _pad("试听", 5)
            + _pad("下载", 5)
            + "曲目ID"
        )
        print(header)
        for index, item in enumerate(result.items, start=1):
            track = item.track
            print(
                _pad(index, 5)
                + _pad(track.source, 12)
                + _pad(track.title[:30], 34)
                + _pad(track.artist[:16], 20)
                + _pad(_format_duration(track.duration_ms), 7)
                + _pad("是" if track.playable else "否", 5)
                + _pad("是" if track.downloadable else "否", 5)
                + str(item.id)
            )

        if not args.download:
            return 0
        selected = _parse_download_indices(args.download, len(result.items))
        if not selected:
            print(f"[错误] --download 序号无效：{args.download}", file=sys.stderr)
            return 1
        track_ids = [result.items[index - 1].id for index in selected]
        manager = DownloadManager(repository, registry, config, pending_store=pending_store)
        manager.start()
        try:
            return await _run_download_tasks(manager, track_ids)
        finally:
            await manager.stop()
    finally:
        await registry.aclose()


def _parse_download_indices(raw: str, total: int) -> list[int]:
    """解析 --download 的逗号分隔序号（1 起，去重保序）；非法返回空列表。"""
    indices: list[int] = []
    for part in raw.split(","):
        text = part.strip()
        if not text:
            continue
        if not text.isdigit():
            return []
        value = int(text)
        if value < 1 or value > total:
            return []
        if value not in indices:
            indices.append(value)
    return indices


async def _run_download_tasks(manager: DownloadManager, track_ids: list[int]) -> int:
    """把曲目加入下载队列并等待完成，返回退出码。"""
    try:
        tasks = manager.create_tasks(track_ids)
    except ApiError as error:
        print(f"[错误] {error.message}", file=sys.stderr)
        return 1
    pending = {task.id for task in tasks}
    exit_code = 0
    while pending:
        await asyncio.sleep(0.2)
        for task_id in list(pending):
            current = manager.get_download(task_id)
            if current is None or current.status not in (
                DownloadStatus.PENDING.value,
                DownloadStatus.DOWNLOADING.value,
            ):
                pending.discard(task_id)
                if current is None or current.status != DownloadStatus.DONE.value:
                    exit_code = 1
                    reason = current.error if current else "任务不存在"
                    print(f"[失败] 任务 {task_id}: {reason}", file=sys.stderr)
                else:
                    print(f"[完成] {current.title} -> {current.file_path}")
    return exit_code


async def _download(args: argparse.Namespace) -> int:
    config = AppConfig.from_env(args.data_dir)
    config.ensure_directories()
    repository = Repository(config.db_path)
    repository.initialize()
    registry = create_default_registry()
    manager = DownloadManager(repository, registry, config)
    manager.start()
    try:
        return await _run_download_tasks(manager, list(args.track_ids))
    finally:
        await manager.stop()
        await registry.aclose()


def _video_progress_label(current: VideoExportDTO, fmt: str) -> str:
    if current.status == VideoExportStatus.PENDING.value:
        return "排队中…"
    if current.status == VideoExportStatus.RESOLVING.value:
        return "解析视频信息…"
    if current.status == VideoExportStatus.DOWNLOADING.value:
        prefix = "下载音轨" if fmt == "m4a" else "下载"
        if current.total_bytes:
            percent = round(current.received_bytes / current.total_bytes * 100)
            return f"{prefix} {percent}%"
        return f"{prefix}…"
    return "合并为 mp4…" if fmt == "mp4" else "封装为 m4a…"


async def _wait_task(
    manager: VideoExportManager, task_id: int, fmt: str, prefix: str = ""
) -> VideoExportDTO | None:
    current = manager.get_export(task_id)
    last_label = ""
    while current is not None and current.status in ACTIVE_VIDEO_STATUSES:
        await asyncio.sleep(0.2)
        current = manager.get_export(task_id)
        if current is None or current.status not in ACTIVE_VIDEO_STATUSES:
            break
        label = _video_progress_label(current, fmt)
        if label != last_label:
            print(f"{prefix}{label}", flush=True)
            last_label = label
    return current


async def _run_video_batch(
    manager: VideoExportManager, batch_id: str | None, items: list[VideoExportDTO], fmt: str
) -> int:
    total = len(items)
    if total == 1:
        item = items[0]
        print(f"导出任务 #{item.id}：{item.source_url}")
        current = await _wait_task(manager, item.id, fmt)
        if current is not None and current.status == VideoExportStatus.DONE.value:
            print(f"[完成] {current.uploader} - {current.title} -> {current.file_path}")
            return 0
        reason = current.error if current is not None and current.error else "导出未完成"
        print(f"[失败] {reason}", file=sys.stderr)
        return 1
    print(f"批量导出：共 {total} 项" + (f"（批次 {batch_id}）" if batch_id else ""))
    succeeded = 0
    for index, item in enumerate(items, start=1):
        prefix = f"[{index}/{total}] "
        if item.status == VideoExportStatus.DONE.value:
            succeeded += 1
            print(f"{prefix}[已存在] {item.uploader} - {item.title} -> {item.file_path}")
            continue
        if item.status not in ACTIVE_VIDEO_STATUSES:
            reason = item.error or "导出未完成"
            print(f"{prefix}[失败] {reason}", file=sys.stderr)
            continue
        current = await _wait_task(manager, item.id, fmt, prefix=f"{prefix}导出任务 #{item.id}：")
        if current is not None and current.status == VideoExportStatus.DONE.value:
            succeeded += 1
            print(f"{prefix}[完成] {current.uploader} - {current.title} -> {current.file_path}")
        else:
            reason = current.error if current is not None and current.error else "导出未完成"
            print(f"{prefix}[失败] {reason}", file=sys.stderr)
    print(f"[汇总] 成功 {succeeded} / {total}")
    return 0 if succeeded == total else 1


async def _video(args: argparse.Namespace) -> int:
    fmt = getattr(args, "format", "m4a")
    config = AppConfig.from_env(args.data_dir)
    config.ensure_directories()
    repository = Repository(config.db_path)
    repository.initialize()
    normalizer = VideoUrlNormalizer()
    resolver = YtDlpVideoResolver()
    toolchain = SystemMediaToolchain(data_dir=config.data_dir)
    downloader = MediaStreamDownloader()
    manager = VideoExportManager(repository, config, normalizer, resolver, toolchain, downloader)
    manager.start()
    try:
        try:
            target = await normalizer.normalize(args.url)
        except VideoUrlError as error:
            print(f"[错误] {error.user_message}", file=sys.stderr)
            return 1
        is_collection = isinstance(target, CollectionRef)
        if fmt == "m4a":
            if is_collection:
                print("[错误] 合集链接请使用 --format mp4 批量导出", file=sys.stderr)
                return 1
            try:
                task = await manager.create_export(args.url)
            except ApiError as error:
                print(f"[错误] {error.message}", file=sys.stderr)
                return 1
            print(f"导出任务 #{task.id}：{task.source_url}")
            current = await _wait_task(manager, task.id, fmt)
            if current is not None and current.status == VideoExportStatus.DONE.value:
                print(f"[完成] {current.uploader} - {current.title} -> {current.file_path}")
                return 0
            reason = current.error if current is not None and current.error else "导出未完成"
            print(f"[失败] {reason}", file=sys.stderr)
            return 1
        if isinstance(target, VideoRef) and target.page_explicit:
            try:
                task = await manager.create_export(args.url, format="mp4")
            except ApiError as error:
                print(f"[错误] {error.message}", file=sys.stderr)
                return 1
            return await _run_video_batch(manager, None, [task], "mp4")
        if is_collection:
            try:
                batch_id, items = await manager.create_batch(args.url, format="mp4")
            except ApiError as error:
                print(f"[错误] {error.message}", file=sys.stderr)
                return 1
            return await _run_video_batch(manager, batch_id, items, "mp4")
        # 无 ?p= 的普通视频链接：先尝试按多 P 批量创建，NOT_PLAYLIST 则按单条导出
        try:
            batch_id, items = await manager.create_batch(args.url, format="mp4")
            return await _run_video_batch(manager, batch_id, items, "mp4")
        except ApiError as error:
            if error.code != "NOT_PLAYLIST":
                print(f"[错误] {error.message}", file=sys.stderr)
                return 1
        try:
            task = await manager.create_export(args.url, format="mp4")
        except ApiError as error:
            print(f"[错误] {error.message}", file=sys.stderr)
            return 1
        return await _run_video_batch(manager, None, [task], "mp4")
    finally:
        await manager.stop()
        await normalizer.aclose()


async def _sources(args: argparse.Namespace) -> int:
    config = AppConfig.from_env(args.data_dir)
    config.ensure_directories()
    repository = Repository(config.db_path)
    repository.initialize()
    registry = create_default_registry()
    try:
        service = SourceService(repository, registry)
        for source in service.list_sources():
            kind = "公开授权" if source.is_public_licensed else "平台适配器"
            state = "启用" if source.enabled else "停用"
            print(f"{source.name:<10} {source.display_name:<12} {kind}  {state}")
    finally:
        await registry.aclose()
    return 0


def _init_db(args: argparse.Namespace) -> int:
    config = AppConfig.from_env(args.data_dir)
    config.ensure_directories()
    Repository(config.db_path).initialize()
    print(f"数据库已初始化：{config.db_path}")
    return 0
