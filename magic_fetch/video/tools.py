"""系统 ffmpeg / ffprobe 封装：探测可用性、无损封装 m4a、校验产物。"""

from __future__ import annotations

import asyncio
import contextlib
import json
import os
import shutil
import subprocess
from abc import ABC, abstractmethod
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Awaitable, Callable

from magic_fetch.domain.errors import MediaToolError
from magic_fetch.video.models import ExportCancelled


@dataclass(frozen=True)
class MediaToolsStatus:
    ffmpeg_available: bool
    ffprobe_available: bool
    ffmpeg_version: str | None = None
    message: str | None = None

    @property
    def ready(self) -> bool:
        return self.ffmpeg_available and self.ffprobe_available


@dataclass(frozen=True)
class MediaProbe:
    audio_codec: str
    bitrate_kbps: int | None
    duration_ms: int | None
    video_codec: str | None = None


ProcessRunner = Callable[[list[str], float, asyncio.Event | None], Awaitable[tuple[int, str, str]]]


async def _terminate(process: asyncio.subprocess.Process) -> None:
    if process.returncode is not None:
        return
    with contextlib.suppress(ProcessLookupError, OSError):
        process.kill()
    with contextlib.suppress(TimeoutError, asyncio.TimeoutError):
        await asyncio.wait_for(process.wait(), timeout=3.0)


async def _discard_task(task: asyncio.Task[Any]) -> None:
    if task.done():
        return
    task.cancel()
    with contextlib.suppress(asyncio.CancelledError, Exception):
        await task


async def run_process(
    args: list[str], timeout: float, cancel: asyncio.Event | None
) -> tuple[int, str, str]:
    """执行外部命令（不经 shell）；取消事件触发或超时会终止子进程。"""
    kwargs: dict[str, Any] = {
        "stdin": asyncio.subprocess.DEVNULL,
        "stdout": asyncio.subprocess.PIPE,
        "stderr": asyncio.subprocess.PIPE,
    }
    if os.name == "nt":
        kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW
    name = Path(args[0]).name
    try:
        process = await asyncio.create_subprocess_exec(*args, **kwargs)
    except OSError as error:
        raise MediaToolError(f"无法启动 {name}：{error}") from error
    communicate_task: asyncio.Task[tuple[bytes, bytes]] = asyncio.create_task(process.communicate())
    cancel_task: asyncio.Task[bool] | None = (
        asyncio.create_task(cancel.wait()) if cancel is not None else None
    )
    wait_set: set[asyncio.Task[Any]] = {communicate_task}
    if cancel_task is not None:
        wait_set.add(cancel_task)
    try:
        done, _ = await asyncio.wait(wait_set, timeout=timeout, return_when=asyncio.FIRST_COMPLETED)
        if cancel_task is not None and cancel_task in done and cancel is not None and cancel.is_set():
            await _terminate(process)
            await _discard_task(communicate_task)
            raise ExportCancelled()
        if communicate_task not in done:
            await _terminate(process)
            await _discard_task(communicate_task)
            raise MediaToolError(f"{name} 执行超时")
        if cancel_task is not None:
            cancel_task.cancel()
        stdout, stderr = communicate_task.result()
        return (
            process.returncode or 0,
            stdout.decode("utf-8", errors="replace"),
            stderr.decode("utf-8", errors="replace"),
        )
    except asyncio.CancelledError:
        await _terminate(process)
        await _discard_task(communicate_task)
        if cancel_task is not None:
            cancel_task.cancel()
        raise


def _positive_int(value: Any) -> int | None:
    if value is None or isinstance(value, bool):
        return None
    try:
        number = int(float(value))
    except (TypeError, ValueError):
        return None
    return number if number > 0 else None


def _last_line(text: str, limit: int = 200) -> str:
    lines = [line.strip() for line in (text or "").splitlines() if line.strip()]
    if not lines:
        return ""
    line = lines[-1]
    return line[:limit] + ("…" if len(line) > limit else "")


class MediaToolchain(ABC):
    @abstractmethod
    async def status(self) -> MediaToolsStatus:
        """检测 ffmpeg / ffprobe 是否可用。"""

    @abstractmethod
    async def remux_to_m4a(
        self,
        source: Path,
        target: Path,
        *,
        title: str,
        artist: str,
        cancel: asyncio.Event | None = None,
    ) -> None:
        """把 AAC 音轨无损封装为纯音频 .m4a。"""

    @abstractmethod
    async def inspect_audio(self, path: Path) -> MediaProbe:
        """校验产物为纯 AAC 音频并返回探测结果。"""

    @abstractmethod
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
        """把视频流与 AAC 音轨无损合并为 .mp4（不重编码）。"""

    @abstractmethod
    async def inspect_mp4(
        self, path: Path, *, expected_duration_ms: int | None = None
    ) -> MediaProbe:
        """校验产物含视频流（H.264 或 HEVC）与 AAC 音轨、时长一致并返回探测结果。"""


class SystemMediaToolchain(MediaToolchain):
    def __init__(
        self,
        *,
        ffmpeg: str | None = None,
        ffprobe: str | None = None,
        runner: ProcessRunner | None = None,
    ) -> None:
        self._ffmpeg = ffmpeg or os.environ.get("MAGIC_FETCH_FFMPEG") or os.environ.get("MUSIC_FETCH_FFMPEG") or shutil.which("ffmpeg")
        self._ffprobe = ffprobe or os.environ.get("MAGIC_FETCH_FFPROBE") or os.environ.get("MUSIC_FETCH_FFPROBE") or shutil.which("ffprobe")
        self._runner = runner or run_process

    async def status(self) -> MediaToolsStatus:
        ffmpeg_ok = bool(self._ffmpeg)
        ffprobe_ok = bool(self._ffprobe)
        message: str | None = None
        if not ffmpeg_ok and not ffprobe_ok:
            message = (
                "未检测到 ffmpeg 与 ffprobe，请安装 ffmpeg 并加入 PATH"
                "（或用 MAGIC_FETCH_FFMPEG / MAGIC_FETCH_FFPROBE 指定路径）"
            )
        elif not ffmpeg_ok:
            message = "未检测到 ffmpeg，请安装 ffmpeg 并加入 PATH（或用 MAGIC_FETCH_FFMPEG 指定路径）"
        elif not ffprobe_ok:
            message = "未检测到 ffprobe，请安装 ffmpeg 并加入 PATH（或用 MAGIC_FETCH_FFPROBE 指定路径）"
        version: str | None = None
        if ffmpeg_ok and self._ffmpeg:
            try:
                code, stdout, _ = await self._runner([self._ffmpeg, "-version"], 5.0, None)
                if code == 0:
                    version = next(
                        (line.strip() for line in stdout.splitlines() if line.strip()), None
                    )
            except MediaToolError:
                version = None
        return MediaToolsStatus(
            ffmpeg_available=ffmpeg_ok,
            ffprobe_available=ffprobe_ok,
            ffmpeg_version=version,
            message=message,
        )

    def _require_tools(self) -> tuple[str, str]:
        if not self._ffmpeg or not self._ffprobe:
            raise MediaToolError(
                "未检测到 ffmpeg 或 ffprobe，无法导出，请安装 ffmpeg 并加入 PATH"
            )
        return self._ffmpeg, self._ffprobe

    async def remux_to_m4a(
        self,
        source: Path,
        target: Path,
        *,
        title: str,
        artist: str,
        cancel: asyncio.Event | None = None,
    ) -> None:
        ffmpeg, _ = self._require_tools()
        args = [
            ffmpeg,
            "-y",
            "-hide_banner",
            "-loglevel",
            "error",
            "-i",
            str(source),
            "-vn",
            "-map",
            "0:a:0",
            "-c:a",
            "copy",
            "-movflags",
            "+faststart",
            "-metadata",
            f"title={title}",
            "-metadata",
            f"artist={artist}",
            # 输出临时文件以 .part 结尾，显式指定容器格式，避免 ffmpeg 无法按扩展名推断
            "-f",
            "mp4",
            str(target),
        ]
        code, _, stderr = await self._runner(args, 120.0, cancel)
        if code != 0:
            detail = _last_line(stderr)
            raise MediaToolError(
                f"音频封装失败：{detail}" if detail else "音频封装失败：ffmpeg 执行异常"
            )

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
        ffmpeg, _ = self._require_tools()
        args = [
            ffmpeg,
            "-y",
            "-hide_banner",
            "-loglevel",
            "error",
            "-i",
            str(video),
            "-i",
            str(audio),
            "-map",
            "0:v:0",
            "-map",
            "1:a:0",
            "-c",
            "copy",
        ]
        if video_codec == "hevc":
            # hvc1 标签兼容 Windows/Apple 播放器
            args += ["-tag:v", "hvc1"]
        args += [
            "-movflags",
            "+faststart",
            "-metadata",
            f"title={title}",
            "-metadata",
            f"artist={artist}",
            "-f",
            "mp4",
            str(target),
        ]
        code, _, stderr = await self._runner(args, 300.0, cancel)
        if code != 0:
            detail = _last_line(stderr)
            raise MediaToolError(
                f"视频合并失败：{detail}" if detail else "视频合并失败：ffmpeg 执行异常"
            )

    async def _probe(self, path: Path) -> tuple[list[dict[str, Any]], list[dict[str, Any]], dict[str, Any]]:
        _, ffprobe = self._require_tools()
        args = [
            ffprobe,
            "-v",
            "error",
            "-show_entries",
            "stream=codec_type,codec_name,bit_rate:format=duration,bit_rate",
            "-of",
            "json",
            str(path),
        ]
        code, stdout, stderr = await self._runner(args, 15.0, None)
        if code != 0:
            detail = _last_line(stderr)
            raise MediaToolError(
                f"导出文件校验失败：{detail}" if detail else "导出文件校验失败：ffprobe 执行异常"
            )
        try:
            data = json.loads(stdout or "{}")
        except json.JSONDecodeError as error:
            raise MediaToolError("导出文件校验失败：无法解析 ffprobe 输出") from error
        if not isinstance(data, dict):
            raise MediaToolError("导出文件校验失败：无法解析 ffprobe 输出")
        streams = [item for item in (data.get("streams") or []) if isinstance(item, dict)]
        audio_streams = [item for item in streams if item.get("codec_type") == "audio"]
        video_streams = [item for item in streams if item.get("codec_type") == "video"]
        fmt = data.get("format") if isinstance(data.get("format"), dict) else {}
        return audio_streams, video_streams, fmt

    @staticmethod
    def _duration_ms(fmt: dict[str, Any]) -> int | None:
        try:
            duration_sec = float(fmt.get("duration") or 0)
        except (TypeError, ValueError):
            duration_sec = 0.0
        return round(duration_sec * 1000) if duration_sec > 0 else None

    async def inspect_audio(self, path: Path) -> MediaProbe:
        audio_streams, video_streams, fmt = await self._probe(path)
        if video_streams:
            raise MediaToolError("导出文件校验失败：产物仍包含视频流")
        if not audio_streams:
            raise MediaToolError("导出文件校验失败：产物缺少音频流")
        codec = str(audio_streams[0].get("codec_name") or "").lower()
        if codec != "aac":
            raise MediaToolError(f"导出文件校验失败：音频编码为 {codec or '未知'}，不是 AAC")
        bitrate = _positive_int(audio_streams[0].get("bit_rate")) or _positive_int(fmt.get("bit_rate"))
        return MediaProbe(
            audio_codec=codec,
            bitrate_kbps=round(bitrate / 1000) if bitrate else None,
            duration_ms=self._duration_ms(fmt),
        )

    async def inspect_mp4(
        self, path: Path, *, expected_duration_ms: int | None = None
    ) -> MediaProbe:
        audio_streams, video_streams, fmt = await self._probe(path)
        if not video_streams:
            raise MediaToolError("导出文件校验失败：产物缺少视频流")
        if len(video_streams) > 1:
            raise MediaToolError("导出文件校验失败：产物包含多个视频流")
        if not audio_streams:
            raise MediaToolError("导出文件校验失败：产物缺少音频流")
        if len(audio_streams) > 1:
            raise MediaToolError("导出文件校验失败：产物包含多个音频流")
        video_codec = str(video_streams[0].get("codec_name") or "").lower()
        if video_codec not in ("h264", "hevc"):
            raise MediaToolError(
                f"导出文件校验失败：视频编码为 {video_codec or '未知'}，不是 H.264 或 HEVC"
            )
        audio_codec = str(audio_streams[0].get("codec_name") or "").lower()
        if audio_codec != "aac":
            raise MediaToolError(f"导出文件校验失败：音频编码为 {audio_codec or '未知'}，不是 AAC")
        duration_ms = self._duration_ms(fmt)
        if (
            expected_duration_ms is not None
            and duration_ms is not None
            and abs(duration_ms - expected_duration_ms) > 1000
        ):
            raise MediaToolError("导出文件校验失败：时长与原视频不一致")
        bitrate = _positive_int(fmt.get("bit_rate"))
        return MediaProbe(
            audio_codec=audio_codec,
            bitrate_kbps=round(bitrate / 1000) if bitrate else None,
            duration_ms=duration_ms,
            video_codec=video_codec,
        )
