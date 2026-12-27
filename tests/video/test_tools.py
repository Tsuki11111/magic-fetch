import asyncio
import json
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from magic_fetch.domain.errors import MediaToolError
from magic_fetch.video.models import ExportCancelled
from magic_fetch.video.tools import SystemMediaToolchain, run_process

HAS_FFMPEG = bool(shutil.which("ffmpeg") and shutil.which("ffprobe"))


async def test_status_reports_missing_tools(monkeypatch) -> None:
    monkeypatch.delenv("MAGIC_FETCH_FFMPEG", raising=False)
    monkeypatch.delenv("MUSIC_FETCH_FFMPEG", raising=False)
    monkeypatch.delenv("MAGIC_FETCH_FFPROBE", raising=False)
    monkeypatch.delenv("MUSIC_FETCH_FFPROBE", raising=False)
    monkeypatch.setattr("magic_fetch.video.tools.shutil.which", lambda name: None)
    toolchain = SystemMediaToolchain()
    status = await toolchain.status()
    assert status.ready is False
    assert status.ffmpeg_available is False and status.ffprobe_available is False
    assert status.message is not None and "未检测到 ffmpeg 与 ffprobe" in status.message


async def test_remux_and_inspect_build_expected_commands() -> None:
    calls: list[tuple[list[str], float, asyncio.Event | None]] = []

    async def runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
        calls.append((args, timeout, cancel))
        if args[1] == "-version":
            return 0, "ffmpeg version 9.1-full_build\nbuilt with gcc\n", ""
        program = Path(args[0]).name
        if program == "ffmpeg":
            target = Path(args[-1])
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"M4A-DATA")
            return 0, "", ""
        if program == "ffprobe":
            payload = {
                "streams": [
                    {"codec_type": "audio", "codec_name": "aac", "bit_rate": "211000"},
                ],
                "format": {"duration": "57.887", "bit_rate": "211000"},
            }
            return 0, json.dumps(payload), ""
        raise AssertionError(f"unexpected args {args}")

    toolchain = SystemMediaToolchain(ffmpeg="ffmpeg", ffprobe="ffprobe", runner=runner)
    status = await toolchain.status()
    assert status.ready is True
    assert status.ffmpeg_version == "ffmpeg version 9.1-full_build"
    assert status.message is None

    source = Path("in/m.m4s")
    target = Path("out/result.m4a.part")
    await toolchain.remux_to_m4a(source, target, title="测试标题", artist="测试UP主")
    remux_args = calls[-1][0]
    assert remux_args[0] == "ffmpeg"
    for expected in ("-i", str(source), "-vn", "-map", "0:a:0", "-c:a", "copy", "-movflags", "+faststart"):
        assert expected in remux_args
    assert remux_args[remux_args.index("-f") + 1] == "mp4"
    assert remux_args[remux_args.index("-metadata") + 1] == "title=测试标题"
    assert remux_args[-1] == str(target)

    probe = await toolchain.inspect_audio(target)
    assert probe.audio_codec == "aac"
    assert probe.bitrate_kbps == 211
    assert probe.duration_ms == 57887


@pytest.mark.parametrize(
    ("payload", "fragment"),
    [
        (
            {"streams": [{"codec_type": "video", "codec_name": "h264"}, {"codec_type": "audio", "codec_name": "aac"}]},
            "视频流",
        ),
        ({"streams": [{"codec_type": "audio", "codec_name": "mp3"}], "format": {"duration": "1"}}, "不是 AAC"),
        ({"streams": [], "format": {"duration": "1"}}, "缺少音频流"),
    ],
)
async def test_inspect_rejects_invalid_outputs(payload: dict, fragment: str) -> None:
    async def runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
        return 0, json.dumps(payload), ""

    toolchain = SystemMediaToolchain(ffmpeg="ffmpeg", ffprobe="ffprobe", runner=runner)
    with pytest.raises(MediaToolError) as excinfo:
        await toolchain.inspect_audio(Path("x.m4a"))
    assert fragment in excinfo.value.user_message


async def test_remux_failure_surfaces_stderr() -> None:
    async def runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
        return 1, "", "some noise\nCodec not supported in container\n"

    toolchain = SystemMediaToolchain(ffmpeg="ffmpeg", ffprobe="ffprobe", runner=runner)
    with pytest.raises(MediaToolError) as excinfo:
        await toolchain.remux_to_m4a(Path("a"), Path("b"), title="t", artist="u")
    assert "音频封装失败" in excinfo.value.user_message
    assert "Codec not supported" in excinfo.value.user_message


async def test_run_process_timeout_kills_child() -> None:
    with pytest.raises(MediaToolError) as excinfo:
        await run_process(
            [sys.executable, "-c", "import time; time.sleep(5)"], 0.3, None
        )
    assert "执行超时" in excinfo.value.user_message


async def test_run_process_cancel_kills_child() -> None:
    cancel = asyncio.Event()

    async def trigger() -> None:
        await asyncio.sleep(0.15)
        cancel.set()

    asyncio.create_task(trigger())
    with pytest.raises(ExportCancelled):
        await run_process([sys.executable, "-c", "import time; time.sleep(10)"], 5.0, cancel)


@pytest.mark.skipif(not HAS_FFMPEG, reason="本机未安装 ffmpeg/ffprobe")
async def test_real_ffmpeg_remux_and_inspect(tmp_path: Path) -> None:
    source = tmp_path / "source.m4a"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
            "-c:a", "aac", "-b:a", "128k", str(source),
        ],
        check=True,
    )
    target = tmp_path / "out.m4a"
    toolchain = SystemMediaToolchain()
    status = await toolchain.status()
    assert status.ready is True
    await toolchain.remux_to_m4a(source, target, title="标题", artist="UP主")
    probe = await toolchain.inspect_audio(target)
    assert probe.audio_codec == "aac"
    assert probe.duration_ms is not None and 900 <= probe.duration_ms <= 1100
    assert probe.bitrate_kbps is not None and probe.bitrate_kbps > 0


async def test_mux_to_mp4_builds_copy_command_and_hvc1_tag() -> None:
    calls: list[tuple[list[str], float, asyncio.Event | None]] = []

    async def runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
        calls.append((args, timeout, cancel))
        program = Path(args[0]).name
        if program == "ffmpeg":
            target = Path(args[-1])
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"MP4-DATA")
            return 0, "", ""
        if program == "ffprobe":
            payload = {
                "streams": [
                    {"codec_type": "video", "codec_name": "h264", "bit_rate": "3455000"},
                    {"codec_type": "audio", "codec_name": "aac", "bit_rate": "211000"},
                ],
                "format": {"duration": "57.887", "bit_rate": "3666000"},
            }
            return 0, json.dumps(payload), ""
        raise AssertionError(f"unexpected args {args}")

    toolchain = SystemMediaToolchain(ffmpeg="ffmpeg", ffprobe="ffprobe", runner=runner)
    video = Path("tmp/v.m4s")
    audio = Path("tmp/a.m4s")
    target = Path("out/result.mp4.part")

    await toolchain.mux_to_mp4(
        video, audio, target, title="测试标题", artist="测试UP主", video_codec="avc"
    )
    args, timeout, _ = calls[-1]
    assert args[0] == "ffmpeg"
    assert args[1:3] == ["-y", "-hide_banner"]
    assert args.count("-i") == 2
    assert args[args.index("-i") + 1] == str(video)
    assert args[args.index("-map") + 1] == "0:v:0"
    assert args[args.index("-map", args.index("-map") + 1) + 1] == "1:a:0"
    assert args[args.index("-c") + 1] == "copy"
    assert "-tag:v" not in args
    assert args[args.index("-movflags") + 1] == "+faststart"
    assert args[args.index("-metadata") + 1] == "title=测试标题"
    assert args[args.index("-metadata", args.index("-metadata") + 1) + 1] == "artist=测试UP主"
    assert args[-1] == str(target)
    assert timeout == 300.0

    await toolchain.mux_to_mp4(
        video, audio, target, title="t", artist="u", video_codec="hevc"
    )
    hevc_args = calls[-1][0]
    assert hevc_args[hevc_args.index("-tag:v") + 1] == "hvc1"

    probe = await toolchain.inspect_mp4(target, expected_duration_ms=57887)
    assert probe.video_codec == "h264"
    assert probe.audio_codec == "aac"
    assert probe.bitrate_kbps == 3666
    assert probe.duration_ms == 57887


async def test_mux_failure_surfaces_stderr() -> None:
    async def runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
        return 1, "", "some noise\nInvalid data found\n"

    toolchain = SystemMediaToolchain(ffmpeg="ffmpeg", ffprobe="ffprobe", runner=runner)
    with pytest.raises(MediaToolError) as excinfo:
        await toolchain.mux_to_mp4(
            Path("v"), Path("a"), Path("b"), title="t", artist="u", video_codec="avc"
        )
    assert "视频合并失败" in excinfo.value.user_message
    assert "Invalid data found" in excinfo.value.user_message


@pytest.mark.parametrize(
    ("payload", "fragment"),
    [
        (
            {"streams": [{"codec_type": "audio", "codec_name": "aac"}], "format": {"duration": "10"}},
            "缺少视频流",
        ),
        (
            {
                "streams": [
                    {"codec_type": "video", "codec_name": "h264"},
                    {"codec_type": "video", "codec_name": "h264"},
                    {"codec_type": "audio", "codec_name": "aac"},
                ],
                "format": {"duration": "10"},
            },
            "多个视频流",
        ),
        (
            {"streams": [{"codec_type": "video", "codec_name": "h264"}], "format": {"duration": "10"}},
            "缺少音频流",
        ),
        (
            {
                "streams": [
                    {"codec_type": "video", "codec_name": "h264"},
                    {"codec_type": "audio", "codec_name": "mp3"},
                ],
                "format": {"duration": "10"},
            },
            "不是 AAC",
        ),
        (
            {
                "streams": [
                    {"codec_type": "video", "codec_name": "av1"},
                    {"codec_type": "audio", "codec_name": "aac"},
                ],
                "format": {"duration": "10"},
            },
            "不是 H.264 或 HEVC",
        ),
        (
            {
                "streams": [
                    {"codec_type": "video", "codec_name": "hevc"},
                    {"codec_type": "audio", "codec_name": "aac"},
                ],
                "format": {"duration": "12.5"},
            },
            "时长与原视频不一致",
        ),
    ],
)
async def test_inspect_mp4_rejects_invalid_outputs(payload: dict, fragment: str) -> None:
    async def runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
        return 0, json.dumps(payload), ""

    toolchain = SystemMediaToolchain(ffmpeg="ffmpeg", ffprobe="ffprobe", runner=runner)
    with pytest.raises(MediaToolError) as excinfo:
        await toolchain.inspect_mp4(Path("x.mp4"), expected_duration_ms=10000)
    assert fragment in excinfo.value.user_message


async def test_inspect_mp4_accepts_hevc_within_tolerance() -> None:
    payload = {
        "streams": [
            {"codec_type": "video", "codec_name": "hevc"},
            {"codec_type": "audio", "codec_name": "aac"},
        ],
        "format": {"duration": "10.9", "bit_rate": "2000000"},
    }

    async def runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
        return 0, json.dumps(payload), ""

    toolchain = SystemMediaToolchain(ffmpeg="ffmpeg", ffprobe="ffprobe", runner=runner)
    probe = await toolchain.inspect_mp4(Path("x.mp4"), expected_duration_ms=10000)
    assert probe.video_codec == "hevc"
    assert probe.duration_ms == 10900


@pytest.mark.skipif(not HAS_FFMPEG, reason="本机未安装 ffmpeg/ffprobe")
async def test_real_ffmpeg_mux_and_inspect_mp4(tmp_path: Path) -> None:
    video_src = tmp_path / "v.mp4"
    audio_src = tmp_path / "a.m4a"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc=size=320x240:rate=25:duration=1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(video_src),
        ],
        check=True,
    )
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
            "-c:a", "aac", "-b:a", "128k", str(audio_src),
        ],
        check=True,
    )
    target = tmp_path / "out.mp4"
    toolchain = SystemMediaToolchain()
    await toolchain.mux_to_mp4(
        video_src, audio_src, target, title="标题", artist="UP主", video_codec="avc"
    )
    probe = await toolchain.inspect_mp4(target, expected_duration_ms=1000)
    assert probe.video_codec == "h264"
    assert probe.audio_codec == "aac"
    assert probe.duration_ms is not None and 900 <= probe.duration_ms <= 1100


@pytest.fixture(autouse=True)
def _clean_tool_env(monkeypatch) -> None:
    for name in (
        "MAGIC_FETCH_FFMPEG",
        "MUSIC_FETCH_FFMPEG",
        "MAGIC_FETCH_FFPROBE",
        "MUSIC_FETCH_FFPROBE",
    ):
        monkeypatch.delenv(name, raising=False)


async def _version_runner(args: list[str], timeout: float, cancel: asyncio.Event | None):
    if args[1] != "-version":
        raise AssertionError(f"unexpected args {args}")
    if "ffprobe" in Path(args[0]).name:
        return 0, "ffprobe version 9.1-full_build\nbuilt with gcc\n", ""
    return 0, "ffmpeg version 9.1-full_build\nbuilt with gcc\n", ""


def _touch(path: Path) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x")
    return str(path)


def _write_runtime(data_dir: Path, payload) -> None:
    data_dir.mkdir(parents=True, exist_ok=True)
    (data_dir / "runtime.json").write_text(json.dumps(payload), encoding="utf-8")


async def test_status_uses_managed_paths_from_runtime_json(tmp_path: Path, monkeypatch) -> None:
    data_dir = tmp_path / "data"
    managed_ffmpeg = _touch(data_dir / "tools" / "ffmpeg" / "9.1" / "ffmpeg.exe")
    managed_ffprobe = _touch(data_dir / "tools" / "ffmpeg" / "9.1" / "ffprobe.exe")
    _write_runtime(data_dir, {"managed_ffmpeg": managed_ffmpeg, "managed_ffprobe": managed_ffprobe})
    monkeypatch.setattr("magic_fetch.video.tools.shutil.which", lambda name: f"C:/path/{name}.exe")

    toolchain = SystemMediaToolchain(data_dir=data_dir, runner=_version_runner)
    status = await toolchain.status()

    assert status.ready is True
    assert status.ffmpeg_path == managed_ffmpeg and status.ffmpeg_source == "managed"
    assert status.ffprobe_path == managed_ffprobe and status.ffprobe_source == "managed"
    assert status.ffmpeg_version == "ffmpeg version 9.1-full_build"
    assert status.ffprobe_version == "ffprobe version 9.1-full_build"
    assert status.message is None


async def test_env_and_constructor_override_managed_path(tmp_path: Path, monkeypatch) -> None:
    data_dir = tmp_path / "data"
    managed_ffmpeg = _touch(data_dir / "tools" / "ffmpeg" / "9.1" / "ffmpeg.exe")
    managed_ffprobe = _touch(data_dir / "tools" / "ffmpeg" / "9.1" / "ffprobe.exe")
    _write_runtime(data_dir, {"managed_ffmpeg": managed_ffmpeg, "managed_ffprobe": managed_ffprobe})
    monkeypatch.setenv("MAGIC_FETCH_FFMPEG", "env-ffmpeg.exe")

    toolchain = SystemMediaToolchain(data_dir=data_dir, runner=_version_runner)
    status = await toolchain.status()
    assert status.ffmpeg_path == "env-ffmpeg.exe" and status.ffmpeg_source == "env"
    assert status.ffprobe_path == managed_ffprobe and status.ffprobe_source == "managed"

    explicit = SystemMediaToolchain(
        ffmpeg="explicit-ffmpeg.exe",
        ffprobe="explicit-ffprobe.exe",
        data_dir=data_dir,
        runner=_version_runner,
    )
    status = await explicit.status()
    assert status.ffmpeg_path == "explicit-ffmpeg.exe" and status.ffmpeg_source == "env"
    assert status.ffprobe_path == "explicit-ffprobe.exe" and status.ffprobe_source == "env"


async def test_status_picks_up_managed_path_written_after_construction(
    tmp_path: Path, monkeypatch
) -> None:
    data_dir = tmp_path / "data"
    monkeypatch.setattr("magic_fetch.video.tools.shutil.which", lambda name: f"C:/path/{name}.exe")
    toolchain = SystemMediaToolchain(data_dir=data_dir, runner=_version_runner)

    status = await toolchain.status()
    assert status.ffmpeg_source == "path" and status.ffprobe_source == "path"
    assert status.ffmpeg_path == "C:/path/ffmpeg.exe"

    managed_ffmpeg = _touch(data_dir / "tools" / "ffmpeg" / "9.1" / "ffmpeg.exe")
    managed_ffprobe = _touch(data_dir / "tools" / "ffmpeg" / "9.1" / "ffprobe.exe")
    _write_runtime(data_dir, {"managed_ffmpeg": managed_ffmpeg, "managed_ffprobe": managed_ffprobe})

    status = await toolchain.status()
    assert status.ffmpeg_source == "managed" and status.ffmpeg_path == managed_ffmpeg
    assert status.ffprobe_source == "managed" and status.ffprobe_path == managed_ffprobe

    # 托管目录被删除/凭据清空后回落到 PATH
    _write_runtime(data_dir, {"managed_ffmpeg": None, "managed_ffprobe": None})
    status = await toolchain.status()
    assert status.ffmpeg_source == "path" and status.ffmpeg_path == "C:/path/ffmpeg.exe"


async def test_malformed_or_missing_managed_files_fall_back(tmp_path: Path, monkeypatch) -> None:
    data_dir = tmp_path / "data"
    data_dir.mkdir(parents=True)
    (data_dir / "runtime.json").write_text("not json", encoding="utf-8")
    monkeypatch.setattr("magic_fetch.video.tools.shutil.which", lambda name: f"C:/path/{name}.exe")

    toolchain = SystemMediaToolchain(data_dir=data_dir, runner=_version_runner)
    status = await toolchain.status()
    assert status.ffmpeg_source == "path" and status.ffprobe_source == "path"

    _write_runtime(
        data_dir,
        {"managed_ffmpeg": str(data_dir / "missing" / "ffmpeg.exe"), "managed_ffprobe": 123},
    )
    status = await toolchain.status()
    assert status.ffmpeg_source == "path" and status.ffprobe_source == "path"
