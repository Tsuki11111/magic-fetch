"""领域模型：曲目、播放/下载地址信息与下载状态。"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime
from enum import Enum
from typing import Any


class DownloadStatus(str, Enum):
    PENDING = "pending"
    DOWNLOADING = "downloading"
    DONE = "done"
    FAILED = "failed"
    CANCELLED = "cancelled"


@dataclass(frozen=True)
class Track:
    """统一的曲目模型。适配器负责把各站点字段映射到这些字段。"""

    source: str
    source_track_id: str
    title: str
    artist: str = ""
    album: str | None = None
    duration_ms: int | None = None
    cover_url: str | None = None
    playable: bool = False
    downloadable: bool = False
    unavailable_reason: str | None = None
    license: str | None = None
    source_url: str | None = None
    extra: dict[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class StreamInfo:
    """试听流信息。headers 仅服务端代理使用，不返回给客户端。"""

    url: str
    headers: dict[str, str] = field(default_factory=dict)
    expires_at: datetime | None = None
    media_type: str | None = None


@dataclass(frozen=True)
class DownloadInfo:
    """下载所需信息。仅 downloadable=true 的曲目会被解析。"""

    url: str
    headers: dict[str, str] = field(default_factory=dict)
    file_ext: str = "mp3"
    license: str | None = None
