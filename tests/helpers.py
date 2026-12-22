"""测试共用的假音源：不发真实网络请求，行为可控。"""

from __future__ import annotations

import asyncio

from magic_fetch.domain.errors import TrackNotDownloadableError, TrackNotPlayableError
from magic_fetch.domain.models import DownloadInfo, StreamInfo, Track
from magic_fetch.domain.source import MusicSource


class FakeSource(MusicSource):
    def __init__(
        self,
        name: str = "fake",
        display_name: str = "Fake",
        *,
        is_public_licensed: bool = False,
        tracks: list[Track] | None = None,
        error: Exception | None = None,
        stream_url: str = "https://example.com/audio.mp3",
        download_url: str | None = None,
        download_ext: str = "mp3",
        delay: float = 0.0,
    ) -> None:
        self.name = name
        self.display_name = display_name
        self.is_public_licensed = is_public_licensed
        self._tracks = list(tracks or [])
        self._error = error
        self._stream_url = stream_url
        self._download_url = download_url
        self._download_ext = download_ext
        self._delay = delay
        self.search_calls: list[tuple[str, int]] = []
        self.closed = False

    async def search(self, keyword: str, limit: int) -> list[Track]:
        self.search_calls.append((keyword, limit))
        if self._delay:
            await asyncio.sleep(self._delay)
        if self._error is not None:
            raise self._error
        return list(self._tracks)[:limit]

    async def resolve_stream(self, track: Track) -> StreamInfo:
        if not track.playable:
            raise TrackNotPlayableError(track.unavailable_reason or "该曲目暂不可播放")
        return StreamInfo(url=self._stream_url, media_type="audio/mpeg")

    async def resolve_download(self, track: Track) -> DownloadInfo:
        if not track.downloadable:
            raise TrackNotDownloadableError(track.unavailable_reason or "该曲目不支持下载")
        return DownloadInfo(url=self._download_url or self._stream_url, file_ext=self._download_ext)

    async def aclose(self) -> None:
        self.closed = True


def make_track(source: str = "fake", track_id: str = "1", **overrides) -> Track:
    fields = {
        "source": source,
        "source_track_id": track_id,
        "title": "晴天",
        "artist": "周杰伦",
        "playable": True,
        "downloadable": True,
        "extra": {"key": track_id},
    }
    fields.update(overrides)
    return Track(**fields)
