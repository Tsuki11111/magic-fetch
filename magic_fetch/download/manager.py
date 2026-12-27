"""下载管理器：单工作协程串行下载，支持进度、取消、重试与启动恢复。"""

from __future__ import annotations

import asyncio
import logging
import os
from pathlib import Path

import httpx

from magic_fetch.config import AppConfig
from magic_fetch.domain.errors import MagicFetchError, SourceError
from magic_fetch.domain.models import DownloadStatus
from magic_fetch.download.filename import build_filename, ensure_within_directory, unique_path
from magic_fetch.library.repository import DownloadRecord, Repository, TrackRecord
from magic_fetch.service.errors import ApiError
from magic_fetch.service.pending_tracks import PendingTrackStore
from magic_fetch.service.schemas import DownloadDTO
from magic_fetch.sources.base import DEFAULT_USER_AGENT
from magic_fetch.sources.registry import SourceRegistry
from magic_fetch.tls import shared_ssl_context

logger = logging.getLogger(__name__)


class _DownloadCancelled(Exception):
    pass


class DownloadManager:
    def __init__(
        self,
        repository: Repository,
        registry: SourceRegistry,
        config: AppConfig,
        *,
        pending_store: PendingTrackStore | None = None,
        transport: httpx.AsyncBaseTransport | None = None,
        chunk_size: int = 64 * 1024,
    ) -> None:
        self._repository = repository
        self._registry = registry
        self._config = config
        self._pending = pending_store
        self._queue: asyncio.Queue[int] = asyncio.Queue()
        self._worker: asyncio.Task[None] | None = None
        self._cancel_requested: set[int] = set()
        self._progress: dict[int, tuple[int, int | None]] = {}
        self._chunk_size = chunk_size
        self._client = httpx.AsyncClient(
            follow_redirects=True,
            timeout=httpx.Timeout(30.0, connect=10.0),
            headers={"User-Agent": DEFAULT_USER_AGENT},
            transport=transport,
            verify=shared_ssl_context(),
        )

    # ---------- 生命周期 ----------

    def start(self) -> None:
        """启动工作协程并恢复上次未完成的任务。"""
        pending_ids = self._repository.recover_interrupted_downloads()
        if self._worker is None or self._worker.done():
            self._worker = asyncio.create_task(self._run(), name="download-worker")
        for download_id in pending_ids:
            self._queue.put_nowait(download_id)

    async def stop(self) -> None:
        if self._worker is not None:
            self._worker.cancel()
            try:
                await self._worker
            except asyncio.CancelledError:
                pass
            self._worker = None
        await self._client.aclose()

    # ---------- 对外操作 ----------

    def _resolve_track(self, track_id: int) -> TrackRecord | None:
        """取曲目记录：待定搜索曲目按原 ID 落库后返回。"""
        track = self._repository.get_track(track_id)
        if track is not None:
            return track
        if self._pending is not None:
            return self._pending.persist(track_id, self._repository)
        return None

    def create_tasks(self, track_ids: list[int]) -> list[DownloadDTO]:
        """校验并创建下载任务；已有进行中/已完成任务时复用。"""
        tracks = []
        for track_id in track_ids:
            track = self._resolve_track(track_id)
            if track is None:
                raise ApiError(404, "TRACK_NOT_FOUND", "曲目不存在")
            if not track.downloadable:
                raise ApiError(
                    409, "TRACK_NOT_DOWNLOADABLE", track.unavailable_reason or "该曲目不支持下载"
                )
            tracks.append(track)

        tasks: list[DownloadDTO] = []
        for track in tracks:
            reusable = self._repository.find_reusable_download(track.id)
            if reusable is not None:
                if reusable.status in (
                    DownloadStatus.PENDING.value,
                    DownloadStatus.DOWNLOADING.value,
                ):
                    tasks.append(self._to_dto(reusable))
                    continue
                if (
                    reusable.status == DownloadStatus.DONE.value
                    and reusable.file_path
                    and Path(reusable.file_path).exists()
                ):
                    tasks.append(self._to_dto(reusable))
                    continue
                # 已完成但文件已被删除：作废旧记录，重新创建
                self._repository.delete_download(reusable.id)
            task = self._repository.create_download(track.id)
            self._progress[task.id] = (0, None)
            self._queue.put_nowait(task.id)
            tasks.append(self._to_dto(task))
        return tasks

    def list_downloads(self, active_only: bool = False) -> list[DownloadDTO]:
        return [self._to_dto(record) for record in self._repository.list_downloads(active_only)]

    def get_download(self, download_id: int) -> DownloadDTO | None:
        record = self._repository.get_download(download_id)
        return self._to_dto(record) if record else None

    def retry(self, download_id: int) -> DownloadDTO:
        record = self._repository.get_download(download_id)
        if record is None:
            raise ApiError(404, "DOWNLOAD_NOT_FOUND", "下载任务不存在")
        if record.status not in (DownloadStatus.FAILED.value, DownloadStatus.CANCELLED.value):
            raise ApiError(409, "DOWNLOAD_NOT_RETRYABLE", "只有失败或已取消的任务可以重试")
        self._progress[download_id] = (0, None)
        updated = self._repository.update_download(
            download_id,
            status=DownloadStatus.PENDING.value,
            error=None,
            file_path=None,
            format=None,
            file_size=None,
        )
        self._queue.put_nowait(download_id)
        return self._to_dto(updated)

    def cancel(self, download_id: int) -> DownloadDTO:
        record = self._repository.get_download(download_id)
        if record is None:
            raise ApiError(404, "DOWNLOAD_NOT_FOUND", "下载任务不存在")
        if record.status == DownloadStatus.PENDING.value:
            updated = self._repository.update_download(
                download_id, status=DownloadStatus.CANCELLED.value, error=None
            )
            return self._to_dto(updated)
        if record.status == DownloadStatus.DOWNLOADING.value:
            self._cancel_requested.add(download_id)
            return self._to_dto(record)
        raise ApiError(409, "DOWNLOAD_NOT_CANCELLABLE", "任务当前状态不可取消")

    # ---------- 内部实现 ----------

    def _download_dir(self) -> Path:
        raw = self._repository.get_setting("download_dir")
        return Path(raw) if raw else self._config.default_download_dir

    def _to_dto(self, record: DownloadRecord) -> DownloadDTO:
        track = self._repository.get_track(record.track_id)
        received, total = self._progress.get(record.id, (0, None))
        if record.status == DownloadStatus.DONE.value and record.file_size is not None:
            received = record.file_size
            total = record.file_size
        return DownloadDTO(
            id=record.id,
            track_id=record.track_id,
            title=track.title if track else "未知曲目",
            artist=track.artist if track else "",
            status=record.status,
            received_bytes=received,
            total_bytes=total,
            file_path=record.file_path,
            error=record.error,
        )

    async def _run(self) -> None:
        while True:
            download_id = await self._queue.get()
            try:
                record = self._repository.get_download(download_id)
                if record is None or record.status != DownloadStatus.PENDING.value:
                    continue
                await self._download(record)
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("下载任务 %s 处理异常", download_id)
            finally:
                self._queue.task_done()

    async def _download(self, record: DownloadRecord) -> None:
        download_id = record.id
        if download_id in self._cancel_requested:
            self._cancel_requested.discard(download_id)
            self._repository.update_download(
                download_id, status=DownloadStatus.CANCELLED.value, error=None
            )
            return

        track = self._repository.get_track(record.track_id)
        if track is None:
            self._repository.update_download(
                download_id, status=DownloadStatus.FAILED.value, error="曲目不存在"
            )
            return
        source = self._registry.get(track.source)
        if source is None:
            self._repository.update_download(
                download_id, status=DownloadStatus.FAILED.value, error="对应的音源不可用"
            )
            return

        self._repository.update_download(
            download_id, status=DownloadStatus.DOWNLOADING.value, error=None
        )
        part_path: Path | None = None
        try:
            download_info = await source.resolve_download(track.to_track())
            download_dir = self._download_dir()
            download_dir.mkdir(parents=True, exist_ok=True)
            filename = build_filename(
                track.artist, track.title, source.display_name, download_info.file_ext
            )
            final_path = unique_path(download_dir, filename)
            ensure_within_directory(final_path, download_dir)
            part_path = final_path.with_name(final_path.name + ".part")
            headers = dict(download_info.headers)
            headers.setdefault("Accept-Encoding", "identity")
            async with self._client.stream(
                "GET", download_info.url, headers=headers
            ) as response:
                if response.status_code >= 400:
                    raise SourceError(f"下载地址不可用（上游 HTTP {response.status_code}）")
                total_header = response.headers.get("content-length")
                total = int(total_header) if total_header and total_header.isdigit() else None
                received = 0
                self._progress[download_id] = (0, total)
                with open(part_path, "wb") as file:
                    async for chunk in response.aiter_bytes(self._chunk_size):
                        if download_id in self._cancel_requested:
                            raise _DownloadCancelled()
                        if not chunk:
                            continue
                        file.write(chunk)
                        received += len(chunk)
                        self._progress[download_id] = (received, total)
            if received <= 0:
                raise SourceError("下载内容为空，请重试")
            os.replace(part_path, final_path)
            part_path = None
            self._progress[download_id] = (received, total if total is not None else received)
            self._repository.update_download(
                download_id,
                status=DownloadStatus.DONE.value,
                file_path=str(final_path),
                format=download_info.file_ext,
                file_size=received,
                error=None,
            )
        except _DownloadCancelled:
            self._cleanup_part(part_path)
            self._repository.update_download(
                download_id, status=DownloadStatus.CANCELLED.value, error=None
            )
        except MagicFetchError as error:
            self._cleanup_part(part_path)
            self._repository.update_download(
                download_id, status=DownloadStatus.FAILED.value, error=error.user_message
            )
        except httpx.TimeoutException:
            self._cleanup_part(part_path)
            self._repository.update_download(
                download_id, status=DownloadStatus.FAILED.value, error="下载超时，请重试"
            )
        except httpx.HTTPError:
            self._cleanup_part(part_path)
            self._repository.update_download(
                download_id, status=DownloadStatus.FAILED.value, error="下载失败：网络错误"
            )
        except (OSError, ValueError):
            self._cleanup_part(part_path)
            self._repository.update_download(
                download_id,
                status=DownloadStatus.FAILED.value,
                error="写入文件失败，请检查磁盘空间与下载目录",
            )
        finally:
            self._cancel_requested.discard(download_id)

    @staticmethod
    def _cleanup_part(part_path: Path | None) -> None:
        if part_path is None:
            return
        try:
            part_path.unlink(missing_ok=True)
        except OSError:
            pass
