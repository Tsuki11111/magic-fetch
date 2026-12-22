"""服务层共享上下文：路由通过它访问配置、仓储与各服务。"""

from __future__ import annotations

from dataclasses import dataclass

from magic_fetch.config import AppConfig
from magic_fetch.download.manager import DownloadManager
from magic_fetch.library.repository import Repository
from magic_fetch.service.library_service import LibraryService
from magic_fetch.service.pending_tracks import PendingTrackStore
from magic_fetch.service.search_service import SearchService
from magic_fetch.service.source_service import SourceService
from magic_fetch.service.video_service import VideoService
from magic_fetch.sources.registry import SourceRegistry
from magic_fetch.streaming.proxy import StreamProxy
from magic_fetch.video.manager import VideoExportManager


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
