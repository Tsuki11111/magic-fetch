"""B 站视频音频/视频导出的领域模型。"""

from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum

MAX_BATCH_SIZE = 50

EXPORT_FORMAT_M4A = "m4a"
EXPORT_FORMAT_MP4 = "mp4"
EXPORT_FORMATS = frozenset({EXPORT_FORMAT_M4A, EXPORT_FORMAT_MP4})


class VideoExportStatus(str, Enum):
    PENDING = "pending"
    RESOLVING = "resolving"
    DOWNLOADING = "downloading"
    TRANSCODING = "transcoding"
    DONE = "done"
    FAILED = "failed"
    CANCELLED = "cancelled"


ACTIVE_VIDEO_STATUSES = frozenset(
    {
        VideoExportStatus.PENDING.value,
        VideoExportStatus.RESOLVING.value,
        VideoExportStatus.DOWNLOADING.value,
        VideoExportStatus.TRANSCODING.value,
    }
)


class ExportCancelled(Exception):
    """用户取消导出时在下载/封装流程内部抛出，由管理器转换为 cancelled 状态。"""


@dataclass(frozen=True)
class VideoRef:
    """规范化后的视频引用。video_id 为 BV 号或 av 号。"""

    video_id: str
    page: int
    canonical_url: str
    original_url: str
    page_explicit: bool = False

    @property
    def bvid(self) -> str | None:
        return self.video_id if self.video_id.startswith("BV") else None


@dataclass(frozen=True)
class CollectionRef:
    """规范化后的 B 站合集引用。"""

    mid: str
    sid: str
    canonical_url: str
    original_url: str


VideoTarget = VideoRef | CollectionRef


@dataclass(frozen=True)
class BiliVideoInfo:
    """解析得到、可展示给用户的视频元数据。"""

    video_id: str
    page: int
    title: str
    uploader: str
    duration_ms: int | None
    cover_url: str | None
    source_url: str

    @property
    def bvid(self) -> str | None:
        return self.video_id if self.video_id.startswith("BV") else None


@dataclass(frozen=True)
class BiliStream:
    """一条可下载的媒体流；headers 仅服务端下载时使用。"""

    url: str
    headers: dict[str, str] = field(default_factory=dict)
    ext: str = "m4a"
    bitrate_kbps: int | None = None
    filesize: int | None = None


@dataclass(frozen=True)
class BiliAudioStream(BiliStream):
    """一条可下载的纯音频流。"""

    codec: str = "aac"


@dataclass(frozen=True)
class BiliVideoStream(BiliStream):
    """一条可下载的纯视频流（DASH，不含音轨）。"""

    codec: str = "avc"
    width: int | None = None
    height: int | None = None
    fps: float | None = None


@dataclass(frozen=True)
class ResolvedVideo:
    info: BiliVideoInfo
    audio_streams: tuple[BiliAudioStream, ...]
    video_streams: tuple[BiliVideoStream, ...] = ()

    @property
    def best_audio(self) -> BiliAudioStream | None:
        return self.audio_streams[0] if self.audio_streams else None

    @property
    def best_video(self) -> BiliVideoStream | None:
        return self.video_streams[0] if self.video_streams else None


@dataclass(frozen=True)
class PlaylistEntry:
    """多 P 或合集中的一个待导出条目（url 为规范化后的单 P 视频链接）。"""

    bvid: str | None
    page: int
    url: str


@dataclass(frozen=True)
class ResolvedPlaylist:
    """多 P 投稿或合集解析结果；只含条目链接，不逐条预取标题/时长。"""

    kind: str
    title: str
    uploader: str
    cover_url: str | None
    entries: tuple[PlaylistEntry, ...]
