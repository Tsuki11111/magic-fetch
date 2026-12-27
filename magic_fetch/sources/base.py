"""HTTP 音源基类：统一限速、超时、重试与错误转换。

适配器只关心“怎么解析站点数据”，网络礼仪式约束集中在这里。
"""

from __future__ import annotations

import asyncio
import time
from typing import Any, ClassVar

import httpx

from magic_fetch.domain.errors import (
    SourceError,
    SourceParseError,
    SourceRequestError,
    SourceTimeoutError,
)
from magic_fetch.domain.source import MusicSource
from magic_fetch.tls import shared_ssl_context

DEFAULT_USER_AGENT = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0 Safari/537.36"
)


class HttpSource(MusicSource):
    """带礼貌抓取约束的音源基类。

    - 单源并发上限由信号量控制（默认 2）；
    - 两次请求之间至少间隔 min_interval 秒（默认 0.5s）；
    - 超时 10s；网络错误 / 5xx / 429 重试最多 2 次；
    - 所有 httpx 异常转换成 SourceError 子类，上层无需感知网络库细节。
    """

    request_timeout: ClassVar[float] = 10.0
    min_interval: ClassVar[float] = 0.5
    max_retries: ClassVar[int] = 2
    max_concurrency: ClassVar[int] = 2

    def __init__(
        self,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self._client = client or httpx.AsyncClient(
            timeout=self.request_timeout,
            follow_redirects=True,
            headers={"User-Agent": DEFAULT_USER_AGENT},
            transport=transport,
            verify=shared_ssl_context(),
        )
        self._semaphore = asyncio.Semaphore(self.max_concurrency)
        self._interval_lock = asyncio.Lock()
        self._last_request_at = 0.0

    async def aclose(self) -> None:
        await self._client.aclose()

    async def _throttle(self) -> None:
        if self.min_interval <= 0:
            return
        async with self._interval_lock:
            elapsed = time.monotonic() - self._last_request_at
            wait = self.min_interval - elapsed
            if wait > 0:
                await asyncio.sleep(wait)
            self._last_request_at = time.monotonic()

    async def request(
        self,
        method: str,
        url: str,
        *,
        params: dict[str, Any] | None = None,
        headers: dict[str, str] | None = None,
        data: dict[str, Any] | None = None,
        json_body: Any = None,
        follow_redirects: bool | None = None,
    ) -> httpx.Response:
        last_error: SourceError | None = None
        for attempt in range(self.max_retries + 1):
            await self._throttle()
            request_kwargs: dict[str, Any] = {
                "params": params,
                "headers": headers,
                "data": data,
                "json": json_body,
                "timeout": self.request_timeout,
            }
            if follow_redirects is not None:
                request_kwargs["follow_redirects"] = follow_redirects
            try:
                async with self._semaphore:
                    response = await self._client.request(method, url, **request_kwargs)
            except httpx.TimeoutException:
                last_error = SourceTimeoutError("请求音源超时，请稍后重试")
            except httpx.HTTPError:
                last_error = SourceRequestError("无法连接音源，请检查网络")
            else:
                if response.status_code >= 500 or response.status_code == 429:
                    last_error = SourceRequestError(f"音源暂时不可用（HTTP {response.status_code}）")
                elif response.status_code >= 400:
                    raise SourceRequestError(f"音源请求失败（HTTP {response.status_code}）")
                else:
                    return response
            if attempt < self.max_retries:
                await asyncio.sleep(0.5 * (attempt + 1))
        raise last_error or SourceRequestError("音源请求失败")

    async def get_json(
        self,
        url: str,
        *,
        params: dict[str, Any] | None = None,
        headers: dict[str, str] | None = None,
    ) -> Any:
        response = await self.request("GET", url, params=params, headers=headers)
        try:
            return response.json()
        except ValueError as error:
            raise SourceParseError("音源返回的数据格式无法解析") from error
