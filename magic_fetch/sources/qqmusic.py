"""QQ 音乐适配器（仅公开可访问的免费内容）。

接口说明（2026-12-27 实测）：
- 搜索：GET https://shc.y.qq.com/soso/fcgi-bin/client_search_cp?w=&format=json&p=1&n=
  原 c.y.qq.com 的同名 CGI 已固定返回 HTTP 500 空响应，改用 Web 侧同域名 shc.y.qq.com，
  返回结构与旧接口一致（偶发 500，交给 HttpSource 重试或回退）。
- 搜索回退：POST https://u.y.qq.com 或 https://u6.y.qq.com 的 /cgi-bin/musicu.fcg
  （module=music.search.SearchCgiService，method=DoSearchForQQMusicDesktop），返回
  req.data.body.song.list（字段为 mid/name/album{name,mid}/pay.pay_play，与旧接口不同名）。
  网关按 IP 间歇性风控：req.code=2001，或 code=0 但 is_filter 非 0 的假空结果。
- 播放地址：GET https://u.y.qq.com/cgi-bin/musicu.fcg?data={vkey.GetVkeyServer 请求}
  返回 req_0.data.midurlinfo[0].purl 与 req_0.data.sip；免费曲目（pay.payplay==0）可取得
  purl（m4a，实测 206 audio/mp4）；VIP 曲目 purl 为空。
- 仅 pay.payplay == 0（网关为 pay.pay_play == 0）视为可播/可下，不做任何绕过。
"""

from __future__ import annotations

import json
import re
from datetime import datetime, timedelta, timezone
from functools import partial
from typing import Any

import httpx

from magic_fetch.domain.errors import (
    SourceError,
    SourceParseError,
    SourceRequestError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import DownloadInfo, StreamInfo, Track
from magic_fetch.sources.base import HttpSource

_UNAVAILABLE_REASON = "VIP/付费内容暂不支持试听与下载"
_RATE_LIMITED_REASON = "QQ 音乐搜索被限流，请稍后重试"
_EXT_PATTERN = re.compile(r"\.([a-zA-Z0-9]{2,5})(?:\?|$)")


class QQMusicSource(HttpSource):
    name = "qqmusic"
    display_name = "QQ 音乐"
    is_public_licensed = False

    SEARCH_URL = "https://shc.y.qq.com/soso/fcgi-bin/client_search_cp"
    SEARCH_GATEWAY_URLS = (
        "https://u.y.qq.com/cgi-bin/musicu.fcg",
        "https://u6.y.qq.com/cgi-bin/musicu.fcg",
    )
    VKEY_URL = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    GUID = "1000000000"
    _HEADERS = {"Referer": "https://y.qq.com/"}
    _GATEWAY_MODULE = "music.search.SearchCgiService"
    _GATEWAY_METHOD = "DoSearchForQQMusicDesktop"

    def __init__(
        self,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        super().__init__(transport=transport, client=client)
        self._preferred_search_route: str | None = None

    async def search(self, keyword: str, limit: int) -> list[Track]:
        routes: list[tuple[str, Any]] = [("legacy", self._search_legacy)]
        routes += [(url, partial(self._search_gateway, url)) for url in self.SEARCH_GATEWAY_URLS]
        # 上次成功的路由排最前，避免在已失效或被风控的接口上重复等待
        routes.sort(key=lambda route: route[0] != self._preferred_search_route)
        last_error: SourceError | None = None
        for route_name, route in routes:
            try:
                tracks = await route(keyword, limit)
            except SourceError as error:
                last_error = error
                continue
            self._preferred_search_route = route_name
            return tracks
        raise last_error or SourceParseError("QQ 音乐搜索失败")

    async def _search_legacy(self, keyword: str, limit: int) -> list[Track]:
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
        return self._tracks_from_items(items, self._to_track)

    async def _search_gateway(self, url: str, keyword: str, limit: int) -> list[Track]:
        body = {
            "comm": {"ct": 19, "cv": 1859, "uin": "0"},
            "req": {
                "module": self._GATEWAY_MODULE,
                "method": self._GATEWAY_METHOD,
                "param": {
                    "grp": 1,
                    "num_per_page": limit,
                    "page_num": 1,
                    "query": keyword,
                    "search_type": 0,
                },
            },
        }
        response = await self.request("POST", url, json_body=body, headers=self._HEADERS)
        try:
            payload = response.json()
        except ValueError as error:
            raise SourceParseError("音源返回的数据格式无法解析") from error
        req = payload.get("req") if isinstance(payload, dict) else None
        if not isinstance(req, dict):
            raise SourceParseError("QQ 音乐返回格式异常")
        code = req.get("code")
        if code == 2001:
            raise SourceRequestError(_RATE_LIMITED_REASON)
        if code != 0:
            raise SourceRequestError(f"QQ 音乐搜索失败（code {code}）")
        data = req.get("data") if isinstance(req.get("data"), dict) else {}
        song = (data.get("body") or {}).get("song") if isinstance(data.get("body"), dict) else None
        items = song.get("list") if isinstance(song, dict) else None
        meta = data.get("meta") if isinstance(data.get("meta"), dict) else {}
        if not isinstance(items, list):
            raise SourceParseError("QQ 音乐返回格式异常")
        if not items and meta.get("is_filter") not in (0, None):
            raise SourceRequestError(_RATE_LIMITED_REASON)
        return self._tracks_from_items(items, self._gateway_to_track)

    def _tracks_from_items(self, items: list[Any], convert: Any) -> list[Track]:
        tracks: list[Track] = []
        for item in items:
            if not isinstance(item, dict):
                continue
            try:
                tracks.append(convert(item))
            except (KeyError, TypeError, ValueError):
                continue
        return tracks

    def _to_track(self, item: dict[str, Any]) -> Track:
        songmid = str(item.get("songmid") or "").strip()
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

    def _gateway_to_track(self, item: dict[str, Any]) -> Track:
        album = item.get("album") if isinstance(item.get("album"), dict) else {}
        pay = item.get("pay") if isinstance(item.get("pay"), dict) else {}
        # 网关字段名与旧接口不同，先规范成旧接口形状再复用 _to_track（同一处免费判定）
        return self._to_track(
            {
                "songmid": item.get("mid"),
                "songname": item.get("name") or item.get("title"),
                "singer": item.get("singer"),
                "albumname": album.get("name"),
                "albummid": album.get("mid"),
                "interval": item.get("interval"),
                "pay": {"payplay": pay.get("pay_play")},
            }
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
