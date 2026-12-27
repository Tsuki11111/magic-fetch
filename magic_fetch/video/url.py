"""B 站视频链接规范化：BV/av/完整链接/b23.tv 短链，域名与类型白名单校验。"""

from __future__ import annotations

import re
from dataclasses import replace
from urllib.parse import parse_qs, urljoin, urlsplit

import httpx

from magic_fetch.domain.errors import VideoUrlError
from magic_fetch.sources.base import DEFAULT_USER_AGENT
from magic_fetch.tls import shared_ssl_context
from magic_fetch.video.models import CollectionRef, VideoRef, VideoTarget

_BV_RE = re.compile(r"^BV[0-9A-Za-z]{10}$")
_AV_RE = re.compile(r"^av(\d+)$", re.IGNORECASE)
_VIDEO_PATH_RE = re.compile(r"^/video/(?:(BV[0-9A-Za-z]{10})|([aA][vV]\d+))/?$")
_UNSUPPORTED_PREFIXES = (
    ("/bangumi/", "暂不支持番剧/影视类内容，仅支持 B 站普通投稿视频"),
    ("/cheese/", "暂不支持课程类内容，仅支持 B 站普通投稿视频"),
    ("/live/", "暂不支持直播链接，仅支持 B 站普通投稿视频"),
)


def _is_bilibili_host(host: str) -> bool:
    return host == "bilibili.com" or host.endswith(".bilibili.com")


def _is_short_host(host: str) -> bool:
    return host == "b23.tv" or host.endswith(".b23.tv")


def canonical_video_url(video_id: str, page: int) -> str:
    url = f"https://www.bilibili.com/video/{video_id}"
    return f"{url}?p={page}" if page > 1 else url


def canonical_collection_url(mid: str, sid: str) -> str:
    return f"https://space.bilibili.com/{mid}/lists/{sid}?type=season"


_COLLECTION_DETAIL_RE = re.compile(r"^/(\d+)/channel/collectiondetail/?$")
_LISTS_RE = re.compile(r"^/(\d+)/lists/(\d+)/?$")


def parse_video_page(raw: str) -> VideoRef:
    """解析 BV 号、av 号或 bilibili.com 视频链接（不处理 b23.tv 短链）。"""
    text = (raw or "").strip()
    if not text:
        raise VideoUrlError("请输入 B 站视频链接、BV 号或 av 号")
    if _BV_RE.fullmatch(text):
        return VideoRef(text, 1, canonical_video_url(text, 1), text)
    av_match = _AV_RE.fullmatch(text)
    if av_match:
        video_id = f"av{av_match.group(1)}"
        return VideoRef(video_id, 1, canonical_video_url(video_id, 1), text)

    candidate = text if "://" in text else "https://" + text
    parts = urlsplit(candidate)
    if parts.scheme not in ("http", "https"):
        raise VideoUrlError("仅支持 http/https 的 B 站视频链接")
    host = (parts.hostname or "").lower()
    if not _is_bilibili_host(host):
        raise VideoUrlError("仅支持 B 站视频链接（bilibili.com / b23.tv）")
    path = parts.path or ""
    for prefix, message in _UNSUPPORTED_PREFIXES:
        if path.startswith(prefix):
            raise VideoUrlError(message)
    match = _VIDEO_PATH_RE.match(path)
    if not match:
        raise VideoUrlError("仅支持 B 站普通投稿视频链接（形如 /video/BV… 或 /video/av…）")
    if match.group(1):
        video_id = match.group(1)
    else:
        digits = re.sub(r"\D", "", match.group(2) or "")
        if not digits:
            raise VideoUrlError("av 号格式不正确")
        video_id = f"av{digits}"

    page = 1
    page_explicit = False
    p_values = parse_qs(parts.query).get("p")
    if p_values:
        raw_page = p_values[0].strip()
        if raw_page:
            if not raw_page.isdigit():
                raise VideoUrlError("分 P 参数 p 必须是正整数")
            page = int(raw_page)
            if page < 1:
                raise VideoUrlError("分 P 参数 p 必须是正整数")
            page_explicit = True
    return VideoRef(video_id, page, canonical_video_url(video_id, page), text, page_explicit)


def _parse_space_collection(parts, original: str) -> CollectionRef:
    host = (parts.hostname or "").lower()
    if host != "space.bilibili.com":
        raise VideoUrlError("仅支持 B 站视频链接（bilibili.com / b23.tv）或合集链接")
    path = parts.path or ""
    if "/channel/seriesdetail" in path:
        raise VideoUrlError("暂不支持 UP 主系列，仅支持合集链接")
    if "/favlist" in path or "/medialist" in path:
        raise VideoUrlError("暂不支持收藏夹，仅支持合集链接")
    if "/upload" in path or re.fullmatch(r"/\d+/?", path):
        raise VideoUrlError("暂不支持 UP 主空间批量，仅支持单个视频、多 P 投稿与合集")
    query = parse_qs(parts.query)
    detail = _COLLECTION_DETAIL_RE.match(path)
    if detail:
        mid = detail.group(1)
        sid_values = query.get("sid")
        sid = (sid_values[0].strip() if sid_values else "")
        if not sid.isdigit():
            raise VideoUrlError("合集链接格式不正确，缺少合集编号 sid")
        return CollectionRef(mid, sid, canonical_collection_url(mid, sid), original)
    lists = _LISTS_RE.match(path)
    if lists:
        mid, sid = lists.group(1), lists.group(2)
        list_type = (query.get("type") or [""])[0].strip().lower()
        if list_type and list_type != "season":
            raise VideoUrlError("暂不支持 UP 主系列，仅支持合集链接")
        return CollectionRef(mid, sid, canonical_collection_url(mid, sid), original)
    raise VideoUrlError("仅支持 B 站普通投稿视频链接或合集链接")


def parse_target(raw: str) -> VideoTarget:
    """解析 BV/av/视频链接或合集链接（不处理 b23.tv 短链）。"""
    text = (raw or "").strip()
    if not text:
        raise VideoUrlError("请输入 B 站视频链接、BV 号或 av 号")
    if _BV_RE.fullmatch(text) or _AV_RE.fullmatch(text):
        return parse_video_page(text)
    candidate = text if "://" in text else "https://" + text
    parts = urlsplit(candidate)
    if parts.scheme not in ("http", "https"):
        raise VideoUrlError("仅支持 http/https 的 B 站视频链接")
    if (parts.hostname or "").lower() == "space.bilibili.com":
        return _parse_space_collection(parts, text)
    return parse_video_page(text)


class VideoUrlNormalizer:
    """规范化用户输入：BV/av/视频链接直接解析，b23.tv 短链跟随跳转后再解析。"""

    max_redirects = 5

    def __init__(
        self,
        *,
        client: httpx.AsyncClient | None = None,
        transport: httpx.AsyncBaseTransport | None = None,
    ) -> None:
        self._owns_client = client is None
        self._client = client or httpx.AsyncClient(
            timeout=httpx.Timeout(10.0, connect=5.0),
            follow_redirects=False,
            headers={"User-Agent": DEFAULT_USER_AGENT},
            transport=transport,
            verify=shared_ssl_context(),
        )

    async def aclose(self) -> None:
        if self._owns_client:
            await self._client.aclose()

    async def normalize(self, raw: str) -> VideoTarget:
        text = (raw or "").strip()
        if not text:
            raise VideoUrlError("请输入 B 站视频链接、BV 号或 av 号")
        if _BV_RE.fullmatch(text) or _AV_RE.fullmatch(text):
            return parse_video_page(text)
        candidate = text if "://" in text else "https://" + text
        host = (urlsplit(candidate).hostname or "").lower()
        if _is_short_host(host):
            final_url = await self._follow_short_link(candidate)
            target = parse_target(final_url)
            return replace(target, original_url=text)
        return parse_target(text)

    async def _follow_short_link(self, url: str) -> str:
        current = url
        visited: set[str] = set()
        for _ in range(self.max_redirects + 1):
            if current in visited:
                raise VideoUrlError("短链跳转异常，请检查链接")
            visited.add(current)
            try:
                response = await self._client.get(current, follow_redirects=False)
            except httpx.TimeoutException as error:
                raise VideoUrlError("短链解析超时，请检查网络后重试") from error
            except httpx.HTTPError as error:
                raise VideoUrlError("短链解析失败，请检查网络后重试") from error
            location = response.headers.get("location")
            if response.status_code in (301, 302, 303, 307, 308) and location:
                current = urljoin(current, location)
                host = (urlsplit(current).hostname or "").lower()
                if _is_bilibili_host(host):
                    return current
                if _is_short_host(host):
                    continue
                raise VideoUrlError("短链指向了非 B 站视频地址，已拒绝")
            if response.status_code >= 400:
                raise VideoUrlError(f"短链解析失败（HTTP {response.status_code}）")
            raise VideoUrlError("短链未返回有效的视频地址")
        raise VideoUrlError("短链跳转次数过多，已拒绝")
