"""酷我音乐适配器（仅公开可访问的免费内容）。

接口说明（2026-12-20 实测）：
- 搜索：GET http://search.kuwo.cn/r.s?all=&ft=music&itemset=web_2013&client=kt&pn=0&rn=&rformat=json&encoding=utf8
  返回单引号包裹的类 JSON 文本，用 ast.literal_eval 安全解析；
- 音频：GET http://antiserver.kuwo.cn/anti.s?type=convert_url&format=mp3&response=url&rid=MUSIC_{rid}
  返回 mp3 地址（实测 206 audio/mpeg）；
- PAY == "0" 视为免费可播可下，其余标记 VIP/付费不可用，不做任何绕过。
"""

from __future__ import annotations

import ast
import html
from typing import Any

from magic_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import DownloadInfo, StreamInfo, Track
from magic_fetch.sources.base import HttpSource

_UNAVAILABLE_REASON = "VIP/付费内容暂不支持试听与下载"


def _clean_text(value: Any) -> str:
    text = str(value or "").replace("\\u0026", "&")
    return html.unescape(text).replace("\xa0", " ").strip()


class KuwoSource(HttpSource):
    name = "kuwo"
    display_name = "酷我音乐"
    is_public_licensed = False

    SEARCH_URL = "http://search.kuwo.cn/r.s"
    ANTI_URL = "http://antiserver.kuwo.cn/anti.s"
    _HEADERS = {"Referer": "https://www.kuwo.cn/"}

    async def search(self, keyword: str, limit: int) -> list[Track]:
        response = await self.request(
            "GET",
            self.SEARCH_URL,
            params={
                "all": keyword,
                "ft": "music",
                "itemset": "web_2013",
                "client": "kt",
                "pn": 0,
                "rn": limit,
                "rformat": "json",
                "encoding": "utf8",
            },
        )
        text = response.text.strip()
        try:
            payload = ast.literal_eval(text)
        except (ValueError, SyntaxError) as error:
            raise SourceParseError("酷我音乐返回格式无法解析") from error
        if not isinstance(payload, dict):
            raise SourceParseError("酷我音乐返回格式异常")
        items = payload.get("abslist") or []
        if not isinstance(items, list):
            raise SourceParseError("酷我音乐返回格式异常")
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
        musicrid = str(item.get("MUSICRID") or "").strip()
        rid = musicrid.split("_", 1)[1] if "_" in musicrid else musicrid
        if not rid:
            return None
        title = _clean_text(item.get("SONGNAME")) or "未知曲目"
        artist = _clean_text(item.get("ARTIST"))
        album = _clean_text(item.get("ALBUM")) or None
        duration_raw = item.get("DURATION")
        try:
            duration_ms = int(float(duration_raw) * 1000) if duration_raw not in (None, "") else None
        except (TypeError, ValueError):
            duration_ms = None
        pay = str(item.get("PAY") or "").strip()
        free = pay == "0"
        cover_short = str(item.get("web_albumpic_short") or "").strip().lstrip("/")
        cover_url = (
            f"https://img4.kuwo.cn/star/albumcover/{cover_short}" if cover_short else None
        )
        return Track(
            source=self.name,
            source_track_id=rid,
            title=title,
            artist=artist,
            album=album,
            duration_ms=duration_ms,
            cover_url=cover_url,
            playable=free,
            downloadable=free,
            unavailable_reason=None if free else _UNAVAILABLE_REASON,
            source_url=f"https://www.kuwo.cn/play_detail/{rid}",
            extra={"rid": rid, "pay": pay},
        )

    async def _resolve_url(self, track: Track) -> str:
        rid = str(track.extra.get("rid") or track.source_track_id).strip()
        if not rid:
            raise SourceParseError("酷我曲目缺少 rid")
        response = await self.request(
            "GET",
            self.ANTI_URL,
            params={
                "type": "convert_url",
                "format": "mp3",
                "response": "url",
                "rid": f"MUSIC_{rid}",
            },
            headers=self._HEADERS,
        )
        url = response.text.strip()
        if not url.startswith("http"):
            raise TrackNotPlayableError("酷我暂未返回可播放地址（可能为 VIP 或版权限制）")
        return url

    async def resolve_stream(self, track: Track) -> StreamInfo:
        if not track.playable:
            raise TrackNotPlayableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        return StreamInfo(
            url=await self._resolve_url(track), headers=dict(self._HEADERS), media_type="audio/mpeg"
        )

    async def resolve_download(self, track: Track) -> DownloadInfo:
        if not track.downloadable:
            raise TrackNotDownloadableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        try:
            url = await self._resolve_url(track)
        except TrackNotPlayableError as error:
            raise TrackNotDownloadableError(error.user_message) from error
        return DownloadInfo(url=url, headers=dict(self._HEADERS), file_ext="mp3")
