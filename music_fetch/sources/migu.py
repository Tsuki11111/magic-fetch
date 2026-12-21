"""咪咕音乐适配器（仅公开可访问的免费内容）。

接口说明（2026-12-20 实测）：
- 搜索：GET https://pd.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do
  参数 ua=Android_migu&version=5.0.1&text=&pageNo=1&pageSize=&searchSwitch={"song":1}，
  请求头 User-Agent: okhttp/3.4.1、channel: 0146951；
- 音频：GET https://app.pd.nf.migu.cn/MIGUM2.0/v1.0/content/sub/listenSong.do
  免费曲目（vipType 为空/0）返回 302 到 CDN 音频地址（实测 206 audio/mpeg）；
  VIP 曲目返回 200 JSON “暂不提供试听地址”。
- 仅 vipType 为空/0 视为可播可下，其余标记 VIP/付费不可用，不做任何绕过。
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

_UNAVAILABLE_REASON = "VIP/付费内容暂不支持试听与下载"
_FREE_VIP_TYPES = {"", "0", "false", "False", "None"}


class MiguSource(HttpSource):
    name = "migu"
    display_name = "咪咕音乐"
    is_public_licensed = False

    SEARCH_URL = "https://pd.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do"
    LISTEN_URL = "https://app.pd.nf.migu.cn/MIGUM2.0/v1.0/content/sub/listenSong.do"
    _HEADERS = {"User-Agent": "okhttp/3.4.1", "channel": "0146951"}

    async def search(self, keyword: str, limit: int) -> list[Track]:
        payload = await self.get_json(
            self.SEARCH_URL,
            params={
                "ua": "Android_migu",
                "version": "5.0.1",
                "text": keyword,
                "pageNo": 1,
                "pageSize": min(limit, 30),
                "searchSwitch": '{"song":1}',
            },
            headers=self._HEADERS,
        )
        data = payload.get("songResultData") if isinstance(payload, dict) else None
        items = data.get("result") if isinstance(data, dict) else None
        if not isinstance(items, list):
            raise SourceParseError("咪咕音乐返回格式异常")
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
        # 实测咪咕会忽略 pageSize 固定返回一页（约 20 条），这里按契约截断
        return tracks[:limit]

    @staticmethod
    def _pick_cover(item: dict[str, Any]) -> str | None:
        images = item.get("imgItems") or item.get("albumImgs") or []
        if not isinstance(images, list):
            return None
        for size in ("03", "3", "02", "2", "01", "1"):
            for image in images:
                if (
                    isinstance(image, dict)
                    and str(image.get("imgSizeType", "")) == size
                    and image.get("img")
                ):
                    return str(image["img"])
        for image in images:
            if isinstance(image, dict) and image.get("img"):
                return str(image["img"])
        return None

    @staticmethod
    def _join_names(items: Any) -> str:
        if not isinstance(items, list):
            return ""
        return "、".join(
            str(item.get("name"))
            for item in items
            if isinstance(item, dict) and item.get("name")
        )

    def _to_track(self, item: dict[str, Any]) -> Track | None:
        content_id = str(item.get("contentId") or item.get("id") or "").strip()
        if not content_id:
            return None
        title = str(item.get("name") or "").strip() or "未知曲目"
        albums = item.get("albums") or []
        album = (
            str(albums[0].get("name"))
            if isinstance(albums, list) and albums and isinstance(albums[0], dict) and albums[0].get("name")
            else None
        )
        vip_type = str(item.get("vipType") or "").strip()
        free = vip_type in _FREE_VIP_TYPES
        return Track(
            source=self.name,
            source_track_id=content_id,
            title=title,
            artist=self._join_names(item.get("singers")),
            album=album,
            duration_ms=None,
            cover_url=self._pick_cover(item),
            playable=free,
            downloadable=free,
            unavailable_reason=None if free else _UNAVAILABLE_REASON,
            license=None,
            source_url=f"https://music.migu.cn/v3/music/song/{content_id}",
            extra={
                "content_id": content_id,
                "copyright_id": str(item.get("copyrightId") or ""),
                "resource_type": str(item.get("resourceType") or "2"),
            },
        )

    async def _resolve_url(self, track: Track) -> str:
        content_id = str(track.extra.get("content_id") or track.source_track_id).strip()
        if not content_id:
            raise SourceParseError("咪咕曲目缺少 content_id")
        response = await self.request(
            "GET",
            self.LISTEN_URL,
            params={
                "channel": "0146951",
                "copyrightId": str(track.extra.get("copyright_id") or ""),
                "contentId": content_id,
                "toneFlag": "LQ",
                "resourceType": str(track.extra.get("resource_type") or "2"),
                "netType": "00",
            },
            headers=self._HEADERS,
            follow_redirects=False,
        )
        location = response.headers.get("location")
        if response.status_code in (301, 302, 303, 307, 308) and location:
            return location
        raise TrackNotPlayableError("咪咕暂未提供该曲目的免费试听地址（可能为 VIP 内容）")

    async def resolve_stream(self, track: Track) -> StreamInfo:
        if not track.playable:
            raise TrackNotPlayableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        return StreamInfo(url=await self._resolve_url(track), media_type="audio/mpeg")

    async def resolve_download(self, track: Track) -> DownloadInfo:
        if not track.downloadable:
            raise TrackNotDownloadableError(track.unavailable_reason or _UNAVAILABLE_REASON)
        try:
            url = await self._resolve_url(track)
        except TrackNotPlayableError as error:
            raise TrackNotDownloadableError(error.user_message) from error
        return DownloadInfo(url=url, file_ext="mp3")
