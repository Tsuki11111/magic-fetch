"""音源注册表：按 name 索引适配器，服务层只通过它取得源。"""

from __future__ import annotations

import httpx

from magic_fetch.domain.source import MusicSource
from magic_fetch.sources.audius import AudiusSource
from magic_fetch.sources.ccmixter import CcMixterSource
from magic_fetch.sources.kugou import KugouSource
from magic_fetch.sources.kuwo import KuwoSource
from magic_fetch.sources.migu import MiguSource
from magic_fetch.sources.netease import NeteaseSource
from magic_fetch.sources.qqmusic import QQMusicSource

BUILTIN_SOURCE_CLASSES: tuple[type[MusicSource], ...] = (
    AudiusSource,
    CcMixterSource,
    NeteaseSource,
    QQMusicSource,
    KugouSource,
    KuwoSource,
    MiguSource,
)


class SourceRegistry:
    def __init__(self) -> None:
        self._sources: dict[str, MusicSource] = {}

    def register(self, source: MusicSource) -> None:
        if source.name in self._sources:
            raise ValueError(f"音源重复注册：{source.name}")
        self._sources[source.name] = source

    def get(self, name: str) -> MusicSource | None:
        return self._sources.get(name)

    def all(self) -> list[MusicSource]:
        return list(self._sources.values())

    async def aclose(self) -> None:
        for source in self._sources.values():
            await source.aclose()


def create_default_registry(transport: httpx.AsyncBaseTransport | None = None) -> SourceRegistry:
    """创建内置音源注册表；transport 参数用于测试注入 mock 网络。"""
    registry = SourceRegistry()
    for source_class in BUILTIN_SOURCE_CLASSES:
        registry.register(source_class(transport=transport))
    return registry
