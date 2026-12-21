"""聚合搜索服务：并发查询已启用音源，单源失败隔离，结果入库。"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass, field
from typing import Sequence

from music_fetch.domain.errors import MusicFetchError, SourceTimeoutError
from music_fetch.domain.models import Track
from music_fetch.domain.source import MusicSource
from music_fetch.library.repository import Repository, TrackRecord
from music_fetch.sources.registry import SourceRegistry

logger = logging.getLogger(__name__)


@dataclass(frozen=True)
class SourceFailure:
    source: str
    message: str


@dataclass
class SearchResult:
    records: list[TrackRecord] = field(default_factory=list)
    failures: list[SourceFailure] = field(default_factory=list)


class SearchService:
    def __init__(
        self,
        repository: Repository,
        registry: SourceRegistry,
        *,
        per_source_timeout: float = 8.0,
    ) -> None:
        self._repository = repository
        self._registry = registry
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
                if isinstance(outcome, MusicFetchError):
                    failures.append(SourceFailure(source.name, outcome.user_message))
                else:
                    logger.exception(
                        "音源 %s 搜索出现未预期异常", source.name, exc_info=outcome
                    )
                    failures.append(SourceFailure(source.name, "搜索失败，请稍后重试"))
                continue
            ordered_tracks.extend(outcome)
        records = self._repository.upsert_tracks(ordered_tracks)
        return SearchResult(records=records, failures=failures)
