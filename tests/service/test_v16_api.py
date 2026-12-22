import sqlite3
import time
from pathlib import Path

import httpx
from fastapi.testclient import TestClient

from magic_fetch.config import AppConfig
from magic_fetch.download.manager import DownloadManager
from magic_fetch.library.repository import Repository
from magic_fetch.service.app import create_app
from magic_fetch.service.pending_tracks import PendingTrackStore
from magic_fetch.sources.registry import SourceRegistry
from magic_fetch.streaming.proxy import StreamProxy
from tests.helpers import FakeSource, make_track
from tests.http_helpers import make_response

TOKEN = "test-token"
HEADERS = {"X-Magic-Fetch-Token": TOKEN}


def build_client(tmp_path: Path, sources, *, stream_handler=None, download_handler=None) -> TestClient:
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


def _played_at(db_path: Path, track_id: int) -> str | None:
    connection = sqlite3.connect(db_path)
    try:
        row = connection.execute("SELECT played_at FROM tracks WHERE id = ?", (track_id,)).fetchone()
    finally:
        connection.close()
    return row[0] if row else None


def test_search_session_endpoints_and_new_search_discards_pending(tmp_path: Path) -> None:
    source = FakeSource(
        "fake",
        "Fake",
        tracks=[make_track("fake", "1", title="晴天"), make_track("fake", "2", title="稻香")],
    )
    with build_client(tmp_path, [source]) as client:
        first = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"]
        assert len(first) == 2 and all(item["id"] < 0 for item in first)
        ctx = client.app.state.ctx
        assert len(ctx.pending_store) == 2

        assert client.delete("/api/search/session").status_code == 401
        cleared = client.delete("/api/search/session", headers=HEADERS)
        assert cleared.status_code == 200 and cleared.json() == {"removed": 2}
        assert client.delete("/api/search/session", headers=HEADERS).json() == {"removed": 0}
        # 会话清空后旧临时 ID 无法试听
        assert client.get(f"/api/stream/{first[0]['id']}", headers=HEADERS).status_code == 404

        # 新搜索覆盖上一轮待定会话（不累积，临时 ID 不复用）
        second = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"]
        assert [item["id"] for item in second] != [item["id"] for item in first]
        assert len(ctx.pending_store) == 2
        third = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"]
        assert len(ctx.pending_store) == 2
        assert third[0]["id"] != second[0]["id"]


def test_online_stream_persists_pending_track_and_records_history(tmp_path: Path) -> None:
    def stream_handler(request: httpx.Request) -> httpx.Response:
        if request.headers.get("range") == "bytes=0-3":
            return make_response(
                206,
                content=b"ABCD",
                headers={"content-type": "audio/mpeg", "content-range": "bytes 0-3/9"},
            )
        return make_response(200, content=b"ABCDEFGHI", headers={"content-type": "audio/mpeg"})

    source = FakeSource(
        "fake",
        "Fake",
        tracks=[make_track("fake", "1", title="晴天")],
        stream_url="https://cdn.test/a.mp3",
    )
    with build_client(tmp_path, [source], stream_handler=stream_handler) as client:
        track_id = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"][0][
            "id"
        ]
        ctx = client.app.state.ctx
        repository = ctx.repository
        assert track_id < 0
        assert repository.list_tracks()[1] == 0

        # HEAD 只探测：不落库、不记历史
        head = client.head(f"/api/stream/{track_id}", headers=HEADERS)
        assert head.status_code == 200
        assert repository.get_track(track_id) is None
        assert len(ctx.pending_store) == 1
        assert client.get("/api/library", headers=HEADERS).json()["total"] == 0

        # GET 成功拉流：按原临时 ID 落库并记录最近试听时间
        response = client.get(f"/api/stream/{track_id}", headers=HEADERS)
        assert response.status_code == 200 and response.content == b"ABCDEFGHI"
        record = repository.get_track(track_id)
        assert record is not None and record.id == track_id
        assert len(ctx.pending_store) == 0
        first_played = _played_at(ctx.config.db_path, track_id)
        assert first_played
        library = client.get("/api/library", headers=HEADERS).json()
        assert library["total"] == 1
        assert library["items"][0]["id"] == track_id
        assert library["items"][0]["title"] == "晴天"

        # 重复试听（Range 续传）只更新时间，历史仍为一条
        repository.mark_track_played(track_id, "2020-01-01T00:00:00+00:00")
        ranged = client.get(
            f"/api/stream/{track_id}", headers={**HEADERS, "Range": "bytes=0-3"}
        )
        assert ranged.status_code == 206 and ranged.content == b"ABCD"
        second_played = _played_at(ctx.config.db_path, track_id)
        assert second_played and second_played != "2020-01-01T00:00:00+00:00"
        assert client.get("/api/library", headers=HEADERS).json()["total"] == 1


def test_failed_online_stream_does_not_persist_or_record_history(tmp_path: Path) -> None:
    source = FakeSource(
        "fake",
        "Fake",
        tracks=[make_track("fake", "1", title="晴天")],
        stream_url="https://cdn.test/fail.mp3",
    )
    handler = lambda request: make_response(500, content=b"error")  # noqa: E731
    with build_client(tmp_path, [source], stream_handler=handler) as client:
        track_id = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"][0][
            "id"
        ]
        ctx = client.app.state.ctx
        failed = client.get(f"/api/stream/{track_id}", headers=HEADERS)
        assert failed.status_code == 502
        assert ctx.repository.get_track(track_id) is None
        assert len(ctx.pending_store) == 1
        assert client.get("/api/library", headers=HEADERS).json()["total"] == 0


def test_download_from_pending_persists_same_id(tmp_path: Path) -> None:
    audio = b"FAKE-MP3-DATA" * 10
    source = FakeSource(
        "fake",
        "Fake",
        tracks=[make_track("fake", "1", title="晴天", artist="周杰伦")],
        download_url="https://cdn.test/song.mp3",
    )
    with build_client(
        tmp_path, [source], download_handler=lambda r: make_response(200, content=audio)
    ) as client:
        track_id = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()["items"][0][
            "id"
        ]
        assert track_id < 0
        created = client.post("/api/downloads", json={"track_ids": [track_id]}, headers=HEADERS)
        assert created.status_code == 200
        task = created.json()["tasks"][0]
        assert task["track_id"] == track_id

        deadline = time.time() + 5
        current = task
        while time.time() < deadline:
            listed = client.get("/api/downloads", headers=HEADERS).json()["items"]
            current = next(item for item in listed if item["id"] == task["id"])
            if current["status"] in ("done", "failed"):
                break
            time.sleep(0.02)
        assert current["status"] == "done", current
        ctx = client.app.state.ctx
        record = ctx.repository.get_track(track_id)
        assert record is not None and record.id == track_id
        # 下载不算在线试听：不进入历史
        assert _played_at(ctx.config.db_path, track_id) is None
        assert client.get("/api/library", headers=HEADERS).json()["total"] == 0
        assert len(ctx.pending_store) == 0


def test_clear_history_endpoint_requires_token_and_cleans_db(tmp_path: Path) -> None:
    with build_client(tmp_path, []) as client:
        ctx = client.app.state.ctx
        repository = ctx.repository
        assert client.delete("/api/library/history").status_code == 401

        a, b, c, d = repository.upsert_tracks(
            [
                make_track("fake", "1", title="已下载已试听"),
                make_track("fake", "2", title="仅试听"),
                make_track("fake", "3", title="下载失败未试听"),
                make_track("fake", "4", title="仅搜索"),
            ]
        )
        file_path = tmp_path / "a.mp3"
        file_path.write_bytes(b"audio")
        done = repository.create_download(a.id)
        repository.update_download(done.id, status="done", file_path=str(file_path))
        failed = repository.create_download(c.id)
        repository.update_download(failed.id, status="failed", error="失败")
        repository.mark_track_played(a.id, "2026-12-22T02:00:00+00:00")
        repository.mark_track_played(b.id, "2026-12-22T01:00:00+00:00")

        response = client.delete("/api/library/history", headers=HEADERS)
        assert response.status_code == 200
        assert response.json() == {"cleared": 2, "removed_tracks": 2}
        assert client.get("/api/library", headers=HEADERS).json() == {"items": [], "total": 0}
        # 本地文件与下载记录保留；有下载记录的曲目保留，仅搜索/仅试听且无下载记录的删除
        assert file_path.exists()
        assert len(repository.list_downloads()) == 2
        assert repository.get_track(a.id) is not None
        assert repository.get_track(c.id) is not None
        assert repository.get_track(b.id) is None
        assert repository.get_track(d.id) is None
        assert client.delete("/api/library/history", headers=HEADERS).json() == {
            "cleared": 0,
            "removed_tracks": 0,
        }
