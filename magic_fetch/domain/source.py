"""音源适配器统一契约。服务层只依赖本抽象，不依赖任何站点实现。"""

from __future__ import annotations

from abc import ABC, abstractmethod
from typing import ClassVar

from magic_fetch.domain.models import DownloadInfo, StreamInfo, Track


class MusicSource(ABC):
    """一个音乐来源。新增源只需实现本契约并在注册表登记。"""

    name: ClassVar[str]
    display_name: ClassVar[str]
    is_public_licensed: ClassVar[bool] = False

    @abstractmethod
    async def search(self, keyword: str, limit: int) -> list[Track]:
        """按关键词搜索，返回统一模型的曲目列表。"""

    @abstractmethod
    async def resolve_stream(self, track: Track) -> StreamInfo:
        """解析试听地址；不可播放时抛出 TrackNotPlayableError。"""

    @abstractmethod
    async def resolve_download(self, track: Track) -> DownloadInfo:
        """解析下载地址；不可下载时抛出 TrackNotDownloadableError。"""

    async def aclose(self) -> None:
        """释放适配器持有的网络客户端等资源。"""
        return None
