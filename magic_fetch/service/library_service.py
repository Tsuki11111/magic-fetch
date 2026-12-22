"""曲库服务：查询本地曲目、组装 DTO、删除本地文件。"""

from __future__ import annotations

from pathlib import Path
from typing import Sequence

from magic_fetch.domain.models import DownloadStatus, Track
from magic_fetch.library.repository import DownloadRecord, Repository, TrackRecord
from magic_fetch.service.errors import ApiError
from magic_fetch.service.schemas import TrackDTO


class LibraryService:
    def __init__(self, repository: Repository) -> None:
        self._repository = repository

    @staticmethod
    def _pick_done_file(records: Sequence[DownloadRecord]) -> str | None:
        """取最新一条已完成且文件仍存在的本地路径。"""
        for record in reversed(records):
            if (
                record.status == DownloadStatus.DONE.value
                and record.file_path
                and Path(record.file_path).exists()
            ):
                return record.file_path
        return None

    def to_dtos(self, tracks: Sequence[TrackRecord]) -> list[TrackDTO]:
        downloads = self._repository.downloads_by_track([track.id for track in tracks])
        dtos: list[TrackDTO] = []
        for track in tracks:
            records = downloads.get(track.id, [])
            local_path = self._pick_done_file(records)
            latest_status = records[-1].status if records else None
            dtos.append(
                TrackDTO(
                    id=track.id,
                    source=track.source,
                    source_track_id=track.source_track_id,
                    title=track.title,
                    artist=track.artist,
                    album=track.album,
                    duration_ms=track.duration_ms,
                    cover_url=track.cover_url,
                    playable=track.playable,
                    downloadable=track.downloadable,
                    unavailable_reason=track.unavailable_reason,
                    license=track.license,
                    source_url=track.source_url,
                    downloaded=local_path is not None,
                    download_status=latest_status,
                    local_path=local_path,
                )
            )
        return dtos

    @staticmethod
    def pending_to_dto(track_id: int, track: Track) -> TrackDTO:
        """待定搜索曲目（仅内存、未落库）转换为 DTO。"""
        return TrackDTO(
            id=track_id,
            source=track.source,
            source_track_id=track.source_track_id,
            title=track.title,
            artist=track.artist,
            album=track.album,
            duration_ms=track.duration_ms,
            cover_url=track.cover_url,
            playable=track.playable,
            downloadable=track.downloadable,
            unavailable_reason=track.unavailable_reason,
            license=track.license,
            source_url=track.source_url,
            downloaded=False,
            download_status=None,
            local_path=None,
        )

    def list_tracks(
        self,
        query: str | None = None,
        source: str | None = None,
        status: str = "all",
        page: int = 1,
        page_size: int = 50,
    ) -> tuple[list[TrackDTO], int]:
        """历史列表：只返回在线试听过的曲目，按最近试听时间倒序。"""
        records, total = self._repository.list_tracks(
            query=query, source=source, status=status, page=page, page_size=page_size, played_only=True
        )
        return self.to_dtos(records), total

    def clear_history(self) -> tuple[int, int]:
        """清空试听记录并删除未下载且无下载记录的曲目，返回 (清除试听数, 删除曲目数)。"""
        return self._repository.clear_history()

    def delete_local_file(self, track_id: int) -> None:
        """删除曲目已下载的本地文件与下载记录；不限制当前下载目录，更改目录后旧文件仍可删除。"""
        track = self._repository.get_track(track_id)
        if track is None:
            raise ApiError(404, "TRACK_NOT_FOUND", "曲目不存在")
        records = self._repository.downloads_by_track([track_id]).get(track_id, [])
        done_records = [
            record
            for record in records
            if record.status == DownloadStatus.DONE.value and record.file_path
        ]
        if not done_records:
            raise ApiError(404, "FILE_NOT_FOUND", "该曲目没有已下载的文件")

        for record in done_records:
            resolved = Path(record.file_path or "").resolve()
            try:
                resolved.unlink(missing_ok=True)
            except OSError as error:
                raise ApiError(
                    500, "FILE_DELETE_FAILED", "删除本地文件失败，请检查文件是否被占用"
                ) from error
            self._repository.delete_download(record.id)
