"""视频导出管理器：单工作协程串行处理 B 站音频/视频导出（含多 P/合集批量），支持进度、取消、重试与启动恢复。"""

from __future__ import annotations

import asyncio
import logging
import os
import shutil
from pathlib import Path
from uuid import uuid4

import httpx

from music_fetch.config import AppConfig
from music_fetch.domain.errors import MediaToolError, VideoError, VideoUnavailableError, VideoUrlError
from music_fetch.download.filename import build_filename, ensure_within_directory, unique_path
from music_fetch.library.repository import Repository, VideoExportRecord
from music_fetch.service.errors import ApiError
from music_fetch.service.schemas import VideoExportDTO
from music_fetch.video.downloader import MediaStreamDownloader
from music_fetch.video.models import (
    ACTIVE_VIDEO_STATUSES,
    EXPORT_FORMAT_M4A,
    EXPORT_FORMAT_MP4,
    EXPORT_FORMATS,
    MAX_BATCH_SIZE,
    CollectionRef,
    ExportCancelled,
    ResolvedVideo,
    VideoExportStatus,
    VideoRef,
)
from music_fetch.video.pipelines import (
    AudioExportPipeline,
    ExportPipeline,
    VideoExportPipeline,
    select_audio_stream,
    select_video_stream,
)
from music_fetch.video.resolver import VideoResolver
from music_fetch.video.tools import MediaToolchain
from music_fetch.video.url import VideoUrlNormalizer

logger = logging.getLogger(__name__)


class VideoExportManager:
    def __init__(
        self,
        repository: Repository,
        config: AppConfig,
        normalizer: VideoUrlNormalizer,
        resolver: VideoResolver,
        toolchain: MediaToolchain,
        downloader: MediaStreamDownloader,
    ) -> None:
        self._repository = repository
        self._config = config
        self._normalizer = normalizer
        self._resolver = resolver
        self._toolchain = toolchain
        self._downloader = downloader
        self._pipelines: dict[str, ExportPipeline] = {
            EXPORT_FORMAT_M4A: AudioExportPipeline(toolchain, downloader),
            EXPORT_FORMAT_MP4: VideoExportPipeline(toolchain, downloader),
        }
        self._queue: asyncio.Queue[int] = asyncio.Queue()
        self._worker: asyncio.Task[None] | None = None
        self._cancel_events: dict[int, asyncio.Event] = {}
        self._progress: dict[int, tuple[int, int | None]] = {}

    @property
    def _temp_root(self) -> Path:
        return self._config.data_dir / "tmp" / "video-export"

    # ---------- 生命周期 ----------

    def start(self) -> None:
        pending_ids = self._repository.recover_interrupted_video_exports()
        shutil.rmtree(self._temp_root, ignore_errors=True)
        if self._worker is None or self._worker.done():
            self._worker = asyncio.create_task(self._run(), name="video-export-worker")
        for export_id in pending_ids:
            self._cancel_events.setdefault(export_id, asyncio.Event())
            self._progress.setdefault(export_id, (0, None))
            self._queue.put_nowait(export_id)

    async def stop(self) -> None:
        if self._worker is not None:
            self._worker.cancel()
            try:
                await self._worker
            except asyncio.CancelledError:
                pass
            self._worker = None
        await self._downloader.aclose()

    # ---------- 对外操作 ----------

    async def create_export(self, raw_url: str, format: str = EXPORT_FORMAT_M4A) -> VideoExportDTO:
        if format not in EXPORT_FORMATS:
            raise ApiError(400, "INVALID_EXPORT_FORMAT", "不支持的导出格式，仅支持 m4a 或 mp4")
        try:
            target = await self._normalizer.normalize(raw_url)
        except VideoUrlError as error:
            raise ApiError(400, "INVALID_VIDEO_URL", error.user_message) from error
        if isinstance(target, CollectionRef):
            raise ApiError(400, "BATCH_REQUIRED", "合集链接请使用批量导出 MP4")
        tools = await self._toolchain.status()
        if not tools.ready:
            raise ApiError(
                409,
                "FFMPEG_NOT_AVAILABLE",
                tools.message or "未检测到 ffmpeg 或 ffprobe，无法导出",
            )
        reusable = self._repository.find_reusable_video_export(target.canonical_url, format)
        if reusable is not None:
            if reusable.status != VideoExportStatus.DONE.value:
                return self._to_dto(reusable)
            if reusable.file_path and Path(reusable.file_path).exists():
                return self._to_dto(reusable)
            # 已完成但文件已不存在：作废旧记录，重新创建
            self._repository.delete_video_export(reusable.id)
        record = self._repository.create_video_export(
            target.canonical_url, target.bvid, target.page, format=format
        )
        self._progress[record.id] = (0, None)
        self._cancel_events[record.id] = asyncio.Event()
        self._queue.put_nowait(record.id)
        return self._to_dto(record)

    async def create_batch(
        self, raw_url: str, format: str = EXPORT_FORMAT_MP4
    ) -> tuple[str | None, list[VideoExportDTO]]:
        """为多 P 投稿或合集批量创建 MP4 导出任务（≤50 项），复用已有任务。"""
        if format != EXPORT_FORMAT_MP4:
            raise ApiError(400, "INVALID_EXPORT_FORMAT", "批量导出仅支持 mp4 格式")
        try:
            target = await self._normalizer.normalize(raw_url)
        except VideoUrlError as error:
            raise ApiError(400, "INVALID_VIDEO_URL", error.user_message) from error
        try:
            resolved = await self._resolver.resolve_target(target)
        except VideoUrlError as error:
            raise ApiError(400, "INVALID_VIDEO_URL", error.user_message) from error
        except VideoError as error:
            raise ApiError(422, "VIDEO_UNAVAILABLE", error.user_message) from error
        if isinstance(resolved, ResolvedVideo):
            raise ApiError(400, "NOT_PLAYLIST", "该链接不是多 P 视频或合集，请使用单条导出")
        entries = resolved.entries
        if not entries:
            raise ApiError(422, "VIDEO_UNAVAILABLE", "未找到可导出的条目")
        if len(entries) > MAX_BATCH_SIZE:
            unit = "个分 P" if resolved.kind == "parts" else "个视频"
            raise ApiError(
                422,
                "VIDEO_BATCH_TOO_LARGE",
                f"该合集共 {len(entries)} {unit}，单次最多导出 {MAX_BATCH_SIZE} 个",
            )
        tools = await self._toolchain.status()
        if not tools.ready:
            raise ApiError(
                409,
                "FFMPEG_NOT_AVAILABLE",
                tools.message or "未检测到 ffmpeg 或 ffprobe，无法导出",
            )
        ordered: list[VideoExportDTO | None] = [None] * len(entries)
        new_entries: list[tuple[str, str | None, int]] = []
        new_positions: list[int] = []
        for position, entry in enumerate(entries):
            reusable = self._repository.find_reusable_video_export(entry.url, EXPORT_FORMAT_MP4)
            if reusable is not None:
                if reusable.status != VideoExportStatus.DONE.value or (
                    reusable.file_path and Path(reusable.file_path).exists()
                ):
                    ordered[position] = self._to_dto(reusable)
                    continue
                self._repository.delete_video_export(reusable.id)
            new_entries.append((entry.url, entry.bvid, entry.page))
            new_positions.append(position)
        batch_id: str | None = uuid4().hex if new_entries else None
        if new_entries and batch_id is not None:
            records = self._repository.create_video_export_batch(
                new_entries, format=EXPORT_FORMAT_MP4, batch_id=batch_id
            )
            for position, record in zip(new_positions, records):
                self._progress[record.id] = (0, None)
                self._cancel_events[record.id] = asyncio.Event()
                ordered[position] = self._to_dto(record)
            for record in records:
                self._queue.put_nowait(record.id)
        return batch_id, [item for item in ordered if item is not None]

    def get_export(self, export_id: int) -> VideoExportDTO | None:
        record = self._repository.get_video_export(export_id)
        return self._to_dto(record) if record else None

    def list_exports(self, active_only: bool = False) -> list[VideoExportDTO]:
        return [
            self._to_dto(record) for record in self._repository.list_video_exports(active_only)
        ]

    def retry(self, export_id: int) -> VideoExportDTO:
        record = self._repository.get_video_export(export_id)
        if record is None:
            raise ApiError(404, "VIDEO_EXPORT_NOT_FOUND", "导出任务不存在")
        if record.status not in (
            VideoExportStatus.FAILED.value,
            VideoExportStatus.CANCELLED.value,
        ):
            raise ApiError(409, "VIDEO_EXPORT_NOT_RETRYABLE", "只有失败或已取消的任务可以重试")
        self._progress[export_id] = (0, None)
        self._cancel_events[export_id] = asyncio.Event()
        updated = self._repository.update_video_export(
            export_id,
            status=VideoExportStatus.PENDING.value,
            error=None,
            file_path=None,
            file_size=None,
            received_bytes=0,
            total_bytes=None,
        )
        self._queue.put_nowait(export_id)
        return self._to_dto(updated)

    def cancel(self, export_id: int) -> VideoExportDTO:
        record = self._repository.get_video_export(export_id)
        if record is None:
            raise ApiError(404, "VIDEO_EXPORT_NOT_FOUND", "导出任务不存在")
        if record.status == VideoExportStatus.PENDING.value:
            event = self._cancel_events.setdefault(export_id, asyncio.Event())
            event.set()
            updated = self._repository.update_video_export(
                export_id, status=VideoExportStatus.CANCELLED.value, error=None
            )
            return self._to_dto(updated)
        if record.status in ACTIVE_VIDEO_STATUSES:
            event = self._cancel_events.setdefault(export_id, asyncio.Event())
            event.set()
            return self._to_dto(record)
        raise ApiError(409, "VIDEO_EXPORT_NOT_CANCELLABLE", "任务当前状态不可取消")

    def cancel_batch(self, batch_id: str) -> list[VideoExportDTO]:
        records = self._repository.list_video_exports_by_batch(batch_id)
        if not records:
            raise ApiError(404, "BATCH_NOT_FOUND", "批量任务不存在")
        result: list[VideoExportDTO] = []
        for record in records:
            current = record
            if record.status == VideoExportStatus.PENDING.value or (
                record.status in ACTIVE_VIDEO_STATUSES
            ):
                try:
                    dto = self.cancel(record.id)
                except ApiError:
                    latest = self._repository.get_video_export(record.id)
                    dto = self._to_dto(latest or current)
                result.append(dto)
            else:
                result.append(self._to_dto(record))
        return result

    def delete_file(self, export_id: int) -> None:
        record = self._repository.get_video_export(export_id)
        if record is None:
            raise ApiError(404, "VIDEO_EXPORT_NOT_FOUND", "导出任务不存在")
        if record.status != VideoExportStatus.DONE.value or not record.file_path:
            raise ApiError(404, "FILE_NOT_FOUND", "该导出任务没有本地文件")
        resolved = Path(record.file_path).resolve()
        try:
            resolved.unlink(missing_ok=True)
        except OSError as error:
            raise ApiError(
                500, "FILE_DELETE_FAILED", "删除本地文件失败，请检查文件是否被占用"
            ) from error
        self._repository.update_video_export(export_id, file_path=None, file_size=None)

    def delete_export(self, export_id: int, *, delete_file: bool = False) -> None:
        """删除导出记录；任务进行中时顺带取消，delete_file 为真时同时删除本地文件。"""
        record = self._repository.get_video_export(export_id)
        if record is None:
            raise ApiError(404, "VIDEO_EXPORT_NOT_FOUND", "导出任务不存在")
        if record.status in ACTIVE_VIDEO_STATUSES:
            self._cancel_events.setdefault(export_id, asyncio.Event()).set()
        if delete_file and record.file_path:
            try:
                Path(record.file_path).unlink(missing_ok=True)
            except OSError as error:
                raise ApiError(
                    500, "FILE_DELETE_FAILED", "删除本地文件失败，请检查文件是否被占用"
                ) from error
        self._repository.delete_video_export(export_id)
        self._progress.pop(export_id, None)
        self._cancel_events.pop(export_id, None)

    def clear_finished_exports(self) -> int:
        """清理失败、已取消、已完成但本地文件已不存在的记录（不删除任何本地文件）。"""
        removed = 0
        finished_removable = (
            VideoExportStatus.FAILED.value,
            VideoExportStatus.CANCELLED.value,
        )
        for record in self._repository.list_video_exports():
            if record.status not in finished_removable and record.status != VideoExportStatus.DONE.value:
                continue
            if (
                record.status == VideoExportStatus.DONE.value
                and record.file_path
                and Path(record.file_path).exists()
            ):
                continue
            self._repository.delete_video_export(record.id)
            self._progress.pop(record.id, None)
            self._cancel_events.pop(record.id, None)
            removed += 1
        return removed

    # ---------- 内部实现 ----------

    def _download_dir(self) -> Path:
        raw = self._repository.get_setting("download_dir")
        return Path(raw) if raw else self._config.default_download_dir

    def _to_dto(self, record: VideoExportRecord) -> VideoExportDTO:
        received, total = self._progress.get(record.id, (record.received_bytes, record.total_bytes))
        if record.status == VideoExportStatus.DONE.value and record.file_size is not None:
            received = record.file_size
            total = record.file_size
        return VideoExportDTO(
            id=record.id,
            source_url=record.source_url,
            bvid=record.bvid,
            page=record.page,
            title=record.title,
            uploader=record.uploader,
            duration_ms=record.duration_ms,
            cover_url=record.cover_url,
            audio_bitrate_kbps=record.audio_bitrate_kbps,
            status=record.status,
            received_bytes=received,
            total_bytes=total,
            file_path=record.file_path,
            file_size=record.file_size,
            error=record.error,
            created_at=record.created_at,
            updated_at=record.updated_at,
            format=record.format,
            batch_id=record.batch_id,
            batch_index=record.batch_index,
            video_codec=record.video_codec,
            video_width=record.video_width,
            video_height=record.video_height,
            video_bitrate_kbps=record.video_bitrate_kbps,
        )

    async def _run(self) -> None:
        while True:
            export_id = await self._queue.get()
            try:
                record = self._repository.get_video_export(export_id)
                if record is None:
                    self._cancel_events.pop(export_id, None)
                    continue
                if record.status != VideoExportStatus.PENDING.value:
                    if record.status == VideoExportStatus.CANCELLED.value:
                        self._cancel_events.pop(export_id, None)
                    continue
                await self._process(record)
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("视频导出任务 %s 处理异常", export_id)
                try:
                    self._repository.update_video_export(
                        export_id,
                        status=VideoExportStatus.FAILED.value,
                        error="导出失败：内部错误，请重试",
                    )
                except Exception:
                    logger.exception("记录视频导出任务 %s 失败状态时异常", export_id)
            finally:
                self._queue.task_done()

    async def _process(self, record: VideoExportRecord) -> None:
        export_id = record.id
        fmt = record.format or EXPORT_FORMAT_M4A
        cancel_event = self._cancel_events.setdefault(export_id, asyncio.Event())
        temp_dir = self._temp_root / str(export_id)
        part_path: Path | None = None
        try:
            if cancel_event.is_set():
                raise ExportCancelled()
            pipeline = self._pipelines.get(fmt)
            if pipeline is None:
                raise VideoUrlError("不支持的导出格式，仅支持 m4a 或 mp4")
            self._repository.update_video_export(
                export_id, status=VideoExportStatus.RESOLVING.value, error=None
            )
            self._progress[export_id] = (0, None)
            target = await self._normalizer.normalize(record.source_url)
            if not isinstance(target, VideoRef):
                raise VideoUrlError("仅支持单个视频导出")
            ref = target
            if cancel_event.is_set():
                raise ExportCancelled()
            resolved = await self._resolver.resolve(ref)
            info = resolved.info
            if fmt == EXPORT_FORMAT_MP4:
                video = select_video_stream(resolved)
                audio = select_audio_stream(resolved)
                metadata: dict[str, object] = {
                    "audio_bitrate_kbps": audio.bitrate_kbps,
                    "video_codec": video.codec,
                    "video_width": video.width,
                    "video_height": video.height,
                    "video_bitrate_kbps": video.bitrate_kbps,
                }
            else:
                audio = select_audio_stream(resolved)
                metadata = {"audio_bitrate_kbps": audio.bitrate_kbps}
            if cancel_event.is_set():
                raise ExportCancelled()
            self._repository.update_video_export(
                export_id,
                bvid=info.bvid or record.bvid,
                title=info.title,
                uploader=info.uploader,
                duration_ms=info.duration_ms,
                cover_url=info.cover_url,
                **metadata,
            )
            self._repository.update_video_export(
                export_id, status=VideoExportStatus.DOWNLOADING.value
            )
            download_dir = self._download_dir()
            download_dir.mkdir(parents=True, exist_ok=True)
            filename = build_filename(
                info.uploader or "未知UP主", info.title or "未知标题", "B站", pipeline.format
            )
            final_path = unique_path(download_dir, filename)
            ensure_within_directory(final_path, download_dir)
            part_path = final_path.with_name(final_path.name + ".part")

            def on_progress(received: int, total: int | None) -> None:
                self._progress[export_id] = (received, total)

            def on_transcoding() -> None:
                self._repository.update_video_export(
                    export_id, status=VideoExportStatus.TRANSCODING.value
                )

            await pipeline.produce(
                resolved=resolved,
                temp_dir=temp_dir,
                target_part=part_path,
                title=info.title,
                artist=info.uploader,
                on_progress=on_progress,
                on_transcoding=on_transcoding,
                cancel=cancel_event,
            )
            if cancel_event.is_set():
                raise ExportCancelled()
            file_size = part_path.stat().st_size
            os.replace(part_path, final_path)
            part_path = None
            self._progress[export_id] = (file_size, file_size)
            self._repository.update_video_export(
                export_id,
                status=VideoExportStatus.DONE.value,
                file_path=str(final_path),
                file_size=file_size,
                received_bytes=file_size,
                total_bytes=file_size,
                error=None,
            )
        except ExportCancelled:
            self._cleanup_file(part_path)
            part_path = None
            self._repository.update_video_export(
                export_id, status=VideoExportStatus.CANCELLED.value, error=None
            )
        except (VideoError, MediaToolError) as error:
            self._cleanup_file(part_path)
            part_path = None
            self._repository.update_video_export(
                export_id, status=VideoExportStatus.FAILED.value, error=error.user_message
            )
        except httpx.TimeoutException:
            self._cleanup_file(part_path)
            part_path = None
            self._repository.update_video_export(
                export_id, status=VideoExportStatus.FAILED.value, error="下载超时，请重试"
            )
        except httpx.HTTPError:
            self._cleanup_file(part_path)
            part_path = None
            self._repository.update_video_export(
                export_id, status=VideoExportStatus.FAILED.value, error="下载失败：网络错误"
            )
        except OSError:
            self._cleanup_file(part_path)
            part_path = None
            self._repository.update_video_export(
                export_id,
                status=VideoExportStatus.FAILED.value,
                error="写入文件失败，请检查磁盘空间与下载目录",
            )
        finally:
            self._cleanup_file(part_path)
            shutil.rmtree(temp_dir, ignore_errors=True)
            self._progress.pop(export_id, None)
            self._cancel_events.pop(export_id, None)

    @staticmethod
    def _cleanup_file(path: Path | None) -> None:
        if path is None:
            return
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass
