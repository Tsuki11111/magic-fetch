"""酷狗音乐适配器（仅搜索元数据）。

现状（2026-12-20 实测 + 社区资料）：
- 搜索：GET https://mobiles.kugou.com/api/v3/search/song?format=json&keyword=&page=1&pagesize=
  可匿名访问；
- 音频地址：wwwapi.kugou.com/yy/index.php?r=play/getdata 等匿名取流路径返回
  err_code 30020，平台要求登录态/设备指纹，社区已确认匿名路径不可用。
- 按合规边界（不绕过登录/签名风控），本适配器只提供搜索结果元数据，
  曲目标记 playable=False、downloadable=False 并给出原因，不尝试获取音源。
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

_UNAVAILABLE_REASON = "酷狗当前需登录后才能播放与下载，仅支持查看搜索结果"


class KugouSource(HttpSource):
    name = "kugou"
    display_name = "酷狗音乐"
    is_public_licensed = False

    SEARCH_URL = "https://mobiles.kugou.com/api/v3/search/song"

    async def search(self, keyword: str, limit: int) -> list[Track]:
        payload = await self.get_json(
            self.SEARCH_URL,
            params={"format": "json", "keyword": keyword, "page": 1, "pagesize": limit},
        )
        data = payload.get("data") if isinstance(payload, dict) else None
        items = data.get("info") if isinstance(data, dict) else None
        if not isinstance(items, list):
            raise SourceParseError("酷狗音乐返回格式异常")
        tracks: list[Track] = []
        for item in items:
            if not isinstance(item, dict):
                continue
            try:
                track = self._to_track(item)
            except (KeyError, TypeError, ValueError):
                continue
            if track is not None:
                tracks.append(track)
        return tracks

    def _to_track(self, item: dict[str, Any]) -> Track | None:
        song_hash = str(item.get("hash") or "").strip()
        if not song_hash:
            return None
        title = str(item.get("songname") or item.get("filename") or "").strip() or "未知曲目"
        artist = str(item.get("singername") or "").strip()
        album = str(item.get("album_name") or "").strip() or None
        duration = item.get("duration")
        duration_ms = int(duration * 1000) if isinstance(duration, (int, float)) else None
        album_id = str(item.get("album_id") or "").strip()
        return Track(
            source=self.name,
            source_track_id=song_hash,
            title=title,
            artist=artist,
            album=album,
            duration_ms=duration_ms,
            cover_url=None,
            playable=False,
            downloadable=False,
            unavailable_reason=_UNAVAILABLE_REASON,
            source_url=f"https://www.kugou.com/song/#hash={song_hash}&album_id={album_id}",
            extra={"hash": song_hash, "album_id": album_id},
        )

    async def resolve_stream(self, track: Track) -> StreamInfo:
        raise TrackNotPlayableError(track.unavailable_reason or _UNAVAILABLE_REASON)

    async def resolve_download(self, track: Track) -> DownloadInfo:
        raise TrackNotDownloadableError(track.unavailable_reason or _UNAVAILABLE_REASON)
