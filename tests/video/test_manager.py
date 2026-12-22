from __future__ import annotations

import asyncio
from pathlib import Path

import httpx
import pytest

from music_fetch.config import AppConfig
from music_fetch.domain.errors import MediaToolError, VideoUnavailableError
from music_fetch.library.repository import Repository
from music_fetch.service.errors import ApiError
from music_fetch.video.downloader import MediaStreamDownloader
from music_fetch.video.manager import VideoExportManager
from music_fetch.video.models import (
    BiliAudioStream,
    PlaylistEntry,
    ResolvedPlaylist,
    ResolvedVideo,
)
from music_fetch.video.url import VideoUrlNormalizer
from tests.video.fakes import (
    AUDIO_BYTES,
    AUDIO_URL,
    VIDEO_BYTES,
    VIDEO_URL,
    FakeResolver,
    FakeToolchain,
    SlowStream,
    audio_handler,
    make_resolved,
    make_video_stream,
    media_handler,
)


class Env:
    def __init__(
        self,
        root: Path,
        *,
        resolver=None,
        toolchain=None,
        handler=None,
        max_retries: int = 2,
        chunk_size: int = 16,
    ) -> None:
        self.config = AppConfig(data_dir=root / "data", token="t")
        self.config.ensure_directories()
        self.repository = Repository(self.config.db_path)
        self.repository.initialize()
        self.normalizer = VideoUrlNormalizer()
        self.resolver = resolver or FakeResolver(make_resolved())
        self.toolchain = toolchain or FakeToolchain()
        self.downloader = MediaStreamDownloader(
            transport=httpx.MockTransport(handler or audio_handler()),
            chunk_size=chunk_size,
            min_interval=0,
            max_retries=max_retries,
        )
        self.manager = VideoExportManager(
            self.repository,
            self.config,
            self.normalizer,
            self.resolver,
            self.toolchain,
            self.downloader,
        )

    @property
    def temp_root(self) -> Path:
        return self.config.data_dir / "tmp" / "video-export"

    @property
    def downloads_dir(self) -> Path:
        return self.config.default_download_dir

    async def aclose(self) -> None:
        await self.manager.stop()
        await self.normalizer.aclose()


@pytest.fixture
async def make_env(tmp_path: Path):
    envs: list[Env] = []

    def factory(name: str = "a", **kwargs) -> Env:
        env = Env(tmp_path / name, **kwargs)
        envs.append(env)
        return env

    yield factory
    for env in envs:
        await env.aclose()


async def wait_status(manager: VideoExportManager, export_id: int, statuses: set[str], timeout: float = 5.0):
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while loop.time() < deadline:
        current = manager.get_export(export_id)
        if current is not None and current.status in statuses:
            return current
        await asyncio.sleep(0.02)
    raise AssertionError(
        f"任务 {export_id} 未进入状态 {statuses}，当前：{manager.get_export(export_id)}"
    )


async def test_full_export_flow_creates_m4a_and_cleans_temp(make_env) -> None:
    requests: list[httpx.Request] = []
    env = make_env(handler=audio_handler(requests))
    env.manager.start()
    task = await env.manager.create_export("https://www.bilibili.com/video/BV1h7C1z6E3c?spm_id_from=1")
    assert task.status == "pending"
    assert task.bvid == "BV1h7C1z6E3c"
    assert task.source_url == "https://www.bilibili.com/video/BV1h7C1z6E3c"

    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    assert done.title == "测试视频"
    assert done.uploader == "测试UP主"
    assert done.duration_ms == 57887
    assert done.audio_bitrate_kbps == 211
    assert done.file_size == done.total_bytes == done.received_bytes

    path = Path(done.file_path or "")
    assert path.exists()
    assert path.name == "测试UP主 - 测试视频 [B站].m4a"
    assert path.parent == env.downloads_dir
    assert path.read_bytes() == b"M4A:" + AUDIO_BYTES
    assert done.file_size == path.stat().st_size

    assert requests and requests[0].headers["referer"] == "https://www.bilibili.com/"
    assert requests[0].headers["user-agent"] == "TestUA"
    assert requests[0].headers["accept-encoding"] == "identity"
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []
    assert list(env.downloads_dir.iterdir()) == [path]

    assert env.manager.list_exports(active_only=True) == []
    listed = env.manager.list_exports()
    assert len(listed) == 1 and listed[0].id == task.id and listed[0].status == "done"

    # 同一链接再次导出：复用已完成任务，不重复解析/下载
    again = await env.manager.create_export("BV1h7C1z6E3c")
    assert again.id == task.id and again.status == "done"
    assert len(env.resolver.calls) == 1
    assert len(list(env.downloads_dir.iterdir())) == 1


async def test_invalid_url_and_missing_ffmpeg_raise_api_errors(make_env) -> None:
    env = make_env("invalid")
    with pytest.raises(ApiError) as excinfo:
        await env.manager.create_export("https://example.com/video/BV1h7C1z6E3c")
    assert excinfo.value.status_code == 400
    assert excinfo.value.code == "INVALID_VIDEO_URL"

    no_ffmpeg = make_env("no-ffmpeg", toolchain=FakeToolchain(ready=False))
    with pytest.raises(ApiError) as excinfo:
        await no_ffmpeg.manager.create_export("BV1h7C1z6E3c")
    assert excinfo.value.status_code == 409
    assert excinfo.value.code == "FFMPEG_NOT_AVAILABLE"
    assert "未检测到 ffmpeg" in excinfo.value.message


async def test_download_failure_cleans_up_and_retry_succeeds(make_env) -> None:
    state = {"fail": True, "requests": 0}

    def handler(request: httpx.Request) -> httpx.Response:
        state["requests"] += 1
        if state["fail"]:
            return httpx.Response(403, request=request)
        return httpx.Response(200, content=AUDIO_BYTES, request=request)

    env = make_env(handler=handler)
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    failed = await wait_status(env.manager, task.id, {"failed"})
    assert "HTTP 403" in (failed.error or "")
    assert list(env.downloads_dir.iterdir()) == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []

    state["fail"] = False
    retried = env.manager.retry(task.id)
    assert retried.status == "pending" and retried.error is None
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    assert Path(done.file_path or "").exists()

    with pytest.raises(ApiError) as excinfo:
        env.manager.retry(task.id)
    assert excinfo.value.status_code == 409 and excinfo.value.code == "VIDEO_EXPORT_NOT_RETRYABLE"
    with pytest.raises(ApiError) as excinfo:
        env.manager.cancel(task.id)
    assert excinfo.value.status_code == 409 and excinfo.value.code == "VIDEO_EXPORT_NOT_CANCELLABLE"
    with pytest.raises(ApiError) as excinfo:
        env.manager.retry(9999)
    assert excinfo.value.status_code == 404 and excinfo.value.code == "VIDEO_EXPORT_NOT_FOUND"


async def test_retryable_download_errors_retry_up_to_limit(make_env) -> None:
    attempts = {"count": 0}

    def handler(request: httpx.Request) -> httpx.Response:
        attempts["count"] += 1
        if attempts["count"] <= 2:
            return httpx.Response(503, request=request)
        return httpx.Response(200, content=AUDIO_BYTES, request=request)

    env = make_env(handler=handler)
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    assert attempts["count"] == 3


async def test_disallowed_audio_host_is_rejected(make_env) -> None:
    requests: list[httpx.Request] = []
    resolver = FakeResolver(make_resolved(audio_url="https://evil.example.com/audio.m4s"))
    env = make_env(resolver=resolver, handler=audio_handler(requests))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    failed = await wait_status(env.manager, task.id, {"failed"})
    assert "域名" in (failed.error or "")
    assert requests == []


async def test_mountaintoys_edge_audio_host_is_allowed(make_env) -> None:
    requests: list[httpx.Request] = []
    url = "https://xy120x222x159x49xy.edge.mountaintoys.cn:8082/v1/resource/audio.m4s"
    resolver = FakeResolver(make_resolved(audio_url=url))
    env = make_env(resolver=resolver, handler=audio_handler(requests))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    assert [str(request.url) for request in requests] == [url]


async def test_falls_back_to_allowed_stream_when_best_host_is_untrusted(make_env) -> None:
    requests: list[httpx.Request] = []
    allowed_url = "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/audio-low.m4s"
    blocked_url = "https://xy120x222x159x49xy.edge.untrusted.example.com/m4s/audio-high.m4s"
    base = make_resolved(audio_url=allowed_url, bitrate_kbps=102)
    resolved = ResolvedVideo(
        info=base.info,
        audio_streams=(
            BiliAudioStream(url=blocked_url, bitrate_kbps=201, filesize=len(AUDIO_BYTES)),
            base.audio_streams[0],
        ),
    )
    env = make_env(resolver=FakeResolver(resolved), handler=audio_handler(requests))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    assert done.audio_bitrate_kbps == 102
    assert [str(request.url) for request in requests] == [allowed_url]


async def test_cancel_pending_and_retry_after_cancel(make_env) -> None:
    env = make_env()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    cancelled = env.manager.cancel(task.id)
    assert cancelled.status == "cancelled"
    env.manager.start()
    await asyncio.sleep(0.05)
    current = env.manager.get_export(task.id)
    assert current is not None and current.status == "cancelled"
    assert env.resolver.calls == []

    retried = env.manager.retry(task.id)
    assert retried.status == "pending"
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error


async def test_cancel_during_download_cleans_partial_files(make_env) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200, stream=SlowStream(), headers={"content-length": "8000"}, request=request
        )

    env = make_env(handler=handler)
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    loop = asyncio.get_running_loop()
    deadline = loop.time() + 3
    while loop.time() < deadline:
        current = env.manager.get_export(task.id)
        if current is not None and current.status == "downloading" and current.received_bytes > 0:
            break
        await asyncio.sleep(0.01)
    else:
        raise AssertionError(f"任务未进入下载中：{env.manager.get_export(task.id)}")

    env.manager.cancel(task.id)
    cancelled = await wait_status(env.manager, task.id, {"cancelled"})
    assert cancelled.error is None
    assert list(env.downloads_dir.iterdir()) == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []


async def test_cancel_during_transcoding_cleans_part_file(make_env) -> None:
    env = make_env(toolchain=FakeToolchain(delay=2.0))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    await wait_status(env.manager, task.id, {"transcoding"})
    env.manager.cancel(task.id)
    cancelled = await wait_status(env.manager, task.id, {"cancelled"}, timeout=1.0)
    assert cancelled.status == "cancelled"
    assert list(env.downloads_dir.iterdir()) == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []


@pytest.mark.parametrize(
    ("toolchain_kwargs", "fragment"),
    [
        ({"remux_error": MediaToolError("音频封装失败：boom")}, "音频封装失败：boom"),
        ({"inspect_error": MediaToolError("导出文件校验失败：产物仍包含视频流")}, "产物仍包含视频流"),
    ],
)
async def test_toolchain_failures_mark_failed_and_clean_files(make_env, toolchain_kwargs, fragment) -> None:
    env = make_env(toolchain=FakeToolchain(**toolchain_kwargs))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    failed = await wait_status(env.manager, task.id, {"failed"})
    assert fragment in (failed.error or "")
    assert list(env.downloads_dir.iterdir()) == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []


async def test_resolver_error_marks_failed(make_env) -> None:
    env = make_env(resolver=FakeResolver(error=VideoUnavailableError("视频不存在或已失效")))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    failed = await wait_status(env.manager, task.id, {"failed"})
    assert failed.error == "视频不存在或已失效"
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []


async def test_startup_recovery_marks_interrupted_failed_and_requeues_pending(make_env) -> None:
    env = make_env()
    interrupted = env.repository.create_video_export(
        "https://www.bilibili.com/video/BV1h7C1z6E3c", "BV1h7C1z6E3c", 1
    )
    env.repository.update_video_export(interrupted.id, status="downloading", received_bytes=10)
    pending = env.repository.create_video_export(
        "https://www.bilibili.com/video/BV1h7C1z6E3c", "BV1h7C1z6E3c", 1
    )
    stale = env.temp_root / "999" / "audio.m4s.part"
    stale.parent.mkdir(parents=True, exist_ok=True)
    stale.write_bytes(b"stale")

    env.manager.start()
    recovered = env.manager.get_export(interrupted.id)
    assert recovered is not None and recovered.status == "failed"
    assert recovered.error == "服务中断，请重试"
    assert not stale.parent.exists()

    done = await wait_status(env.manager, pending.id, {"done", "failed"})
    assert done.status == "done", done.error


async def test_delete_file_after_download_dir_changed(make_env, tmp_path: Path) -> None:
    env = make_env()
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    path = Path(done.file_path or "")
    assert path.exists()

    env.manager.delete_file(task.id)
    assert not path.exists()
    record = env.manager.get_export(task.id)
    assert record is not None and record.status == "done"
    assert record.file_path is None and record.file_size is None
    with pytest.raises(ApiError) as excinfo:
        env.manager.delete_file(task.id)
    assert excinfo.value.code == "FILE_NOT_FOUND"

    # 更改下载目录后，旧目录里的导出文件仍可删除
    env.repository.set_setting("download_dir", str(tmp_path / "new-downloads"))
    outside = tmp_path / "outside.m4a"
    outside.write_bytes(b"X")
    foreign = env.repository.create_video_export(
        "https://www.bilibili.com/video/BV1h7C1z6E9z", None, 1
    )
    env.repository.update_video_export(
        foreign.id, status="done", file_path=str(outside), file_size=1
    )
    env.manager.delete_file(foreign.id)
    assert not outside.exists()
    updated = env.manager.get_export(foreign.id)
    assert updated is not None and updated.file_path is None and updated.file_size is None


async def test_filename_is_sanitized_and_respects_download_dir_setting(make_env, tmp_path: Path) -> None:
    custom = tmp_path / "custom-downloads"
    resolver = FakeResolver(
        make_resolved(title="标题/带:非法*字符?<>|", uploader="UP/主")
    )
    env = make_env(resolver=resolver)
    env.repository.set_setting("download_dir", str(custom))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    path = Path(done.file_path or "")
    assert path.exists()
    assert path.parent == custom
    assert path.name.endswith(".m4a")
    for char in '/:*?<>|':
        assert char not in path.name
    assert path.resolve().is_relative_to(custom.resolve())
    assert list(env.downloads_dir.iterdir()) == []


def _playlist(*urls: str, kind: str = "parts") -> ResolvedPlaylist:
    entries = []
    for index, url in enumerate(urls, start=1):
        bvid = url.split("/video/")[-1].split("?")[0] if "/video/" in url else None
        page = index if kind == "parts" else 1
        entries.append(PlaylistEntry(bvid=bvid, page=page, url=url))
    return ResolvedPlaylist(
        kind,
        "多 P 视频" if kind == "parts" else "测试合集",
        "测试UP主",
        None,
        tuple(entries),
    )


async def test_mp4_full_flow_downloads_two_streams_muxes_and_cleans_temp(make_env) -> None:
    requests: list[httpx.Request] = []
    resolved = make_resolved(video_streams=(make_video_stream(),))
    env = make_env(resolver=FakeResolver(resolved), handler=media_handler(requests))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c", format="mp4")
    assert task.format == "mp4" and task.status == "pending"

    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    assert done.format == "mp4"
    assert done.video_codec == "avc"
    assert done.video_width == 1080 and done.video_height == 1920
    assert done.video_bitrate_kbps == 3455
    assert done.audio_bitrate_kbps == 211
    path = Path(done.file_path or "")
    assert path.exists()
    assert path.name == "测试UP主 - 测试视频 [B站].mp4"
    assert path.parent == env.downloads_dir
    assert path.read_bytes() == b"MP4:" + VIDEO_BYTES + b"+" + AUDIO_BYTES
    assert done.file_size == path.stat().st_size

    assert [str(request.url) for request in requests] == [VIDEO_URL, AUDIO_URL]
    assert requests[0].headers["referer"] == "https://www.bilibili.com/"
    assert requests[0].headers["user-agent"] == "TestUA"
    assert len(env.toolchain.mux_calls) == 1
    mux_call = env.toolchain.mux_calls[0]
    assert mux_call["video"].name == "video.m4s" and mux_call["audio"].name == "audio.m4s"
    assert mux_call["target"].name.endswith(".mp4.part")
    assert mux_call["title"] == "测试视频" and mux_call["artist"] == "测试UP主"
    assert mux_call["video_codec"] == "avc"
    assert env.toolchain.inspect_mp4_calls[-1]["expected_duration_ms"] == 57887
    assert env.toolchain.remux_calls == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []
    assert list(env.downloads_dir.iterdir()) == [path]
    assert env.manager.list_exports(active_only=True) == []


async def test_mp4_stream_selection_falls_back_to_allowed_hosts(make_env) -> None:
    requests: list[httpx.Request] = []
    blocked_video = make_video_stream(
        url="https://evil.example.com/video-high.m4s", width=2160, height=3840, bitrate_kbps=9000
    )
    allowed_video = make_video_stream()
    blocked_audio = BiliAudioStream(
        url="https://evil.example.com/audio-high.m4s", bitrate_kbps=300, filesize=100
    )
    base = make_resolved(audio_url=AUDIO_URL, bitrate_kbps=211)
    resolved = ResolvedVideo(
        info=base.info,
        audio_streams=(blocked_audio, base.audio_streams[0]),
        video_streams=(blocked_video, allowed_video),
    )
    env = make_env(resolver=FakeResolver(resolved), handler=media_handler(requests))
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c", format="mp4")
    done = await wait_status(env.manager, task.id, {"done", "failed"})
    assert done.status == "done", done.error
    assert done.video_width == 1080 and done.video_bitrate_kbps == 3455
    assert done.audio_bitrate_kbps == 211
    assert [str(request.url) for request in requests] == [VIDEO_URL, AUDIO_URL]


async def test_mp4_stream_validation_failures(make_env) -> None:
    no_video = make_env("no-video", resolver=FakeResolver(make_resolved(video_streams=())))
    no_video.manager.start()
    task = await no_video.manager.create_export("BV1h7C1z6E3c", format="mp4")
    failed = await wait_status(no_video.manager, task.id, {"failed"})
    assert "未找到可导出的视频流" in (failed.error or "")
    assert list(no_video.downloads_dir.iterdir()) == []

    requests: list[httpx.Request] = []
    blocked = make_video_stream(url="https://evil.example.com/video.m4s")
    env = make_env(
        "blocked-video",
        resolver=FakeResolver(make_resolved(video_streams=(blocked,))),
        handler=media_handler(requests),
    )
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c", format="mp4")
    failed = await wait_status(env.manager, task.id, {"failed"})
    assert "视频下载地址不在允许的域名范围内" in (failed.error or "")
    assert requests == []


@pytest.mark.parametrize(
    ("toolchain_kwargs", "fragment"),
    [
        ({"mux_error": MediaToolError("视频合并失败：boom")}, "视频合并失败：boom"),
        ({"inspect_mp4_error": MediaToolError("导出文件校验失败：产物缺少视频流")}, "产物缺少视频流"),
    ],
)
async def test_mp4_mux_or_validation_failure_cleans_files(make_env, toolchain_kwargs, fragment) -> None:
    env = make_env(
        resolver=FakeResolver(make_resolved(video_streams=(make_video_stream(),))),
        toolchain=FakeToolchain(**toolchain_kwargs),
        handler=media_handler(),
    )
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c", format="mp4")
    failed = await wait_status(env.manager, task.id, {"failed"})
    assert fragment in (failed.error or "")
    assert list(env.downloads_dir.iterdir()) == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []


async def test_mp4_download_failure_reports_stream_label_and_cleans(make_env) -> None:
    requests: list[httpx.Request] = []
    env = make_env(
        resolver=FakeResolver(make_resolved(video_streams=(make_video_stream(),))),
        handler=media_handler(requests, video_status=403),
    )
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c", format="mp4")
    failed = await wait_status(env.manager, task.id, {"failed"})
    assert "视频流下载失败（上游 HTTP 403）" in (failed.error or "")
    assert len(requests) == 1
    assert list(env.downloads_dir.iterdir()) == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []


async def test_mp4_and_m4a_reuse_are_independent(make_env) -> None:
    resolved = make_resolved(video_streams=(make_video_stream(),))
    env = make_env(resolver=FakeResolver(resolved), handler=media_handler())
    env.manager.start()
    m4a_task = await env.manager.create_export("BV1h7C1z6E3c")
    m4a_done = await wait_status(env.manager, m4a_task.id, {"done", "failed"})
    assert m4a_done.status == "done", m4a_done.error
    mp4_task = await env.manager.create_export("BV1h7C1z6E3c", format="mp4")
    assert mp4_task.id != m4a_task.id and mp4_task.format == "mp4"
    mp4_done = await wait_status(env.manager, mp4_task.id, {"done", "failed"})
    assert mp4_done.status == "done", mp4_done.error
    assert Path(m4a_done.file_path or "").suffix == ".m4a"
    assert Path(mp4_done.file_path or "").suffix == ".mp4"

    again = await env.manager.create_export("BV1h7C1z6E3c", format="mp4")
    assert again.id == mp4_task.id and again.status == "done"
    again_m4a = await env.manager.create_export("BV1h7C1z6E3c")
    assert again_m4a.id == m4a_task.id


async def test_create_batch_validates_format_and_resolves_playlist(make_env) -> None:
    env = make_env()
    with pytest.raises(ApiError) as excinfo:
        await env.manager.create_batch("BV1h7C1z6E3c", format="m4a")
    assert excinfo.value.status_code == 400
    assert excinfo.value.code == "INVALID_EXPORT_FORMAT"

    with pytest.raises(ApiError) as excinfo:
        await env.manager.create_batch("BV1h7C1z6E3c")
    assert excinfo.value.status_code == 400
    assert excinfo.value.code == "NOT_PLAYLIST"

    too_many = _playlist(
        *[
            f"https://www.bilibili.com/video/BV1bK411W79{index:02d}?p={index}"
            for index in range(1, 52)
        ]
    )
    big_env = make_env("big", resolver=FakeResolver(target_result=too_many))
    with pytest.raises(ApiError) as excinfo:
        await big_env.manager.create_batch("https://www.bilibili.com/video/BV1bK411W797")
    assert excinfo.value.status_code == 422
    assert excinfo.value.code == "VIDEO_BATCH_TOO_LARGE"
    assert "50" in excinfo.value.message

    no_tools = make_env(
        "no-tools",
        toolchain=FakeToolchain(ready=False),
        resolver=FakeResolver(
            target_result=_playlist("https://www.bilibili.com/video/BV1bK411W797?p=1")
        ),
    )
    with pytest.raises(ApiError) as excinfo:
        await no_tools.manager.create_batch("https://www.bilibili.com/video/BV1bK411W797")
    assert excinfo.value.code == "FFMPEG_NOT_AVAILABLE"


async def test_create_batch_creates_ordered_tasks_and_cancels(make_env) -> None:
    urls = (
        "https://www.bilibili.com/video/BV1bK411W797?p=1",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
        "https://www.bilibili.com/video/BV1bK411W797?p=3",
    )
    env = make_env(resolver=FakeResolver(target_result=_playlist(*urls)), handler=media_handler())
    batch_id, items = await env.manager.create_batch("https://www.bilibili.com/video/BV1bK411W797")
    assert batch_id is not None
    assert [item.batch_index for item in items] == [1, 2, 3]
    assert all(item.format == "mp4" and item.batch_id == batch_id for item in items)
    assert [item.page for item in items] == [1, 2, 3]
    assert [item.source_url for item in items] == list(urls)

    cancelled = env.manager.cancel_batch(batch_id)
    assert [item.status for item in cancelled] == ["cancelled", "cancelled", "cancelled"]
    with pytest.raises(ApiError) as excinfo:
        env.manager.cancel_batch("missing")
    assert excinfo.value.status_code == 404 and excinfo.value.code == "BATCH_NOT_FOUND"

    env.manager.start()
    await asyncio.sleep(0.1)
    assert env.resolver.calls == []
    assert env.manager.list_exports(active_only=True) == []


async def test_create_batch_runs_serially_to_done(make_env) -> None:
    urls = (
        "https://www.bilibili.com/video/BV1bK411W797?p=1",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
    )
    resolved = make_resolved(video_streams=(make_video_stream(),))
    env = make_env(
        resolver=FakeResolver(resolved, target_result=_playlist(*urls)),
        handler=media_handler(),
    )
    env.manager.start()
    batch_id, items = await env.manager.create_batch("https://www.bilibili.com/video/BV1bK411W797")
    assert batch_id is not None
    for item in items:
        done = await wait_status(env.manager, item.id, {"done", "failed"})
        assert done.status == "done", done.error
        assert Path(done.file_path or "").suffix == ".mp4"
        assert done.file_path is not None and Path(done.file_path).exists()
    assert len(env.toolchain.mux_calls) == 2


async def test_cancel_batch_cancels_active_task_and_pending(make_env) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        if "video.m4s" in str(request.url):
            return httpx.Response(
                200, stream=SlowStream(), headers={"content-length": "8000"}, request=request
            )
        return httpx.Response(200, content=AUDIO_BYTES, request=request)

    urls = (
        "https://www.bilibili.com/video/BV1bK411W797?p=1",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
    )
    resolved = make_resolved(video_streams=(make_video_stream(),))
    env = make_env(
        resolver=FakeResolver(resolved, target_result=_playlist(*urls)), handler=handler
    )
    env.manager.start()
    batch_id, items = await env.manager.create_batch("https://www.bilibili.com/video/BV1bK411W797")
    assert batch_id is not None
    loop = asyncio.get_running_loop()
    deadline = loop.time() + 3
    while loop.time() < deadline:
        current = env.manager.get_export(items[0].id)
        if current is not None and current.status == "downloading" and current.received_bytes > 0:
            break
        await asyncio.sleep(0.01)
    else:
        raise AssertionError(f"首个任务未进入下载中：{env.manager.get_export(items[0].id)}")

    env.manager.cancel_batch(batch_id)
    first = await wait_status(env.manager, items[0].id, {"cancelled"}, timeout=2.0)
    assert first.status == "cancelled"
    second = env.manager.get_export(items[1].id)
    assert second is not None and second.status == "cancelled"
    assert list(env.downloads_dir.iterdir()) == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []


async def test_create_batch_reuses_existing_and_returns_null_batch_when_all_reused(
    make_env,
) -> None:
    urls = (
        "https://www.bilibili.com/video/BV1bK411W797?p=1",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
    )
    env = make_env(resolver=FakeResolver(target_result=_playlist(*urls)), handler=media_handler())
    existing_file = env.downloads_dir / "existing.mp4"
    env.downloads_dir.mkdir(parents=True, exist_ok=True)
    existing_file.write_bytes(b"X")
    done = env.repository.create_video_export(urls[0], "BV1bK411W797", 1, format="mp4")
    env.repository.update_video_export(
        done.id, status="done", file_path=str(existing_file), file_size=1
    )
    stale = env.repository.create_video_export(urls[1], "BV1bK411W797", 2, format="mp4")
    env.repository.update_video_export(
        stale.id, status="done", file_path=str(env.downloads_dir / "gone.mp4"), file_size=1
    )

    batch_id, items = await env.manager.create_batch("https://www.bilibili.com/video/BV1bK411W797")
    assert batch_id is not None
    assert items[0].id == done.id and items[0].status == "done"
    assert items[1].id != stale.id and items[1].status == "pending"
    assert items[1].batch_id == batch_id and items[1].batch_index == 1
    assert env.repository.get_video_export(stale.id) is None

    all_reused = make_env("reuse", resolver=FakeResolver(target_result=_playlist(urls[0])))
    one = all_reused.repository.create_video_export(urls[0], "BV1bK411W797", 1, format="mp4")
    file_path = all_reused.downloads_dir / "one.mp4"
    all_reused.downloads_dir.mkdir(parents=True, exist_ok=True)
    file_path.write_bytes(b"X")
    all_reused.repository.update_video_export(
        one.id, status="done", file_path=str(file_path), file_size=1
    )
    batch_id, items = await all_reused.manager.create_batch(
        "https://www.bilibili.com/video/BV1bK411W797"
    )
    assert batch_id is None
    assert [item.id for item in items] == [one.id]


async def test_create_batch_collection_link_uses_collection_entries(make_env) -> None:
    collection = ResolvedPlaylist(
        "collection",
        "测试合集",
        "UP主",
        None,
        (
            PlaylistEntry("BV1iy411i7ab", 1, "https://www.bilibili.com/video/BV1iy411i7ab"),
            PlaylistEntry("BV1bM4m1y7em", 1, "https://www.bilibili.com/video/BV1bM4m1y7em"),
        ),
    )
    env = make_env(resolver=FakeResolver(target_result=collection))
    batch_id, items = await env.manager.create_batch(
        "https://space.bilibili.com/2142762/channel/collectiondetail?sid=3662502"
    )
    assert batch_id is not None
    assert [item.bvid for item in items] == ["BV1iy411i7ab", "BV1bM4m1y7em"]
    assert [item.batch_index for item in items] == [1, 2]
    target = env.resolver.target_calls[-1]
    assert target.canonical_url == "https://space.bilibili.com/2142762/lists/3662502?type=season"

    with pytest.raises(ApiError) as excinfo:
        await env.manager.create_export(
            "https://space.bilibili.com/2142762/channel/collectiondetail?sid=3662502"
        )
    assert excinfo.value.status_code == 400 and excinfo.value.code == "BATCH_REQUIRED"


async def test_delete_export_removes_pending_record_and_skips_worker(make_env) -> None:
    env = make_env()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    env.manager.delete_export(task.id)
    assert env.manager.get_export(task.id) is None
    assert env.manager.list_exports() == []

    env.manager.start()
    await asyncio.sleep(0.05)
    assert env.resolver.calls == []
    assert not env.temp_root.exists() or list(env.temp_root.iterdir()) == []

    with pytest.raises(ApiError) as excinfo:
        env.manager.delete_export(task.id)
    assert excinfo.value.status_code == 404
    assert excinfo.value.code == "VIDEO_EXPORT_NOT_FOUND"


async def test_delete_export_optionally_removes_local_file(make_env) -> None:
    env = make_env()
    env.manager.start()
    first = await env.manager.create_export("BV1h7C1z6E3c")
    done = await wait_status(env.manager, first.id, {"done"})
    file_path = Path(done.file_path or "")
    assert file_path.exists()

    env.manager.delete_export(first.id)
    assert env.manager.get_export(first.id) is None
    assert file_path.exists()

    second = await env.manager.create_export("BV1h7C1z6E3c")
    done2 = await wait_status(env.manager, second.id, {"done"})
    file_path2 = Path(done2.file_path or "")
    assert file_path2.exists() and file_path2 != file_path

    env.manager.delete_export(second.id, delete_file=True)
    assert env.manager.get_export(second.id) is None
    assert not file_path2.exists()


async def test_delete_export_cancels_active_task_and_cleans_files(make_env) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200, stream=SlowStream(), headers={"content-length": "8000"}, request=request
        )

    env = make_env(handler=handler)
    env.manager.start()
    task = await env.manager.create_export("BV1h7C1z6E3c")
    loop = asyncio.get_running_loop()
    deadline = loop.time() + 3
    while loop.time() < deadline:
        current = env.manager.get_export(task.id)
        if current is not None and current.status == "downloading" and current.received_bytes > 0:
            break
        await asyncio.sleep(0.01)
    else:
        raise AssertionError(f"任务未进入下载中：{env.manager.get_export(task.id)}")

    env.manager.delete_export(task.id, delete_file=True)
    assert env.manager.get_export(task.id) is None
    for _ in range(100):
        downloads = list(env.downloads_dir.iterdir()) if env.downloads_dir.exists() else []
        temp = list(env.temp_root.iterdir()) if env.temp_root.exists() else []
        if not downloads and not temp:
            break
        await asyncio.sleep(0.02)
    assert downloads == []
    assert temp == []
    assert env.manager.list_exports() == []


async def test_clear_finished_exports_keeps_active_and_existing_files(make_env, tmp_path: Path) -> None:
    env = make_env()
    repo = env.repository
    failed = repo.create_video_export("https://www.bilibili.com/video/BV1aaaaaaaa", "BV1aaaaaaaa", 1)
    repo.update_video_export(failed.id, status="failed", error="失败")
    cancelled = repo.create_video_export("https://www.bilibili.com/video/BV1bbbbbbbb", "BV1bbbbbbbb", 1)
    repo.update_video_export(cancelled.id, status="cancelled")
    done_no_file = repo.create_video_export("https://www.bilibili.com/video/BV1cccccccc", "BV1cccccccc", 1)
    repo.update_video_export(done_no_file.id, status="done")
    missing_file = repo.create_video_export("https://www.bilibili.com/video/BV1dddddddd", "BV1dddddddd", 1)
    repo.update_video_export(missing_file.id, status="done", file_path=str(tmp_path / "gone.m4a"))
    keep_file = tmp_path / "keep.m4a"
    keep_file.write_bytes(b"KEEP")
    kept = repo.create_video_export("https://www.bilibili.com/video/BV1eeeeeeee", "BV1eeeeeeee", 1)
    repo.update_video_export(kept.id, status="done", file_path=str(keep_file), file_size=4)
    active = repo.create_video_export("https://www.bilibili.com/video/BV1ffffffff", "BV1ffffffff", 1)

    assert env.manager.clear_finished_exports() == 4
    remaining = {item.id for item in env.repository.list_video_exports()}
    assert remaining == {kept.id, active.id}
    assert keep_file.exists()
    assert env.manager.clear_finished_exports() == 0
