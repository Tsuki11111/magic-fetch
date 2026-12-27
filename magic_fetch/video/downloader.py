"""B 站媒体流下载器（音轨/视频流通用）：域名白名单校验、流式写盘、进度回调、取消与重试。"""

from __future__ import annotations

import asyncio
import os
import time
from pathlib import Path
from typing import Callable
from urllib.parse import urlsplit

import httpx

from magic_fetch.domain.errors import VideoError, VideoUnavailableError
from magic_fetch.sources.base import DEFAULT_USER_AGENT
from magic_fetch.tls import shared_ssl_context
from magic_fetch.video.models import BiliStream, ExportCancelled

ALLOWED_MEDIA_HOST_SUFFIXES = (
    "bilivideo.com",
    "bilivideo.cn",
    "akamaized.net",
    "acgvideo.com",
    "mountaintoys.cn",
)

ProgressCallback = Callable[[int, int | None], None]


def is_allowed_media_url(url: str) -> bool:
    try:
        parts = urlsplit(url)
    except ValueError:
        return False
    if parts.scheme not in ("http", "https"):
        return False
    host = (parts.hostname or "").lower()
    if not host:
        return False
    return any(
        host == suffix or host.endswith("." + suffix) for suffix in ALLOWED_MEDIA_HOST_SUFFIXES
    )


class _RetryableDownloadError(Exception):
    def __init__(self, message: str) -> None:
        super().__init__(message)
        self.user_message = message


class MediaStreamDownloader:
    def __init__(
        self,
        *,
        client: httpx.AsyncClient | None = None,
        transport: httpx.AsyncBaseTransport | None = None,
        chunk_size: int = 64 * 1024,
        timeout: float = 30.0,
        max_retries: int = 2,
        min_interval: float = 0.5,
    ) -> None:
        self._owns_client = client is None
        self._client = client or httpx.AsyncClient(
            follow_redirects=True,
            timeout=httpx.Timeout(timeout, connect=10.0),
            headers={"User-Agent": DEFAULT_USER_AGENT},
            transport=transport,
            verify=shared_ssl_context(),
        )
        self._chunk_size = chunk_size
        self._max_retries = max_retries
        self._min_interval = min_interval
        self._last_attempt_at = 0.0

    async def aclose(self) -> None:
        if self._owns_client:
            await self._client.aclose()

    async def download(
        self,
        stream: BiliStream,
        target: Path,
        *,
        on_progress: ProgressCallback | None = None,
        cancel: asyncio.Event | None = None,
        label: str = "音轨",
    ) -> int:
        if not is_allowed_media_url(stream.url):
            raise VideoUnavailableError(f"{label}下载地址不在允许的域名范围内，已拒绝下载")
        headers = {"User-Agent": DEFAULT_USER_AGENT, "Referer": "https://www.bilibili.com/"}
        headers.update(stream.headers)
        headers.setdefault("Accept-Encoding", "identity")
        target = Path(target)
        target.parent.mkdir(parents=True, exist_ok=True)
        part_path = target.with_name(target.name + ".part")
        last_error = f"{label}下载失败，请重试"
        for _ in range(self._max_retries + 1):
            if cancel is not None and cancel.is_set():
                raise ExportCancelled()
            await self._throttle()
            try:
                received = await self._attempt(
                    stream, headers, part_path, on_progress, cancel, label
                )
            except ExportCancelled:
                self._cleanup(part_path)
                raise
            except _RetryableDownloadError as error:
                self._cleanup(part_path)
                last_error = error.user_message
                continue
            except VideoError:
                self._cleanup(part_path)
                raise
            except OSError:
                self._cleanup(part_path)
                raise
            if received <= 0:
                self._cleanup(part_path)
                last_error = "下载内容为空，请重试"
                continue
            os.replace(part_path, target)
            return received
        raise VideoUnavailableError(last_error)

    async def _throttle(self) -> None:
        if self._min_interval <= 0:
            return
        elapsed = time.monotonic() - self._last_attempt_at
        wait = self._min_interval - elapsed
        if wait > 0:
            await asyncio.sleep(wait)
        self._last_attempt_at = time.monotonic()

    async def _attempt(
        self,
        stream: BiliStream,
        headers: dict[str, str],
        part_path: Path,
        on_progress: ProgressCallback | None,
        cancel: asyncio.Event | None,
        label: str,
    ) -> int:
        try:
            async with self._client.stream("GET", stream.url, headers=headers) as response:
                if response.status_code in (429, 500, 502, 503, 504):
                    raise _RetryableDownloadError(
                        f"{label}下载失败（上游 HTTP {response.status_code}），请稍后重试"
                    )
                if response.status_code >= 400:
                    raise VideoUnavailableError(
                        f"{label}下载失败（上游 HTTP {response.status_code}）"
                    )
                length_header = response.headers.get("content-length")
                total: int | None = None
                if length_header and length_header.isdigit() and int(length_header) > 0:
                    total = int(length_header)
                elif stream.filesize:
                    total = stream.filesize
                received = 0
                if on_progress is not None:
                    on_progress(0, total)
                with open(part_path, "wb") as file:
                    async for chunk in response.aiter_bytes(self._chunk_size):
                        if cancel is not None and cancel.is_set():
                            raise ExportCancelled()
                        if not chunk:
                            continue
                        file.write(chunk)
                        received += len(chunk)
                        if on_progress is not None:
                            on_progress(received, total)
                return received
        except httpx.TimeoutException as error:
            raise _RetryableDownloadError("下载超时，请重试") from error
        except httpx.HTTPError as error:
            raise _RetryableDownloadError(f"{label}下载失败：网络错误") from error

    @staticmethod
    def _cleanup(path: Path) -> None:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass
