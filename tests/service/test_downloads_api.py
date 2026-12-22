import time
from pathlib import Path

import httpx
import pytest
from fastapi.testclient import TestClient

from music_fetch.config import AppConfig
from music_fetch.download.manager import DownloadManager
from music_fetch.library.repository import Repository
from music_fetch.service.app import create_app
from music_fetch.service.pending_tracks import PendingTrackStore
from music_fetch.sources.registry import SourceRegistry
from music_fetch.streaming.proxy import StreamProxy
from tests.helpers import FakeSource, make_track
from tests.http_helpers import make_response

TOKEN = "test-token"
HEADERS = {"X-Music-Fetch-Token": TOKEN}


def build_client(tmp_path: Path, sources, stream_handler=None, download_handler=None) -> TestClient:
    config = AppConfig(data_dir=tmp_path / "data", token=TOKEN)
    repository = Repository(config.db_path)
    registry = SourceRegistry()
    for source in sources:
        registry.register(source)
    store = PendingTrackStore()
    proxy = StreamProxy(
        repository,
        registry,
        pending_store=store,
        transport=httpx.MockTransport(stream_handler or (lambda r: make_response(404))),
    )
    manager = DownloadManager(
        repository,
        registry,
        config,
        pending_store=store,
        transport=httpx.MockTransport(
            download_handler or (lambda r: make_response(200, content=b"AUDIO"))
        ),
    )
    app = create_app(
        config,
        registry=registry,
        repository=repository,
        stream_proxy=proxy,
        download_manager=manager,
        pending_store=store,
    )
    return TestClient(app)


def test_stream_endpoint_auth_range_and_head(tmp_path: Path) -> None:
    def stream_handler(request: httpx.Request) -> httpx.Response:
        if request.headers.get("range") == "bytes=0-3":
            return make_response(
                206,
                content=b"ABCD",
                headers={"content-type": "audio/mpeg", "content-range": "bytes 0-3/9"},
            )
        return make_response(
            200, content=b"ABCDEFGHI", headers={"content-type": "audio/mpeg"}
        )

    source = FakeSource(
        "fake", "Fake", tracks=[make_track("fake", "1", title="晴天")],
        stream_url="https://cdn.test/a.mp3",
    )
    with build_client(tmp_path, [source], stream_handler=stream_handler) as client:
        track_id = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"][0]["id"]

        assert client.get(f"/api/stream/{track_id}").status_code == 401

        response = client.get(f"/api/stream/{track_id}", headers=HEADERS)
        assert response.status_code == 200
        assert response.content == b"ABCDEFGHI"
        assert response.headers["content-type"] == "audio/mpeg"

        via_query = client.get(f"/api/stream/{track_id}", params={"token": TOKEN})
        assert via_query.status_code == 200 and via_query.content == b"ABCDEFGHI"

        ranged = client.get(
            f"/api/stream/{track_id}", headers={**HEADERS, "Range": "bytes=0-3"}
        )
        assert ranged.status_code == 206
        assert ranged.content == b"ABCD"
        assert ranged.headers["content-range"] == "bytes 0-3/9"

        head = client.head(f"/api/stream/{track_id}", headers=HEADERS)
        assert head.status_code == 200
        assert head.content == b""
        assert head.headers["accept-ranges"] == "bytes"


def test_download_flow_and_delete_file(tmp_path: Path) -> None:
    audio = b"FAKE-MP3-DATA" * 20
    source = FakeSource(
        "fake", "Fake",
        tracks=[
            make_track("fake", "1", title="晴天", artist="周杰伦"),
            make_track("fake", "2", title="VIP", downloadable=False, unavailable_reason="VIP 内容不支持下载"),
        ],
        download_url="https://cdn.test/song.mp3",
    )
    with build_client(
        tmp_path, [source], download_handler=lambda r: make_response(200, content=audio)
    ) as client:
        items = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"]
        downloadable_id = next(item["id"] for item in items if item["downloadable"])
        blocked_id = next(item["id"] for item in items if not item["downloadable"])

        blocked = client.post("/api/downloads", json={"track_ids": [blocked_id]}, headers=HEADERS)
        assert blocked.status_code == 409
        assert blocked.json()["error"]["code"] == "TRACK_NOT_DOWNLOADABLE"

        created = client.post("/api/downloads", json={"track_ids": [downloadable_id]}, headers=HEADERS)
        assert created.status_code == 200
        task = created.json()["tasks"][0]
        assert task["status"] == "pending"

        deadline = time.time() + 5
        current = task
        while time.time() < deadline:
            listed = client.get("/api/downloads", headers=HEADERS).json()["items"]
            current = next(item for item in listed if item["id"] == task["id"])
            if current["status"] in ("done", "failed"):
                break
            time.sleep(0.02)
        assert current["status"] == "done", current
        file_path = Path(current["file_path"])
        assert file_path.read_bytes() == audio
        assert current["received_bytes"] == len(audio)

        active = client.get("/api/downloads", params={"active": 1}, headers=HEADERS).json()
        assert active["items"] == []

        # 历史只展示在线试听过的曲目：模拟该曲目在线试听过
        client.app.state.ctx.repository.mark_track_played(downloadable_id)
        library = client.get("/api/library", params={"status": "downloaded"}, headers=HEADERS).json()
        assert library["total"] == 1
        assert library["items"][0]["downloaded"] is True
        assert library["items"][0]["local_path"] == str(file_path)

        # 已完成任务不可取消/重试
        assert client.post(f"/api/downloads/{task['id']}/cancel", headers=HEADERS).status_code == 409
        assert client.post(f"/api/downloads/{task['id']}/retry", headers=HEADERS).status_code == 409
        assert client.post("/api/downloads/9999/retry", headers=HEADERS).status_code == 404

        removed = client.delete(f"/api/tracks/{downloadable_id}/file", headers=HEADERS)
        assert removed.status_code == 200 and removed.json() == {"removed": True}
        assert not file_path.exists()

        library = client.get("/api/library", headers=HEADERS).json()
        updated = next(item for item in library["items"] if item["id"] == downloadable_id)
        assert updated["downloaded"] is False
        assert updated["local_path"] is None

        again = client.delete(f"/api/tracks/{downloadable_id}/file", headers=HEADERS)
        assert again.status_code == 404
        assert again.json()["error"]["code"] == "FILE_NOT_FOUND"
        missing_track = client.delete("/api/tracks/9999/file", headers=HEADERS)
        assert missing_track.status_code == 404
        assert missing_track.json()["error"]["code"] == "TRACK_NOT_FOUND"


def test_delete_file_after_download_dir_changed(tmp_path: Path) -> None:
    audio = b"FAKE-MP3-DATA" * 4
    source = FakeSource(
        "fake", "Fake",
        tracks=[make_track("fake", "1", title="晴天", artist="周杰伦")],
        download_url="https://cdn.test/song.mp3",
    )
    with build_client(
        tmp_path, [source], download_handler=lambda r: make_response(200, content=audio)
    ) as client:
        items = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"]
        track_id = items[0]["id"]
        created = client.post("/api/downloads", json={"track_ids": [track_id]}, headers=HEADERS)
        task = created.json()["tasks"][0]
        deadline = time.time() + 5
        while time.time() < deadline:
            listed = client.get("/api/downloads", headers=HEADERS).json()["items"]
            current = next(item for item in listed if item["id"] == task["id"])
            if current["status"] in ("done", "failed"):
                break
            time.sleep(0.02)
        assert current["status"] == "done", current
        file_path = Path(current["file_path"])
        assert file_path.exists()

        new_dir = tmp_path / "new-downloads"
        updated = client.put(
            "/api/settings", json={"download_dir": str(new_dir)}, headers=HEADERS
        )
        assert updated.status_code == 200

        removed = client.delete(f"/api/tracks/{track_id}/file", headers=HEADERS)
        assert removed.status_code == 200 and removed.json() == {"removed": True}
        assert not file_path.exists()
        client.app.state.ctx.repository.mark_track_played(track_id)
        library = client.get("/api/library", headers=HEADERS).json()
        track = next(item for item in library["items"] if item["id"] == track_id)
        assert track["downloaded"] is False
        assert track["local_path"] is None
