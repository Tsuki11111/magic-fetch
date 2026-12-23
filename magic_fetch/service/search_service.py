"""聚合搜索服务：并发查询已启用音源，单源失败隔离；结果只放内存待定会话，不落库。"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass, field
from typing import Sequence

from magic_fetch.domain.errors import MagicFetchError, SourceTimeoutError
from magic_fetch.domain.models import Track
from magic_fetch.domain.source import MusicSource
from magic_fetch.library.repository import Repository, TrackRecord
from magic_fetch.service.pending_tracks import PendingTrackStore
from magic_fetch.sources.registry import SourceRegistry

logger = logging.getLogger(__name__)


@dataclass(frozen=True)
class SourceFailure:
    source: str
    message: str


@dataclass(frozen=True)
class SearchTrack:
    """搜索结果条目：record 非空表示库中已有曲目，否则为待定会话曲目（使用临时 id）。"""

    id: int
    track: Track
    record: TrackRecord | None = None


@dataclass
class SearchResult:
    items: list[SearchTrack] = field(default_factory=list)
    failures: list[SourceFailure] = field(default_factory=list)


class SearchService:
    def __init__(
        self,
        repository: Repository,
        registry: SourceRegistry,
        *,
        pending_store: PendingTrackStore | None = None,
        per_source_timeout: float = 8.0,
    ) -> None:
        self._repository = repository
        self._registry = registry
        self._pending = (
            pending_store if pending_store is not None else PendingTrackStore.for_repository(repository)
        )
        self._per_source_timeout = per_source_timeout

    def _enabled_sources(self, source_filter: Sequence[str] | None) -> list[MusicSource]:
        configs = self._repository.get_source_configs()
        selected: list[MusicSource] = []
        for source in self._registry.all():
            if source_filter is not None and source.name not in source_filter:
                continue
            if not configs.get(source.name, True):
                continue
            selected.append(source)
        return selected

    async def _search_one(self, source: MusicSource, keyword: str, limit: int) -> list[Track]:
        try:
            return await asyncio.wait_for(
                source.search(keyword, limit), timeout=self._per_source_timeout
            )
        except (asyncio.TimeoutError, TimeoutError) as error:
            raise SourceTimeoutError(f"{source.display_name} 搜索超时") from error

    async def search(
        self,
        keyword: str,
        limit: int = 20,
        sources: Sequence[str] | None = None,
    ) -> SearchResult:
        # 新一轮搜索开始时丢弃上一轮未持久化的待定曲目。
        self._pending.begin_session()
        selected = self._enabled_sources(sources)
        if not selected:
            return SearchResult()
        outcomes = await asyncio.gather(
            *(self._search_one(source, keyword, limit) for source in selected),
            return_exceptions=True,
        )
        ordered_tracks: list[Track] = []
        failures: list[SourceFailure] = []
        for source, outcome in zip(selected, outcomes):
            if isinstance(outcome, BaseException):
                if isinstance(outcome, MagicFetchError):
                    failures.append(SourceFailure(source.name, outcome.user_message))
                else:
                    logger.exception(
                        "音源 %s 搜索出现未预期异常", source.name, exc_info=outcome
                    )
                    failures.append(SourceFailure(source.name, "搜索失败，请稍后重试"))
                continue
            ordered_tracks.extend(outcome)
        items: list[SearchTrack] = []
        for track in ordered_tracks:
            existing = self._repository.get_track_by_key(track.source, track.source_track_id)
            if existing is not None:
                # 库中已有：刷新元数据（保留原 id 与试听记录）
                refreshed = self._repository.upsert_tracks([track])[0]
                items.append(
                    SearchTrack(id=refreshed.id, track=refreshed.to_track(), record=refreshed)
                )
            else:
                temp_id = self._pending.add(track)
                items.append(SearchTrack(id=temp_id, track=track, record=None))
        return SearchResult(items=items, failures=failures)
