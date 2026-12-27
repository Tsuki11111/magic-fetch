"""接口请求与响应的数据模型。"""

from __future__ import annotations

from pydantic import BaseModel, Field


class SourceDTO(BaseModel):
    name: str
    display_name: str
    is_public_licensed: bool
    enabled: bool


class SourceUpdate(BaseModel):
    enabled: bool


class TrackDTO(BaseModel):
    id: int
    source: str
    source_track_id: str
    title: str
    artist: str
    album: str | None = None
    duration_ms: int | None = None
    cover_url: str | None = None
    playable: bool
    downloadable: bool
    unavailable_reason: str | None = None
    license: str | None = None
    source_url: str | None = None
    downloaded: bool = False
    download_status: str | None = None
    local_path: str | None = None


class SourceFailureDTO(BaseModel):
    source: str
    message: str


class SearchResponse(BaseModel):
    items: list[TrackDTO]
    failures: list[SourceFailureDTO]


class LibraryResponse(BaseModel):
    items: list[TrackDTO]
    total: int


class HistoryClearDTO(BaseModel):
    cleared: int
    removed_tracks: int


class SearchSessionClearDTO(BaseModel):
    removed: int


class SettingsDTO(BaseModel):
    download_dir: str
    data_dir: str


class SettingsUpdate(BaseModel):
    download_dir: str = Field(min_length=1)


class DownloadCreateRequest(BaseModel):
    track_ids: list[int] = Field(min_length=1)


class DownloadDTO(BaseModel):
    id: int
    track_id: int
    title: str
    artist: str
    status: str
    received_bytes: int = 0
    total_bytes: int | None = None
    file_path: str | None = None
    error: str | None = None


class DownloadListResponse(BaseModel):
    items: list[DownloadDTO]


class DownloadCreateResponse(BaseModel):
    tasks: list[DownloadDTO]


class VideoToolsDTO(BaseModel):
    ffmpeg_available: bool
    ffprobe_available: bool
    ffmpeg_version: str | None = None
    message: str | None = None
    ffprobe_version: str | None = None
    ffmpeg_path: str | None = None
    ffprobe_path: str | None = None
    ffmpeg_source: str | None = None
    ffprobe_source: str | None = None


class VideoResolveRequest(BaseModel):
    url: str = Field(min_length=1, max_length=2048)


class VideoEntryDTO(BaseModel):
    bvid: str | None = None
    page: int = 1
    url: str


class VideoInfoDTO(BaseModel):
    bvid: str
    page: int
    url: str
    title: str
    uploader: str
    duration_ms: int | None = None
    cover_url: str | None = None
    audio_bitrate_kbps: int | None = None
    kind: str = "single"
    video_codec: str | None = None
    video_width: int | None = None
    video_height: int | None = None
    video_bitrate_kbps: int | None = None
    video_filesize: int | None = None
    entry_count: int = 0
    entries: list[VideoEntryDTO] = Field(default_factory=list)


class VideoExportCreateRequest(BaseModel):
    url: str = Field(min_length=1, max_length=2048)
    format: str = "m4a"


class VideoExportBatchCreateRequest(BaseModel):
    url: str = Field(min_length=1, max_length=2048)
    format: str = "mp4"


class VideoExportDTO(BaseModel):
    id: int
    source_url: str
    bvid: str | None = None
    page: int = 1
    title: str = ""
    uploader: str = ""
    duration_ms: int | None = None
    cover_url: str | None = None
    audio_bitrate_kbps: int | None = None
    status: str
    received_bytes: int = 0
    total_bytes: int | None = None
    file_path: str | None = None
    file_size: int | None = None
    error: str | None = None
    created_at: str
    updated_at: str
    format: str = "m4a"
    batch_id: str | None = None
    batch_index: int | None = None
    video_codec: str | None = None
    video_width: int | None = None
    video_height: int | None = None
    video_bitrate_kbps: int | None = None


class VideoExportListResponse(BaseModel):
    items: list[VideoExportDTO]


class VideoExportBatchDTO(BaseModel):
    batch_id: str | None = None
    items: list[VideoExportDTO]


class VideoExportCleanupDTO(BaseModel):
    removed: int

