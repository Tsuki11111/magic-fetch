"""Audius 公开源适配器。

接口说明（2026-12-20 实测）：
- 搜索：GET https://api.audius.co/v1/tracks/search?query=&limit=&app_name=music-fetch
- 播放：GET https://api.audius.co/v1/tracks/{id}/stream?app_name=music-fetch（302 到 CDN）
- 只有 is_streamable 且未被门控的曲目可播放；只有 is_downloadable 且未门控的曲目可下载。
"""

from __future__ import annotations

from typing import Any

from music_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from music_fetch.domain.models import DownloadInfo, StreamInfo, Track
from music_fetch.sources.base import HttpSource


class AudiusSource(HttpSource):
    name = "audius"
    display_name = "Audius"
    is_public_licensed = True

    API_BASE = "https://api.audius.co/v1"
    APP_NAME = "music-fetch"

    async def search(self, keyword: str, limit: int) -> list[Track]:
        payload = await self.get_json(
            f"{self.API_BASE}/tracks/search",
            params={"query": keyword, "limit": limit, "app_name": self.APP_NAME},
        )
        items = payload.get("data") if isinstance(payload, dict) else None
        if not isinstance(items, list):
            raise SourceParseError("Audius 返回格式异常")
        tracks: list[Track] = []
        for item in items:
            if not isinstance(item, dict):
                continue
            try:
                tracks.append(self._to_track(item))
            except (KeyError, TypeError, ValueError):
                continue
        return tracks

    def _to_track(self, item: dict[str, Any]) -> Track:
        track_id = str(item["id"])
        title = str(item.get("title") or "").strip() or "未知曲目"
        user = item.get("user") or {}
        artist = str(user.get("name") or user.get("handle") or "").strip()
        artwork = item.get("artwork") or {}
        cover_url = (
            artwork.get("480x480")
            or artwork.get("1000x1000")
            or artwork.get("150x150")
        )
        duration = item.get("duration")
        duration_ms = int(duration * 1000) if isinstance(duration, (int, float)) else None
        playable = bool(item.get("is_streamable")) and not bool(item.get("is_stream_gated"))
        downloadable = (
            playable
            and bool(item.get("is_downloadable"))
            and not bool(item.get("is_download_gated"))
        )
        if not playable:
            reason = "该曲目暂不可播放"
        elif not downloadable:
            reason = "作者未开放下载"
        else:
            reason = None
        permalink = item.get("permalink")
        return Track(
            source=self.name,
            source_track_id=track_id,
            title=title,
            artist=artist,
            duration_ms=duration_ms,
            cover_url=cover_url,
            playable=playable,
            downloadable=downloadable,
            unavailable_reason=reason,
            source_url=f"https://audius.co{permalink}" if permalink else None,
            extra={"track_id": track_id},
        )

    def _track_id(self, track: Track) -> str:
        value = track.extra.get("track_id") or track.source_track_id
        track_id = str(value).strip()
        if not track_id:
            raise SourceParseError("Audius 曲目缺少 track_id")
        return track_id

    def _stream_url(self, track_id: str) -> str:
        return f"{self.API_BASE}/tracks/{track_id}/stream?app_name={self.APP_NAME}"

    async def resolve_stream(self, track: Track) -> StreamInfo:
        if not track.playable:
            raise TrackNotPlayableError(track.unavailable_reason or "该曲目暂不可播放")
        return StreamInfo(url=self._stream_url(self._track_id(track)), media_type="audio/mpeg")

    async def resolve_download(self, track: Track) -> DownloadInfo:
        if not track.downloadable:
            raise TrackNotDownloadableError(track.unavailable_reason or "该曲目不支持下载")
        return DownloadInfo(url=self._stream_url(self._track_id(track)), file_ext="mp3")
