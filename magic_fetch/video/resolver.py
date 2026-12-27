"""B 站视频解析：基于 yt-dlp 只取元数据与音轨候选（不下载、不传 Cookie）。"""

from __future__ import annotations

import asyncio
import re
import time
from abc import ABC, abstractmethod
from typing import Any, Callable
from urllib.parse import parse_qs, urlsplit

from magic_fetch.domain.errors import VideoError, VideoUnavailableError, VideoUrlError
from magic_fetch.video.models import (
    BiliAudioStream,
    BiliVideoInfo,
    BiliVideoStream,
    CollectionRef,
    PlaylistEntry,
    ResolvedPlaylist,
    ResolvedVideo,
    VideoRef,
    VideoTarget,
)
from magic_fetch.video.url import canonical_video_url

ExtractorCallable = Callable[[dict[str, Any], str], dict[str, Any]]

_BV_ID_RE = re.compile(r"^BV[0-9A-Za-z]{10}$")


def _default_extract(options: dict[str, Any], url: str) -> dict[str, Any]:
    # 延迟导入：yt-dlp 导入耗时约 0.8s，只有真正解析视频时才需要，避免拖慢侧车/CLI 启动。
    import yt_dlp

    with yt_dlp.YoutubeDL(options) as downloader:
        return downloader.extract_info(url, download=False)


class VideoResolver(ABC):
    @abstractmethod
    async def resolve(self, ref: VideoRef) -> ResolvedVideo:
        """解析单 P 视频元数据与可导出的音视频候选流。"""

    @abstractmethod
    async def resolve_target(self, target: VideoTarget) -> ResolvedVideo | ResolvedPlaylist:
        """解析输入目标：单条视频、多 P 列表或合集（批量只返回条目链接）。"""


def build_ytdlp_options() -> dict[str, Any]:
    """只做解析的 yt-dlp 选项；不包含任何 Cookie / 账号字段。"""
    return {
        "quiet": True,
        "no_warnings": True,
        "skip_download": True,
        "noplaylist": True,
        "socket_timeout": 10,
        "extract_flat": False,
    }


def build_playlist_options() -> dict[str, Any]:
    """识别多 P / 合集的 yt-dlp 选项：不展开子条目、不传 Cookie / 账号字段。"""
    options = build_ytdlp_options()
    options["noplaylist"] = False
    options["extract_flat"] = "in_playlist"
    return options


def _is_http_url(url: str) -> bool:
    try:
        parts = urlsplit(url)
    except ValueError:
        return False
    return parts.scheme in ("http", "https") and bool(parts.hostname)


def _positive_int(value: Any) -> int | None:
    if value is None or isinstance(value, bool):
        return None
    try:
        number = int(round(float(value)))
    except (TypeError, ValueError):
        return None
    return number if number > 0 else None


class YtDlpVideoResolver(VideoResolver):
    """用 yt-dlp 解析 B 站视频；串行调用并保持最小请求间隔。"""

    min_interval = 0.5

    def __init__(
        self,
        *,
        extractor: ExtractorCallable | None = None,
        min_interval: float | None = None,
    ) -> None:
        self._extractor = extractor or _default_extract
        self._min_interval = self.min_interval if min_interval is None else min_interval
        self._lock = asyncio.Lock()
        self._last_request_at = 0.0

    async def resolve(self, ref: VideoRef) -> ResolvedVideo:
        raw = await self._extract(build_ytdlp_options(), ref.canonical_url)
        return self._parse_info(ref, raw)

    async def resolve_target(self, target: VideoTarget) -> ResolvedVideo | ResolvedPlaylist:
        if isinstance(target, CollectionRef):
            raw = await self._extract(build_playlist_options(), target.canonical_url)
            return self._parse_collection(raw, target)
        if target.page_explicit:
            return await self.resolve(target)
        raw = await self._extract(build_playlist_options(), target.canonical_url)
        entries = raw.get("entries") if isinstance(raw, dict) else None
        if isinstance(entries, list) and len(entries) >= 2:
            return self._parse_parts(target, raw)
        if isinstance(raw, dict) and raw.get("_type") != "playlist":
            return self._parse_info(target, raw)
        return await self.resolve(target)

    async def _extract(self, options: dict[str, Any], url: str) -> Any:
        async with self._lock:
            await self._throttle()
            try:
                return await asyncio.to_thread(self._extractor, options, url)
            except Exception as error:  # yt-dlp 的 DownloadError/ExtractorError 与网络异常统一映射
                raise self._map_error(error) from error

    async def _throttle(self) -> None:
        if self._min_interval <= 0:
            return
        elapsed = time.monotonic() - self._last_request_at
        wait = self._min_interval - elapsed
        if wait > 0:
            await asyncio.sleep(wait)
        self._last_request_at = time.monotonic()

    def _parse_info(self, ref: VideoRef, raw: Any) -> ResolvedVideo:
        entry = self._select_entry(ref, raw)
        extractor_key = str(entry.get("extractor_key") or entry.get("extractor") or "")
        if extractor_key and extractor_key != "BiliBili":
            raise VideoUrlError("仅支持 B 站普通投稿视频")
        info = self._build_info(ref, entry)
        streams = self._audio_streams(entry)
        if not streams:
            raise VideoUnavailableError("未找到可导出的 AAC 音轨")
        return ResolvedVideo(
            info=info,
            audio_streams=streams,
            video_streams=self._video_streams(entry),
        )

    def _parse_parts(self, ref: VideoRef, raw: Any) -> ResolvedPlaylist:
        entries_raw = raw.get("entries") if isinstance(raw, dict) else None
        if not isinstance(entries_raw, list):
            raise VideoUnavailableError("未找到可导出的分 P")
        entries: list[PlaylistEntry] = []
        for index, item in enumerate(entries_raw, start=1):
            if not isinstance(item, dict):
                continue
            page = index
            item_url = item.get("url")
            if isinstance(item_url, str) and "?" in item_url:
                p_values = parse_qs(urlsplit(item_url).query).get("p")
                if p_values and p_values[-1].strip().isdigit() and int(p_values[-1]) > 0:
                    page = int(p_values[-1])
            entries.append(
                PlaylistEntry(
                    bvid=ref.bvid,
                    page=page,
                    url=canonical_video_url(ref.video_id, page),
                )
            )
        if not entries:
            raise VideoUnavailableError("未找到可导出的分 P")
        title = str(raw.get("title") or "").strip() or "未知标题"
        uploader = str(raw.get("uploader") or "").strip()
        cover = raw.get("thumbnail") if isinstance(raw.get("thumbnail"), str) else None
        return ResolvedPlaylist("parts", title, uploader, cover, tuple(entries))

    def _parse_collection(self, raw: Any, ref: CollectionRef) -> ResolvedPlaylist:
        if not isinstance(raw, dict):
            raise VideoUnavailableError("解析失败：未返回合集信息")
        extractor_key = str(raw.get("extractor_key") or raw.get("extractor") or "")
        if extractor_key and extractor_key != "BilibiliCollectionList":
            raise VideoUrlError("仅支持 B 站公开合集链接")
        entries_raw = raw.get("entries") if isinstance(raw.get("entries"), list) else []
        entries: list[PlaylistEntry] = []
        for item in entries_raw:
            if not isinstance(item, dict):
                continue
            bvid: str | None = None
            item_id = str(item.get("id") or "")
            if _BV_ID_RE.fullmatch(item_id):
                bvid = item_id
            else:
                item_url = item.get("url")
                if isinstance(item_url, str):
                    match = re.search(r"/video/(BV[0-9A-Za-z]{10})", item_url)
                    if match:
                        bvid = match.group(1)
            if not bvid:
                continue
            entries.append(PlaylistEntry(bvid=bvid, page=1, url=canonical_video_url(bvid, 1)))
        if not entries:
            raise VideoUnavailableError("未找到可导出的合集条目")
        title = str(raw.get("title") or "").strip() or "未命名合集"
        uploader = str(raw.get("uploader") or "").strip()
        cover = raw.get("thumbnail") if isinstance(raw.get("thumbnail"), str) else None
        return ResolvedPlaylist("collection", title, uploader, cover, tuple(entries))

    def _select_entry(self, ref: VideoRef, raw: Any) -> dict[str, Any]:
        if not isinstance(raw, dict):
            raise VideoUnavailableError("解析失败：未返回视频信息")
        entries = raw.get("entries")
        if entries is None:
            return raw
        available = [item for item in entries if isinstance(item, dict)]
        if not available:
            raise VideoUnavailableError("视频不存在或已失效")
        if len(available) == 1:
            return available[0]
        for item in available:
            if _positive_int(item.get("playlist_index")) == ref.page:
                return item
        for item in available:
            url = item.get("url")
            if isinstance(url, str) and f"p={ref.page}" in url:
                return item
        if 1 <= ref.page <= len(available):
            return available[ref.page - 1]
        raise VideoUnavailableError(f"分 P {ref.page} 不存在")

    def _build_info(self, ref: VideoRef, entry: dict[str, Any]) -> BiliVideoInfo:
        raw_id = str(entry.get("id") or "")
        base_id = raw_id.split("_p", 1)[0]  # 多 P 时 yt-dlp 可能返回 BV1xx_pN
        video_id = base_id if _BV_ID_RE.fullmatch(base_id) else ref.video_id
        source_url = ref.canonical_url
        if video_id != ref.video_id:
            suffix = f"?p={ref.page}" if ref.page > 1 else ""
            source_url = f"https://www.bilibili.com/video/{video_id}{suffix}"
        title = str(entry.get("title") or "").strip() or "未知标题"
        uploader = (
            str(entry.get("uploader") or entry.get("creator") or entry.get("channel") or "").strip()
            or "未知UP主"
        )
        duration = entry.get("duration")
        duration_ms: int | None = None
        if isinstance(duration, (int, float)) and not isinstance(duration, bool) and duration > 0:
            duration_ms = int(round(duration * 1000))
        cover = entry.get("thumbnail")
        if not isinstance(cover, str) or not cover:
            thumbnails = entry.get("thumbnails") or []
            if isinstance(thumbnails, list):
                cover = next(
                    (
                        item.get("url")
                        for item in reversed(thumbnails)
                        if isinstance(item, dict) and isinstance(item.get("url"), str)
                    ),
                    None,
                )
            else:
                cover = None
        return BiliVideoInfo(
            video_id=video_id,
            page=ref.page,
            title=title,
            uploader=uploader,
            duration_ms=duration_ms,
            cover_url=cover,
            source_url=source_url,
        )

    def _audio_streams(self, entry: dict[str, Any]) -> tuple[BiliAudioStream, ...]:
        formats = entry.get("formats")
        if not isinstance(formats, list) or not formats:
            formats = [entry] if entry.get("url") else []
        streams: list[BiliAudioStream] = []
        for item in formats:
            if not isinstance(item, dict):
                continue
            url = item.get("url")
            if not isinstance(url, str) or not _is_http_url(url):
                continue
            if item.get("vcodec") not in (None, "", "none"):
                continue
            acodec = str(item.get("acodec") or "").lower()
            if acodec in ("", "none") or not (acodec.startswith("mp4a") or acodec.startswith("aac")):
                continue
            bitrate = _positive_int(item.get("abr")) or _positive_int(item.get("tbr"))
            headers_raw = item.get("http_headers")
            headers = (
                {str(key): str(value) for key, value in headers_raw.items()}
                if isinstance(headers_raw, dict)
                else {}
            )
            filesize = _positive_int(item.get("filesize")) or _positive_int(
                item.get("filesize_approx")
            )
            streams.append(
                BiliAudioStream(
                    url=url,
                    headers=headers,
                    ext=str(item.get("ext") or "m4a").lower(),
                    codec="aac",
                    bitrate_kbps=bitrate,
                    filesize=filesize,
                )
            )
        streams.sort(key=lambda stream: stream.bitrate_kbps or 0, reverse=True)
        return tuple(streams)

    def _video_streams(self, entry: dict[str, Any]) -> tuple[BiliVideoStream, ...]:
        formats = entry.get("formats")
        if not isinstance(formats, list) or not formats:
            return ()
        streams: list[BiliVideoStream] = []
        for item in formats:
            if not isinstance(item, dict):
                continue
            vcodec = str(item.get("vcodec") or "").lower()
            if not vcodec or vcodec == "none":
                continue
            acodec = str(item.get("acodec") or "").lower()
            if acodec not in ("", "none"):
                continue
            if str(item.get("ext") or "").lower() != "mp4":
                continue
            url = item.get("url")
            if not isinstance(url, str) or not _is_http_url(url):
                continue
            width = _positive_int(item.get("width"))
            height = _positive_int(item.get("height"))
            if not width or not height:
                continue
            if vcodec.startswith("avc1"):
                codec = "avc"
            elif vcodec.startswith(("hev1", "hvc1")):
                codec = "hevc"
            else:
                continue
            raw_fps = item.get("fps")
            fps = (
                float(raw_fps)
                if isinstance(raw_fps, (int, float)) and not isinstance(raw_fps, bool) and raw_fps > 0
                else None
            )
            bitrate = _positive_int(item.get("vbr")) or _positive_int(item.get("tbr"))
            headers_raw = item.get("http_headers")
            headers = (
                {str(key): str(value) for key, value in headers_raw.items()}
                if isinstance(headers_raw, dict)
                else {}
            )
            filesize = _positive_int(item.get("filesize")) or _positive_int(
                item.get("filesize_approx")
            )
            streams.append(
                BiliVideoStream(
                    url=url,
                    headers=headers,
                    ext="mp4",
                    codec=codec,
                    width=width,
                    height=height,
                    fps=fps,
                    bitrate_kbps=bitrate,
                    filesize=filesize,
                )
            )
        # 最高分辨率优先；同分辨率 AVC 优先（兼容性最好）、再按码率降序
        streams.sort(
            key=lambda stream: (
                min(stream.width or 0, stream.height or 0),
                (stream.width or 0) * (stream.height or 0),
                1 if stream.codec == "avc" else 0,
                stream.bitrate_kbps or 0,
            ),
            reverse=True,
        )
        return tuple(streams)

    def _map_error(self, error: Exception) -> VideoError:
        message = str(error) or error.__class__.__name__
        message = re.sub(r"^\s*ERROR:\s*", "", message, flags=re.IGNORECASE)
        lower = message.lower()
        if any(
            token in lower
            for token in (
                "v_voucher",
                "风控",
                "-352",
                "risk",
                "http error 412",
                "status code 412",
                "blocked by server (412)",
                "rate limit",
                "too many requests",
            )
        ):
            return VideoUnavailableError(
                "B 站触发风控校验（当前网络可能被限流或正在使用代理），按合规约束暂不支持解析，请稍后或关闭代理后重试"
            )
        if any(
            token in lower
            for token in (
                "大会员",
                "付费",
                "充电",
                "premium",
                "login",
                "登录",
                "only available",
                "members only",
            )
        ):
            return VideoUnavailableError("该视频需要登录或付费（会员/充电专属），暂不支持")
        if any(
            token in lower
            for token in ("不存在", "已失效", "62002", "404", "not found", "not exist", "deleted", "已删除")
        ):
            return VideoUnavailableError("视频不存在或已失效")
        if any(
            token in lower
            for token in (
                "timed out",
                "timeout",
                "getaddrinfo",
                "connection",
                "network",
                "unable to download",
                "temporary failure",
            )
        ):
            return VideoUnavailableError("解析超时或网络异常，请检查网络后重试")
        snippet = " ".join(message.split())
        if len(snippet) > 120:
            snippet = snippet[:120] + "…"
        return VideoUnavailableError(f"解析失败：{snippet or '未知错误'}")
