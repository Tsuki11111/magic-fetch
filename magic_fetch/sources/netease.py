"""网易云音乐适配器（仅公开可访问的免费内容）。

接口说明（2026-12-20 实测）：
- 搜索：GET https://music.163.com/api/search/get/web?s=&type=1&limit=&offset=0
- 音频：GET https://music.163.com/song/media/outer/url?id={id}.mp3（302 到 CDN）
- fee 字段：0=免费，8=非会员免费低音质，1=VIP，4=付费专辑；
  实测 fee 为 0 或 8 时 outer/url 返回 audio/mpeg，fee 为 1 时跳转到 404。
  因此仅 fee ∈ {0, 8} 视为可播/可下，其余标记 VIP/付费不可用，不做任何绕过。
"""

from __future__ import annotations

from typing import Any

from magic_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import DownloadInfo, StreamInfo, Track
from magic_fetch.sources.base import HttpSource

_FREE_FEES = {0, 8}
_UNAVAILABLE_REASON = "VIP/付费内容暂不支持试听与下载"


class NeteaseSource(HttpSource):
    name = "netease"
    display_name = "网易云音乐"
    is_public_licensed = False

    SEARCH_URL = "https://music.163.com/api/search/get/web"
    OUTER_URL = "https://music.163.com/song/media/outer/url"
    _HEADERS = {"Referer": "https://music.163.com/"}

    async def search(self, keyword: str, limit: int) -> list[Track]:
        payload = await self.get_json(
            self.SEARCH_URL,
            params={"s": keyword, "type": 1, "limit": limit, "offset": 0},
            headers=self._HEADERS,
        )
        result = payload.get("result") if isinstance(payload, dict) else None
        songs = result.get("songs") if isinstance(result, dict) else None
        if not isinstance(songs, list):
            raise SourceParseError("网易云音乐返回格式异常")
        tracks: list[Track] = []
        for song in songs:
            if not isinstance(song, dict):
                continue
            try:
                tracks.append(self._to_track(song))
            except (KeyError, TypeError, ValueError):
                continue
        return tracks

    def _to_track(self, song: dict[str, Any]) -> Track:
        song_id = str(song["id"])
        title = str(song.get("name") or "").strip() or "未知曲目"
        artists = song.get("artists") or []
        artist = "、".join(
            str(item.get("name"))
            for item in artists
            if isinstance(item, dict) and item.get("name")
        )
        album_obj = song.get("album")
        album = album_obj.get("name") if isinstance(album_obj, dict) else None
        duration = song.get("duration")
        duration_ms = int(duration) if isinstance(duration, (int, float)) else None
        fee = song.get("fee")
        free = fee in _FREE_FEES
        return Track(
            source=self.name,
            source_track_id=song_id,
            title=title,
            artist=artist,
            album=album,
            duration_ms=duration_ms,
            cover_url=None,
            playable=free,
            downloadable=free,
            unavailable_reason=None if free else _UNAVAILABLE_REASON,
            source_url=f"https://music.163.com/song?id={song_id}",
            extra={"song_id": song_id, "fee": fee},
        )

    def _outer_url(self, track: Track) -> str:
        song_id = str(track.extra.get("song_id") or track.source_track_id).strip()
        if not song_id:
            raise SourceParseError("网易云曲目缺少 song_id")
        return f"{self.OUTER_URL}?id={song_id}.mp3"

    async def resolve_stream(self, track: Track) -> StreamInfo:
        if not track.playable:
            raise TrackNotPlayableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        return StreamInfo(
            url=self._outer_url(track), headers=dict(self._HEADERS), media_type="audio/mpeg"
        )

    async def resolve_download(self, track: Track) -> DownloadInfo:
        if not track.downloadable:
            raise TrackNotDownloadableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        return DownloadInfo(
            url=self._outer_url(track), headers=dict(self._HEADERS), file_ext="mp3"
        )
