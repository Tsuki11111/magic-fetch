"""异步 HTTP 测试桩：让 MockTransport 返回可流式读取的响应。

注意：httpx 0.29 中 `Response(content=...)` 会在构造时同步读掉 body，
异步流式场景必须用 `stream=...` 构造。
"""

from __future__ import annotations

import json as json_module
from typing import Any

import httpx


class MemoryAsyncStream(httpx.AsyncByteStream):
    def __init__(self, data: bytes, chunk_size: int = 64 * 1024) -> None:
        self._data = data
        self._chunk_size = chunk_size

    async def __aiter__(self):
        for start in range(0, len(self._data), self._chunk_size):
            yield self._data[start : start + self._chunk_size]

    async def aclose(self) -> None:
        return None


def make_response(
    status_code: int = 200,
    *,
    content: bytes = b"",
    headers: dict[str, str] | None = None,
    json: Any = None,
) -> httpx.Response:
    header_map = dict(headers or {})
    body = content
    if json is not None:
        body = json_module.dumps(json).encode("utf-8")
        header_map.setdefault("content-type", "application/json")
    header_map.setdefault("content-length", str(len(body)))
    return httpx.Response(status_code, headers=header_map, stream=MemoryAsyncStream(body))
