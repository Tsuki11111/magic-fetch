"""服务层共享上下文：路由通过它访问配置、仓储与各服务。"""

from __future__ import annotations

from dataclasses import dataclass

from music_fetch.config import AppConfig
from music_fetch.download.manager import DownloadManager
from music_fetch.library.repository import Repository
from music_fetch.service.library_service import LibraryService
from music_fetch.service.pending_tracks import PendingTrackStore
from music_fetch.service.search_service import SearchService
from music_fetch.service.source_service import SourceService
from music_fetch.service.video_service import VideoService
from music_fetch.sources.registry import SourceRegistry
from music_fetch.streaming.proxy import StreamProxy
from music_fetch.video.manager import VideoExportManager


@dataclass
class AppContext:
    config: AppConfig
    repository: Repository
    registry: SourceRegistry
    search_service: SearchService
    library_service: LibraryService
    source_service: SourceService
    stream_proxy: StreamProxy
    download_manager: DownloadManager
    video_service: VideoService
    video_manager: VideoExportManager
    pending_store: PendingTrackStore
