"""导出流水线：把选定流、下载、封装/合并与产物校验封装为音轨/视频两种策略。"""

from __future__ import annotations

import asyncio
from abc import ABC, abstractmethod
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from magic_fetch.domain.errors import VideoUnavailableError
from magic_fetch.video.downloader import MediaStreamDownloader, is_allowed_media_url
from magic_fetch.video.models import (
    EXPORT_FORMAT_M4A,
    EXPORT_FORMAT_MP4,
    BiliAudioStream,
    BiliStream,
    BiliVideoStream,
    ExportCancelled,
    ResolvedVideo,
)
from magic_fetch.video.tools import MediaProbe, MediaToolchain

ProgressCallback = Callable[[int, int | None], None]


def select_audio_stream(resolved: ResolvedVideo) -> BiliAudioStream:
    """取白名单内码率最高的 AAC 音轨；最高码率落在未知 CDN 时回退到较低码率白名单流。"""
    if not resolved.audio_streams:
        raise VideoUnavailableError("未找到可导出的 AAC 音轨")
    stream = next(
        (item for item in resolved.audio_streams if is_allowed_media_url(item.url)),
        None,
    )
    if stream is None:
        raise VideoUnavailableError("音轨下载地址不在允许的域名范围内，已拒绝下载")
    return stream


def select_video_stream(resolved: ResolvedVideo) -> BiliVideoStream:
    """取白名单内画质最高的视频流（已按分辨率 → AVC 优先 → 码率排序）。"""
    if not resolved.video_streams:
        raise VideoUnavailableError("未找到可导出的视频流")
    stream = next(
        (item for item in resolved.video_streams if is_allowed_media_url(item.url)),
        None,
    )
    if stream is None:
        raise VideoUnavailableError("视频下载地址不在允许的域名范围内，已拒绝下载")
    return stream


@dataclass(frozen=True)
class PipelineResult:
    probe: MediaProbe


class ExportPipeline(ABC):
    format: str

    @abstractmethod
    async def produce(
        self,
        *,
        resolved: ResolvedVideo,
        temp_dir: Path,
        target_part: Path,
        title: str,
        artist: str,
        on_progress: ProgressCallback | None = None,
        on_transcoding: Callable[[], None] | None = None,
        cancel: asyncio.Event | None = None,
    ) -> PipelineResult:
        """下载所需流、封装/合并并校验产物，写入 target_part。"""


class AudioExportPipeline(ExportPipeline):
    format = EXPORT_FORMAT_M4A

    def __init__(self, toolchain: MediaToolchain, downloader: MediaStreamDownloader) -> None:
        self._toolchain = toolchain
        self._downloader = downloader

    async def produce(
        self,
        *,
        resolved: ResolvedVideo,
        temp_dir: Path,
        target_part: Path,
        title: str,
        artist: str,
        on_progress: ProgressCallback | None = None,
        on_transcoding: Callable[[], None] | None = None,
        cancel: asyncio.Event | None = None,
    ) -> PipelineResult:
        stream = select_audio_stream(resolved)
        if cancel is not None and cancel.is_set():
            raise ExportCancelled()
        temp_dir.mkdir(parents=True, exist_ok=True)
        temp_audio = temp_dir / "audio.m4s"
        received = await self._downloader.download(
            stream,
            temp_audio,
            on_progress=on_progress,
            cancel=cancel,
            label="音轨",
        )
        if cancel is not None and cancel.is_set():
            raise ExportCancelled()
        if on_progress is not None:
            on_progress(received, received)
        if on_transcoding is not None:
            on_transcoding()
        await self._toolchain.remux_to_m4a(
            temp_audio, target_part, title=title, artist=artist, cancel=cancel
        )
        if cancel is not None and cancel.is_set():
            raise ExportCancelled()
        probe = await self._toolchain.inspect_audio(target_part)
        return PipelineResult(probe=probe)


class _AggregateProgress:
    """多路流下载的聚合进度：各路按 content-length 或预估大小累加。"""

    def __init__(self, streams: tuple[BiliStream, ...], callback: ProgressCallback | None) -> None:
        self._totals: list[int | None] = [stream.filesize for stream in streams]
        self._received: list[int] = [0] * len(streams)
        self._callback = callback

    def stream_callback(self, index: int) -> ProgressCallback:
        def callback(received: int, total: int | None) -> None:
            self._received[index] = received
            if total:
                self._totals[index] = total
            self._emit()

        return callback

    def finish_stream(self, index: int, received: int) -> None:
        self._received[index] = received
        self._totals[index] = received
        self._emit()

    def _emit(self) -> None:
        if self._callback is None:
            return
        totals = self._totals
        total = sum(totals) if all(item is not None for item in totals) else None
        self._callback(sum(self._received), total)


class VideoExportPipeline(ExportPipeline):
    format = EXPORT_FORMAT_MP4

    def __init__(self, toolchain: MediaToolchain, downloader: MediaStreamDownloader) -> None:
        self._toolchain = toolchain
        self._downloader = downloader

    async def produce(
        self,
        *,
        resolved: ResolvedVideo,
        temp_dir: Path,
        target_part: Path,
        title: str,
        artist: str,
        on_progress: ProgressCallback | None = None,
        on_transcoding: Callable[[], None] | None = None,
        cancel: asyncio.Event | None = None,
    ) -> PipelineResult:
        video = select_video_stream(resolved)
        audio = select_audio_stream(resolved)
        temp_dir.mkdir(parents=True, exist_ok=True)
        temp_video = temp_dir / "video.m4s"
        temp_audio = temp_dir / "audio.m4s"
        tracker = _AggregateProgress((video, audio), on_progress)

        if cancel is not None and cancel.is_set():
            raise ExportCancelled()
        received_video = await self._downloader.download(
            video,
            temp_video,
            on_progress=tracker.stream_callback(0),
            cancel=cancel,
            label="视频流",
        )
        tracker.finish_stream(0, received_video)
        if cancel is not None and cancel.is_set():
            raise ExportCancelled()
        received_audio = await self._downloader.download(
            audio,
            temp_audio,
            on_progress=tracker.stream_callback(1),
            cancel=cancel,
            label="音轨",
        )
        tracker.finish_stream(1, received_audio)
        if cancel is not None and cancel.is_set():
            raise ExportCancelled()
        if on_transcoding is not None:
            on_transcoding()
        await self._toolchain.mux_to_mp4(
            temp_video,
            temp_audio,
            target_part,
            title=title,
            artist=artist,
            video_codec=video.codec,
            cancel=cancel,
        )
        if cancel is not None and cancel.is_set():
            raise ExportCancelled()
        probe = await self._toolchain.inspect_mp4(
            target_part, expected_duration_ms=resolved.info.duration_ms
        )
        return PipelineResult(probe=probe)
