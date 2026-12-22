"""视频导出测试共用的假解析器、假 ffmpeg 工具与假上游响应。"""

from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

import httpx

from magic_fetch.video.models import (
    BiliAudioStream,
    BiliVideoInfo,
    BiliVideoStream,
    ExportCancelled,
    ResolvedPlaylist,
    ResolvedVideo,
    VideoRef,
    VideoTarget,
)
from magic_fetch.video.resolver import VideoResolver
from magic_fetch.video.tools import MediaProbe, MediaToolchain, MediaToolsStatus

AUDIO_URL = "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/audio.m4s"
AUDIO_BYTES = b"FAKE-AAC-FRAME" * 40
VIDEO_URL = "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/video.m4s"
VIDEO_BYTES = b"FAKE-AVC-FRAME" * 30


def make_video_stream(
    *,
    url: str = VIDEO_URL,
    codec: str = "avc",
    width: int | None = 1080,
    height: int | None = 1920,
    bitrate_kbps: int | None = 3455,
    filesize: int | None = len(VIDEO_BYTES),
    headers: dict[str, str] | None = None,
) -> BiliVideoStream:
    return BiliVideoStream(
        url=url,
        headers=(
            {"Referer": "https://www.bilibili.com/", "User-Agent": "TestUA"}
            if headers is None
            else headers
        ),
        ext="mp4",
        codec=codec,
        width=width,
        height=height,
        fps=30.0,
        bitrate_kbps=bitrate_kbps,
        filesize=filesize,
    )


def make_resolved(
    *,
    video_id: str = "BV1h7C1z6E3c",
    page: int = 1,
    title: str = "测试视频",
    uploader: str = "测试UP主",
    duration_ms: int | None = 57887,
    cover_url: str | None = "https://i0.hdslb.com/cover.jpg",
    audio_url: str = AUDIO_URL,
    bitrate_kbps: int | None = 211,
    filesize: int | None = len(AUDIO_BYTES),
    headers: dict[str, str] | None = None,
    video_streams: tuple[BiliVideoStream, ...] = (),
) -> ResolvedVideo:
    source_url = f"https://www.bilibili.com/video/{video_id}" + (f"?p={page}" if page > 1 else "")
    info = BiliVideoInfo(
        video_id=video_id,
        page=page,
        title=title,
        uploader=uploader,
        duration_ms=duration_ms,
        cover_url=cover_url,
        source_url=source_url,
    )
    stream = BiliAudioStream(
        url=audio_url,
        headers=(
            {"Referer": "https://www.bilibili.com/", "User-Agent": "TestUA"}
            if headers is None
            else headers
        ),
        bitrate_kbps=bitrate_kbps,
        filesize=filesize,
    )
    return ResolvedVideo(info=info, audio_streams=(stream,), video_streams=video_streams)


class FakeResolver(VideoResolver):
    def __init__(
        self,
        resolved: ResolvedVideo | None = None,
        *,
        target_result: ResolvedVideo | ResolvedPlaylist | None = None,
        error: Exception | None = None,
        delay: float = 0.0,
    ) -> None:
        self.resolved = resolved or make_resolved()
        self.target_result = target_result
        self.error = error
        self.delay = delay
        self.calls: list[VideoRef] = []
        self.target_calls: list[VideoTarget] = []

    async def resolve(self, ref: VideoRef) -> ResolvedVideo:
        self.calls.append(ref)
        if self.delay:
            await asyncio.sleep(self.delay)
        if self.error is not None:
            raise self.error
        return self.resolved

    async def resolve_target(self, target: VideoTarget) -> ResolvedVideo | ResolvedPlaylist:
        self.target_calls.append(target)
        if self.delay:
            await asyncio.sleep(self.delay)
        if self.error is not None:
            raise self.error
        if self.target_result is not None:
            return self.target_result
        return self.resolved


class FakeToolchain(MediaToolchain):
    def __init__(
        self,
        *,
        ready: bool = True,
        version: str = "ffmpeg version test 1.0",
        remux_error: Exception | None = None,
        inspect_error: Exception | None = None,
        mux_error: Exception | None = None,
        inspect_mp4_error: Exception | None = None,
        delay: float = 0.0,
    ) -> None:
        self.ready_flag = ready
        self.version = version
        self.remux_error = remux_error
        self.inspect_error = inspect_error
        self.mux_error = mux_error
        self.inspect_mp4_error = inspect_mp4_error
        self.delay = delay
        self.remux_calls: list[dict[str, Any]] = []
        self.inspect_calls: list[Path] = []
        self.mux_calls: list[dict[str, Any]] = []
        self.inspect_mp4_calls: list[dict[str, Any]] = []

    async def status(self) -> MediaToolsStatus:
        if not self.ready_flag:
            return MediaToolsStatus(
                False, False, None, "未检测到 ffmpeg 与 ffprobe，请安装 ffmpeg 并加入 PATH"
            )
        return MediaToolsStatus(True, True, self.version, None)

    async def _wait(self, cancel: asyncio.Event | None) -> None:
        if self.delay <= 0:
            if cancel is not None and cancel.is_set():
                raise ExportCancelled()
            return
        loop = asyncio.get_running_loop()
        deadline = loop.time() + self.delay
        while loop.time() < deadline:
            if cancel is not None and cancel.is_set():
                raise ExportCancelled()
            await asyncio.sleep(0.01)
        if cancel is not None and cancel.is_set():
            raise ExportCancelled()

    async def remux_to_m4a(
        self,
        source: Path,
        target: Path,
        *,
        title: str,
        artist: str,
        cancel: asyncio.Event | None = None,
    ) -> None:
        await self._wait(cancel)
        self.remux_calls.append(
            {"source": Path(source), "target": Path(target), "title": title, "artist": artist}
        )
        if self.remux_error is not None:
            raise self.remux_error
        Path(target).write_bytes(b"M4A:" + Path(source).read_bytes())

    async def inspect_audio(self, path: Path) -> MediaProbe:
        self.inspect_calls.append(Path(path))
        if self.inspect_error is not None:
            raise self.inspect_error
        return MediaProbe(audio_codec="aac", bitrate_kbps=211, duration_ms=57887)

    async def mux_to_mp4(
        self,
        video: Path,
        audio: Path,
        target: Path,
        *,
        title: str,
        artist: str,
        video_codec: str,
        cancel: asyncio.Event | None = None,
    ) -> None:
        await self._wait(cancel)
        self.mux_calls.append(
            {
                "video": Path(video),
                "audio": Path(audio),
                "target": Path(target),
                "title": title,
                "artist": artist,
                "video_codec": video_codec,
            }
        )
        if self.mux_error is not None:
            raise self.mux_error
        Path(target).write_bytes(
            b"MP4:" + Path(video).read_bytes() + b"+" + Path(audio).read_bytes()
        )

    async def inspect_mp4(
        self, path: Path, *, expected_duration_ms: int | None = None
    ) -> MediaProbe:
        self.inspect_mp4_calls.append(
            {"path": Path(path), "expected_duration_ms": expected_duration_ms}
        )
        if self.inspect_mp4_error is not None:
            raise self.inspect_mp4_error
        return MediaProbe(
            audio_codec="aac",
            bitrate_kbps=3666,
            duration_ms=expected_duration_ms if expected_duration_ms is not None else 57887,
            video_codec="avc",
        )


class SlowStream(httpx.AsyncByteStream):
    """慢速响应流：循环输出小块，用于测试下载中取消。"""

    def __init__(self, chunk: bytes = b"ABCD", interval: float = 0.01, repeat: int = 2000) -> None:
        self.chunk = chunk
        self.interval = interval
        self.repeat = repeat

    async def __aiter__(self):
        for _ in range(self.repeat):
            yield self.chunk
            await asyncio.sleep(self.interval)

    async def aclose(self) -> None:
        return None


def audio_handler(
    requests: list[httpx.Request] | None = None,
    content: bytes = AUDIO_BYTES,
    status_code: int = 200,
):
    def handler(request: httpx.Request) -> httpx.Response:
        if requests is not None:
            requests.append(request)
        if status_code != 200:
            return httpx.Response(status_code, request=request)
        return httpx.Response(
            status_code,
            content=content,
            headers={"content-type": "audio/mp4"},
            request=request,
        )

    return handler


def media_handler(
    requests: list[httpx.Request] | None = None,
    *,
    video_content: bytes = VIDEO_BYTES,
    audio_content: bytes = AUDIO_BYTES,
    video_status: int = 200,
    audio_status: int = 200,
):
    """按 URL 区分视频流/音轨请求的假上游。"""

    def handler(request: httpx.Request) -> httpx.Response:
        if requests is not None:
            requests.append(request)
        is_video = "video.m4s" in str(request.url)
        status_code = video_status if is_video else audio_status
        if status_code != 200:
            return httpx.Response(status_code, request=request)
        return httpx.Response(
            200,
            content=video_content if is_video else audio_content,
            headers={"content-type": "video/mp4" if is_video else "audio/mp4"},
            request=request,
        )

    return handler
