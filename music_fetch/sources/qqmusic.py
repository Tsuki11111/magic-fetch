"""QQ 音乐适配器（仅公开可访问的免费内容）。

接口说明（2026-12-20 实测）：
- 搜索：GET https://c.y.qq.com/soso/fcgi-bin/client_search_cp?w=&format=json&p=1&n=
- 播放地址：GET https://u.y.qq.com/cgi-bin/musicu.fcg?data={vkey.GetVkeyServer 请求}
  返回 req_0.data.midurlinfo[0].purl 与 req_0.data.sip；免费曲目（pay.payplay==0）可取得
  purl（m4a，实测 206 audio/mp4）；VIP 曲目 purl 为空。
- 仅 pay.payplay == 0 视为可播/可下，不做任何绕过。
"""

from __future__ import annotations

import json
import re
from datetime import datetime, timedelta, timezone
from typing import Any

from music_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from music_fetch.domain.models import DownloadInfo, StreamInfo, Track
from music_fetch.sources.base import HttpSource

_UNAVAILABLE_REASON = "VIP/付费内容暂不支持试听与下载"
_EXT_PATTERN = re.compile(r"\.([a-zA-Z0-9]{2,5})(?:\?|$)")


class QQMusicSource(HttpSource):
    name = "qqmusic"
    display_name = "QQ 音乐"
    is_public_licensed = False

    SEARCH_URL = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp"
    VKEY_URL = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    GUID = "1000000000"
    _HEADERS = {"Referer": "https://y.qq.com/"}

    async def search(self, keyword: str, limit: int) -> list[Track]:
        payload = await self.get_json(
            self.SEARCH_URL,
            params={"w": keyword, "format": "json", "p": 1, "n": limit},
            headers=self._HEADERS,
        )
        data = payload.get("data") if isinstance(payload, dict) else None
        song = data.get("song") if isinstance(data, dict) else None
        items = song.get("list") if isinstance(song, dict) else None
        if not isinstance(items, list):
            raise SourceParseError("QQ 音乐返回格式异常")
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
        songmid = str(item["songmid"]).strip()
        if not songmid:
            raise ValueError("missing songmid")
        title = str(item.get("songname") or "").strip() or "未知曲目"
        singers = item.get("singer") or []
        artist = "、".join(
            str(singer.get("name"))
            for singer in singers
            if isinstance(singer, dict) and singer.get("name")
        )
        albumname = str(item.get("albumname") or "").strip() or None
        albummid = str(item.get("albummid") or "").strip()
        cover_url = (
            f"https://y.gtimg.cn/music/photo_new/T002R300x300M000{albummid}.jpg"
            if albummid
            else None
        )
        interval = item.get("interval")
        duration_ms = int(interval * 1000) if isinstance(interval, (int, float)) else None
        pay = item.get("pay") or {}
        payplay = pay.get("payplay") if isinstance(pay, dict) else None
        free = payplay == 0
        return Track(
            source=self.name,
            source_track_id=songmid,
            title=title,
            artist=artist,
            album=albumname,
            duration_ms=duration_ms,
            cover_url=cover_url,
            playable=free,
            downloadable=free,
            unavailable_reason=None if free else _UNAVAILABLE_REASON,
            source_url=f"https://y.qq.com/n/ryqq/songDetail/{songmid}",
            extra={"songmid": songmid, "payplay": payplay},
        )

    @staticmethod
    def _extract_ext(filename: Any, purl: str) -> str:
        for value in (str(filename or ""), purl):
            match = _EXT_PATTERN.search(value)
            if match:
                ext = match.group(1).lower()
                if ext in {"m4a", "mp3", "flac", "ogg", "aac"}:
                    return ext
        return "m4a"

    async def _resolve_url(self, track: Track) -> tuple[str, str]:
        songmid = str(track.extra.get("songmid") or track.source_track_id).strip()
        if not songmid:
            raise SourceParseError("QQ 音乐曲目缺少 songmid")
        payload = {
            "req_0": {
                "module": "vkey.GetVkeyServer",
                "method": "CgiGetVkey",
                "param": {
                    "guid": self.GUID,
                    "songmid": [songmid],
                    "songtype": [0],
                    "uin": "0",
                    "loginflag": 1,
                    "platform": "20",
                },
            },
            "comm": {"uin": 0, "format": "json", "ct": 24, "cv": 0},
        }
        data = await self.get_json(
            self.VKEY_URL,
            params={"data": json.dumps(payload, separators=(",", ":"), ensure_ascii=False)},
            headers=self._HEADERS,
        )
        req = data.get("req_0") if isinstance(data, dict) else None
        inner = req.get("data") if isinstance(req, dict) else None
        infos = inner.get("midurlinfo") if isinstance(inner, dict) else None
        sip = inner.get("sip") if isinstance(inner, dict) else None
        info = infos[0] if isinstance(infos, list) and infos and isinstance(infos[0], dict) else {}
        purl = str(info.get("purl") or "").strip()
        if not purl or not isinstance(sip, list) or not sip:
            raise TrackNotPlayableError("QQ 音乐暂未返回可播放地址（可能为 VIP 或版权限制）")
        url = f"{str(sip[0])}{purl}"
        return url, self._extract_ext(info.get("filename"), purl)

    @staticmethod
    def _expiry() -> datetime:
        return datetime.now(timezone.utc) + timedelta(minutes=20)

    async def resolve_stream(self, track: Track) -> StreamInfo:
        if not track.playable:
            raise TrackNotPlayableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        url, ext = await self._resolve_url(track)
        media_type = {"m4a": "audio/mp4", "mp3": "audio/mpeg", "flac": "audio/flac"}.get(ext)
        return StreamInfo(
            url=url, headers=dict(self._HEADERS), expires_at=self._expiry(), media_type=media_type
        )

    async def resolve_download(self, track: Track) -> DownloadInfo:
        if not track.downloadable:
            raise TrackNotDownloadableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        try:
            url, ext = await self._resolve_url(track)
        except TrackNotPlayableError as error:
            raise TrackNotDownloadableError(error.user_message) from error
        return DownloadInfo(url=url, headers=dict(self._HEADERS), file_ext=ext)
