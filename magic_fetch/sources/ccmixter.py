"""ccMixter 公开源适配器（CC 授权混音曲库）。

接口说明（2026-12-20 实测）：
- 搜索：GET https://ccmixter.org/api/query?f=json&limit=&search=
- 返回列表元素的 files[] 中带 download_url、file_nicname（格式）等字段；
- 同时保留 license_name / license_url，便于展示授权信息。
"""

from __future__ import annotations

from typing import Any

from magic_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import DownloadInfo, StreamInfo, Track
from magic_fetch.sources.base import DEFAULT_USER_AGENT, HttpSource

_AUDIO_EXTS = {"mp3", "flac", "ogg", "wav", "m4a"}
_MEDIA_TYPES = {
    "mp3": "audio/mpeg",
    "flac": "audio/flac",
    "ogg": "audio/ogg",
    "wav": "audio/wav",
    "m4a": "audio/mp4",
}
# 实测：ccMixter 内容直链校验浏览器 UA 与 Referer，缺少时返回 403
_MEDIA_HEADERS = {"Referer": "https://ccmixter.org/", "User-Agent": DEFAULT_USER_AGENT}


class CcMixterSource(HttpSource):
    name = "ccmixter"
    display_name = "ccMixter"
    is_public_licensed = True

    API_URL = "https://ccmixter.org/api/query"

    async def search(self, keyword: str, limit: int) -> list[Track]:
        payload = await self.get_json(
            self.API_URL, params={"f": "json", "limit": limit, "search": keyword}
        )
        if not isinstance(payload, list):
            raise SourceParseError("ccMixter 返回格式异常")
        tracks: list[Track] = []
        for item in payload:
            if not isinstance(item, dict):
                continue
            track = self._to_track(item)
            if track is not None:
                tracks.append(track)
        return tracks

    def _pick_audio_file(self, files: Any) -> dict[str, Any] | None:
        if not isinstance(files, list):
            return None
        for file in files:
            if not isinstance(file, dict):
                continue
            url = file.get("download_url")
            if not url:
                continue
            ext = str(file.get("file_nicname") or "").lower()
            file_name = str(file.get("file_name") or "").lower()
            format_info = str(file.get("file_format_info") or "")
            if (
                ext in _AUDIO_EXTS
                or file_name.endswith(tuple(f".{item}" for item in _AUDIO_EXTS))
                or "audio" in format_info
            ):
                return file
        return None

    def _to_track(self, item: dict[str, Any]) -> Track | None:
        upload_id = item.get("upload_id")
        if upload_id is None:
            return None
        audio_file = self._pick_audio_file(item.get("files"))
        playable = audio_file is not None
        license_name = str(item.get("license_name") or "").strip()
        license_url = str(item.get("license_url") or "").strip()
        license_text = None
        if license_name and license_url:
            license_text = f"{license_name} ({license_url})"
        elif license_name:
            license_text = license_name
        extra: dict[str, Any] = {}
        if audio_file is not None:
            ext = str(audio_file.get("file_nicname") or "mp3").lower()
            if ext not in _AUDIO_EXTS:
                ext = "mp3"
            extra = {"file_url": str(audio_file["download_url"]), "file_ext": ext}
        return Track(
            source=self.name,
            source_track_id=str(upload_id),
            title=str(item.get("upload_name") or "").strip() or "未知曲目",
            artist=str(item.get("user_name") or "").strip(),
            playable=playable,
            downloadable=playable,
            unavailable_reason=None if playable else "没有可播放的音频文件",
            license=license_text,
            source_url=item.get("file_page_url"),
            extra=extra,
        )

    def _require_file_url(self, track: Track) -> tuple[str, str]:
        url = str(track.extra.get("file_url") or "").strip()
        if not url:
            raise SourceParseError("ccMixter 曲目缺少音频文件地址")
        ext = str(track.extra.get("file_ext") or "mp3").lower()
        if ext not in _AUDIO_EXTS:
            ext = "mp3"
        return url, ext

    async def resolve_stream(self, track: Track) -> StreamInfo:
        if not track.playable:
            raise TrackNotPlayableError(track.unavailable_reason or "该曲目暂不可播放")
        url, ext = self._require_file_url(track)
        return StreamInfo(
            url=url, headers=dict(_MEDIA_HEADERS), media_type=_MEDIA_TYPES.get(ext)
        )

    async def resolve_download(self, track: Track) -> DownloadInfo:
        if not track.downloadable:
            raise TrackNotDownloadableError(track.unavailable_reason or "该曲目不支持下载")
        url, ext = self._require_file_url(track)
        return DownloadInfo(
            url=url, headers=dict(_MEDIA_HEADERS), file_ext=ext, license=track.license
        )
