"""试听流代理：带适配器请求头向上游拉流，支持 Range 与过期直链重解析。"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import AsyncIterator

import httpx

from magic_fetch.domain.errors import MagicFetchError, TrackNotPlayableError
from magic_fetch.domain.models import StreamInfo, Track
from magic_fetch.library.repository import Repository
from magic_fetch.service.errors import ApiError
from magic_fetch.service.pending_tracks import PendingTrackStore
from magic_fetch.sources.base import DEFAULT_USER_AGENT
from magic_fetch.sources.registry import SourceRegistry
from magic_fetch.tls import shared_ssl_context

logger = logging.getLogger(__name__)

_RETRY_STATUSES = {401, 403, 404, 410}


@dataclass
class StreamHandle:
    status_code: int
    headers: dict[str, str]
    body: AsyncIterator[bytes] | None
    close: object  # Callable[[], Awaitable[None]]


class StreamProxy:
    def __init__(
        self,
        repository: Repository,
        registry: SourceRegistry,
        *,
        pending_store: PendingTrackStore | None = None,
        transport: httpx.AsyncBaseTransport | None = None,
        cache_margin_seconds: int = 60,
    ) -> None:
        self._repository = repository
        self._registry = registry
        self._pending = pending_store
        self._cache_margin_seconds = cache_margin_seconds
        self._cache: dict[int, StreamInfo] = {}
        self._client = httpx.AsyncClient(
            follow_redirects=True,
            timeout=httpx.Timeout(30.0, connect=10.0),
            headers={"User-Agent": DEFAULT_USER_AGENT},
            transport=transport,
            verify=shared_ssl_context(),
        )

    async def aclose(self) -> None:
        await self._client.aclose()

    def invalidate(self, track_id: int) -> None:
        self._cache.pop(track_id, None)

    def _is_fresh(self, info: StreamInfo) -> bool:
        if info.expires_at is None:
            return True
        expires_at = info.expires_at
        if expires_at.tzinfo is None:
            expires_at = expires_at.replace(tzinfo=timezone.utc)
        return datetime.now(timezone.utc) + timedelta(seconds=self._cache_margin_seconds) < expires_at

    async def _resolve(
        self,
        track_id: int,
        source_name: str,
        track: Track,
        *,
        force: bool = False,
    ) -> StreamInfo:
        if not force:
            cached = self._cache.get(track_id)
            if cached is not None and self._is_fresh(cached):
                return cached
        source = self._registry.get(source_name)
        if source is None:
            raise ApiError(502, "SOURCE_NOT_FOUND", "对应的音源不可用")
        try:
            info = await source.resolve_stream(track)
        except TrackNotPlayableError as error:
            raise ApiError(409, "TRACK_NOT_PLAYABLE", error.user_message) from error
        except MagicFetchError as error:
            raise ApiError(502, "STREAM_UNAVAILABLE", error.user_message) from error
        self._cache[track_id] = info
        return info

    async def open_stream(
        self,
        track_id: int,
        *,
        method: str = "GET",
        range_header: str | None = None,
    ) -> StreamHandle:
        is_head = method.upper() == "HEAD"
        record = self._repository.get_track(track_id)
        pending_track: Track | None = None
        if record is not None:
            source_name = record.source
            track = record.to_track()
            playable = record.playable
            unavailable_reason = record.unavailable_reason
        else:
            # 待定搜索曲目：先只读解析，拉流成功后再按原 ID 落库（HEAD 不落库）。
            pending_track = self._pending.get(track_id) if self._pending is not None else None
            if pending_track is None:
                raise ApiError(404, "TRACK_NOT_FOUND", "曲目不存在")
            source_name = pending_track.source
            track = pending_track
            playable = pending_track.playable
            unavailable_reason = pending_track.unavailable_reason
        if not playable:
            raise ApiError(409, "TRACK_NOT_PLAYABLE", unavailable_reason or "该曲目暂不可播放")

        stream_info = await self._resolve(track_id, source_name, track)
        response: httpx.Response | None = None
        for attempt in range(2):
            upstream_headers = dict(stream_info.headers)
            upstream_headers.setdefault("Accept-Encoding", "identity")
            if range_header:
                upstream_headers["Range"] = range_header
            request = self._client.build_request("GET", stream_info.url, headers=upstream_headers)
            try:
                response = await self._client.send(request, stream=True)
            except httpx.TimeoutException as error:
                raise ApiError(504, "STREAM_TIMEOUT", "试听连接超时，请重试") from error
            except httpx.HTTPError as error:
                raise ApiError(502, "STREAM_UNAVAILABLE", "试听地址暂时不可用") from error

            if response.status_code in _RETRY_STATUSES and attempt == 0:
                await response.aclose()
                response = None
                self.invalidate(track_id)
                stream_info = await self._resolve(track_id, source_name, track, force=True)
                continue
            if response.status_code >= 400:
                status = response.status_code
                await response.aclose()
                response = None
                raise ApiError(502, "STREAM_UNAVAILABLE", f"试听地址不可用（上游 HTTP {status}）")
            break

        if response is None:
            raise ApiError(502, "STREAM_UNAVAILABLE", "试听地址暂时不可用")

        headers = {
            "Cache-Control": "no-store",
            "Accept-Ranges": response.headers.get("accept-ranges", "bytes"),
        }
        for name in ("content-type", "content-length", "content-range"):
            if name in response.headers:
                headers[name.title()] = response.headers[name]

        if is_head:
            await response.aclose()
            return StreamHandle(status_code=response.status_code, headers=headers, body=None, close=_noop)

        # 在线试听成功开始：待定曲目按原 ID 落库，并记录/更新最近试听时间。
        if pending_track is not None and self._pending is not None:
            self._pending.persist(track_id, self._repository)
        self._repository.mark_track_played(track_id)

        async def body() -> AsyncIterator[bytes]:
            try:
                async for chunk in response.aiter_raw():
                    yield chunk
            finally:
                await response.aclose()

        return StreamHandle(
            status_code=response.status_code, headers=headers, body=body(), close=response.aclose
        )


async def _noop() -> None:
    return None
