import asyncio
from pathlib import Path

import httpx
import pytest

from magic_fetch.config import AppConfig
from magic_fetch.domain.models import DownloadStatus
from magic_fetch.download.manager import DownloadManager
from magic_fetch.library.repository import Repository
from magic_fetch.service.errors import ApiError
from magic_fetch.sources.registry import SourceRegistry
from tests.helpers import FakeSource, make_track
from tests.http_helpers import make_response


def make_env(tmp_path: Path, source: FakeSource, handler):
    config = AppConfig(data_dir=tmp_path / "data", token="t")
    config.ensure_directories()
    repository = Repository(config.db_path)
    repository.initialize()
    registry = SourceRegistry()
    registry.register(source)
    manager = DownloadManager(
        repository, registry, config, transport=httpx.MockTransport(handler), chunk_size=256
    )
    return config, repository, registry, manager


async def wait_for_status(manager: DownloadManager, download_id: int, statuses: set[str], timeout: float = 3.0):
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while loop.time() < deadline:
        current = manager.get_download(download_id)
        if current is not None and current.status in statuses:
            return current
        await asyncio.sleep(0.02)
    raise AssertionError(f"任务 {download_id} 未进入状态 {statuses}，当前：{manager.get_download(download_id)}")


class SlowStream(httpx.AsyncByteStream):
    def __init__(self, chunks: list[bytes], delay: float = 0.05) -> None:
        self._chunks = chunks
        self._delay = delay

    async def __aiter__(self):
        for chunk in self._chunks:
            await asyncio.sleep(self._delay)
            yield chunk


async def test_download_success_and_dedupe(tmp_path: Path) -> None:
    audio = b"ID3" + b"x" * 1000
    source = FakeSource("fake", "Fake", download_url="https://cdn.test/song.mp3")
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        return make_response(200, content=audio, headers={"content-type": "audio/mpeg"})

    config, repository, registry, manager = make_env(tmp_path, source, handler)
    tracks = repository.upsert_tracks([make_track("fake", "1", title="晴天", artist="周杰伦")])
    manager.start()
    try:
        tasks = manager.create_tasks([tracks[0].id])
        assert len(tasks) == 1
        assert tasks[0].status == DownloadStatus.PENDING.value
        done = await wait_for_status(manager, tasks[0].id, {DownloadStatus.DONE.value})
        reused = manager.create_tasks([tracks[0].id])
    finally:
        await manager.stop()

    assert seen["url"] == "https://cdn.test/song.mp3"
    assert done.received_bytes == len(audio)
    path = Path(done.file_path or "")
    assert path.exists() and path.read_bytes() == audio
    assert path.name == "周杰伦 - 晴天 [Fake].mp3"
    assert path.parent == config.default_download_dir
    assert reused[0].id == tasks[0].id
    assert len(repository.list_downloads()) == 1
    assert not list(config.default_download_dir.glob("*.part"))


async def test_non_downloadable_track_is_rejected(tmp_path: Path) -> None:
    source = FakeSource("fake", "Fake")
    config, repository, registry, manager = make_env(
        tmp_path, source, lambda request: make_response(200, content=b"x")
    )
    tracks = repository.upsert_tracks(
        [make_track("fake", "1", downloadable=False, unavailable_reason="作者未开放下载")]
    )
    manager.start()
    try:
        with pytest.raises(ApiError) as error:
            manager.create_tasks([tracks[0].id])
        assert error.value.status_code == 409
        assert error.value.code == "TRACK_NOT_DOWNLOADABLE"
        with pytest.raises(ApiError) as missing:
            manager.create_tasks([9999])
        assert missing.value.status_code == 404
        assert missing.value.code == "TRACK_NOT_FOUND"
    finally:
        await manager.stop()


async def test_failure_then_retry(tmp_path: Path) -> None:
    state = {"fail": True}

    def handler(request: httpx.Request) -> httpx.Response:
        if state["fail"]:
            return make_response(503)
        return make_response(200, content=b"AUDIO")

    source = FakeSource("fake", "Fake", download_url="https://cdn.test/song.mp3")
    config, repository, registry, manager = make_env(tmp_path, source, handler)
    tracks = repository.upsert_tracks([make_track("fake", "1")])
    manager.start()
    try:
        task = manager.create_tasks([tracks[0].id])[0]
        failed = await wait_for_status(manager, task.id, {DownloadStatus.FAILED.value})
        assert failed.error is not None and "HTTP 503" in failed.error
        assert not list(config.default_download_dir.glob("*.part"))

        state["fail"] = False
        retried = manager.retry(task.id)
        assert retried.status == DownloadStatus.PENDING.value
        done = await wait_for_status(manager, task.id, {DownloadStatus.DONE.value})
        assert Path(done.file_path or "").read_bytes() == b"AUDIO"

        with pytest.raises(ApiError) as error:
            manager.retry(task.id)
        assert error.value.code == "DOWNLOAD_NOT_RETRYABLE"
    finally:
        await manager.stop()


async def test_cancel_pending_and_downloading(tmp_path: Path) -> None:
    source = FakeSource("fake", "Fake", download_url="https://cdn.test/slow.mp3")

    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            stream=SlowStream([b"a" * 100] * 50),
            headers={"content-length": str(5000)},
        )

    config, repository, registry, manager = make_env(tmp_path, source, handler)
    tracks = repository.upsert_tracks([make_track("fake", "1"), make_track("fake", "2")])

    # 未启动 worker 时，pending 任务可直接取消
    pending_task = manager.create_tasks([tracks[0].id])[0]
    assert manager.cancel(pending_task.id).status == DownloadStatus.CANCELLED.value

    manager.start()
    try:
        first = manager.create_tasks([tracks[0].id])[0]
        second = manager.create_tasks([tracks[1].id])[0]
        await wait_for_status(manager, first.id, {DownloadStatus.DOWNLOADING.value})
        # 第二首还在队列中 → 直接取消；第一首下载中 → 打标记，由 worker 停流
        assert manager.cancel(second.id).status == DownloadStatus.CANCELLED.value
        manager.cancel(first.id)
        cancelled = await wait_for_status(manager, first.id, {DownloadStatus.CANCELLED.value})
        assert cancelled.error is None
        assert repository.get_download(second.id).status == DownloadStatus.CANCELLED.value
        assert not list(config.default_download_dir.glob("*.part"))

        with pytest.raises(ApiError) as error:
            manager.cancel(first.id)
        assert error.value.code == "DOWNLOAD_NOT_CANCELLABLE"
        with pytest.raises(ApiError) as missing:
            manager.cancel(9999)
        assert missing.value.status_code == 404
    finally:
        await manager.stop()


async def test_start_recovers_interrupted_download(tmp_path: Path) -> None:
    source = FakeSource("fake", "Fake")
    config, repository, registry, manager = make_env(
        tmp_path, source, lambda request: make_response(200, content=b"OK")
    )
    tracks = repository.upsert_tracks([make_track("fake", "1")])
    stuck = repository.create_download(tracks[0].id)
    repository.update_download(stuck.id, status=DownloadStatus.DOWNLOADING.value)
    manager.start()
    try:
        assert repository.get_download(stuck.id).status == DownloadStatus.FAILED.value
        assert repository.get_download(stuck.id).error == "服务中断，请重试"
    finally:
        await manager.stop()


async def test_file_name_collision_uses_suffix(tmp_path: Path) -> None:
    source = FakeSource("fake", "Fake", download_url="https://cdn.test/song.mp3")
    config, repository, registry, manager = make_env(
        tmp_path, source, lambda request: make_response(200, content=b"DATA")
    )
    tracks = repository.upsert_tracks(
        [make_track("fake", "1", title="同名", artist="歌手"), make_track("fake", "2", title="同名", artist="歌手")]
    )
    manager.start()
    try:
        first = manager.create_tasks([tracks[0].id])[0]
        done1 = await wait_for_status(manager, first.id, {DownloadStatus.DONE.value})
        second = manager.create_tasks([tracks[1].id])[0]
        done2 = await wait_for_status(manager, second.id, {DownloadStatus.DONE.value})
    finally:
        await manager.stop()
    assert Path(done1.file_path or "").name == "歌手 - 同名 [Fake].mp3"
    assert Path(done2.file_path or "").name == "歌手 - 同名 [Fake] (2).mp3"
