from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from magic_fetch.config import AppConfig
from magic_fetch.domain.errors import SourceTimeoutError
from magic_fetch.library.repository import Repository
from magic_fetch.sources.registry import SourceRegistry
from magic_fetch.service.app import create_app
from magic_fetch.service.pending_tracks import PENDING_ID_BASE
from tests.helpers import FakeSource, make_track

TOKEN = "test-token"
HEADERS = {"X-Magic-Fetch-Token": TOKEN}


@pytest.fixture
def client_factory(tmp_path: Path):
    def _factory(sources, **kwargs):
        registry = SourceRegistry()
        for source in sources:
            registry.register(source)
        config = AppConfig(data_dir=tmp_path / "data", token=TOKEN)
        app = create_app(config, registry=registry, **kwargs)
        return TestClient(app)

    return _factory


def test_health_needs_no_token(client_factory) -> None:
    with client_factory([]) as client:
        response = client.get("/api/health")
    assert response.status_code == 200
    body = response.json()
    assert body["status"] == "ok"
    assert body["version"]


def test_other_endpoints_require_token(client_factory) -> None:
    with client_factory([]) as client:
        assert client.get("/api/sources").status_code == 401
        assert client.get("/api/sources").json()["error"]["code"] == "UNAUTHORIZED"
        assert client.get("/api/sources", headers={"X-Magic-Fetch-Token": "wrong"}).status_code == 401
        assert client.get("/api/sources", headers=HEADERS).status_code == 200


def test_search_isolates_source_failure_and_does_not_persist(client_factory) -> None:
    good = FakeSource("good", "Good", tracks=[make_track("good", "1", title="晴天")])
    bad = FakeSource("bad", "Bad", error=SourceTimeoutError("请求音源超时，请稍后重试"))
    with client_factory([good, bad], per_source_timeout=0.5) as client:
        response = client.get("/api/search", params={"q": "晴天", "limit": 5}, headers=HEADERS)
        assert response.status_code == 200
        body = response.json()
        assert [item["title"] for item in body["items"]] == ["晴天"]
        # v1.6：搜索结果不落库，返回待定会话临时 ID（负区间）
        assert body["items"][0]["id"] < 0
        assert body["items"][0]["downloaded"] is False
        assert body["failures"] == [{"source": "bad", "message": "请求音源超时，请稍后重试"}]

        # 搜索不写入 tracks，也不进入历史
        ctx = client.app.state.ctx
        assert ctx.repository.list_tracks()[1] == 0
        library = client.get("/api/library", headers=HEADERS).json()
        assert library["total"] == 0

        # 重复搜索不产生重复行
        client.get("/api/search", params={"q": "晴天"}, headers=HEADERS)
        assert ctx.repository.list_tracks()[1] == 0

        # sources 过滤参数
        filtered = client.get(
            "/api/search", params={"q": "晴天", "sources": "good"}, headers=HEADERS
        ).json()
        assert filtered["failures"] == []
        assert len(filtered["items"]) == 1


def test_source_toggle_affects_search(client_factory) -> None:
    good = FakeSource("good", "Good", tracks=[make_track("good", "1")])
    bad = FakeSource("bad", "Bad", error=SourceTimeoutError("超时"))
    with client_factory([good, bad]) as client:
        response = client.patch("/api/sources/bad", json={"enabled": False}, headers=HEADERS)
        assert response.status_code == 200
        assert response.json()["enabled"] is False

        sources = client.get("/api/sources", headers=HEADERS).json()
        assert {item["name"]: item["enabled"] for item in sources} == {
            "good": True,
            "bad": False,
        }

        result = client.get("/api/search", params={"q": "x"}, headers=HEADERS).json()
        assert result["failures"] == []
        assert bad.search_calls == []
        assert good.search_calls == [("x", 20)]

        missing = client.patch("/api/sources/nope", json={"enabled": True}, headers=HEADERS)
        assert missing.status_code == 404
        assert missing.json()["error"]["code"] == "SOURCE_NOT_FOUND"


def test_library_filters_and_download_status(client_factory, tmp_path: Path) -> None:
    tracks = [
        make_track("good", "1", title="晴天", artist="周杰伦"),
        make_track("good", "2", title="稻香", artist="周杰伦"),
        make_track("good", "3", title="Lofi", artist="DJ"),
    ]
    good = FakeSource("good", "Good", tracks=tracks)
    with client_factory([good]) as client:
        searched = client.get("/api/search", params={"q": "周杰伦"}, headers=HEADERS).json()
        ctx = client.app.state.ctx
        repository = ctx.repository
        # 历史只展示在线试听过的曲目：把搜索结果按原 ID 落库并写入不同的最近试听时间
        played_at_by_title = {
            "晴天": "2026-12-22T03:00:00+00:00",
            "稻香": "2026-12-22T02:00:00+00:00",
            "Lofi": "2026-12-22T01:00:00+00:00",
        }
        for item in searched["items"]:
            record = ctx.pending_store.persist(item["id"], repository)
            assert record is not None and record.id == item["id"]
            repository.mark_track_played(record.id, played_at_by_title[record.title])

        all_items = client.get("/api/library", headers=HEADERS).json()
        assert all_items["total"] == 3
        # 按最近试听时间倒序
        assert [item["title"] for item in all_items["items"]] == ["晴天", "稻香", "Lofi"]

        by_query = client.get("/api/library", params={"q": "晴天"}, headers=HEADERS).json()
        assert by_query["total"] == 1 and by_query["items"][0]["title"] == "晴天"

        by_source = client.get("/api/library", params={"source": "good"}, headers=HEADERS).json()
        assert by_source["total"] == 3

        # 通过仓储模拟一个已完成下载
        records, _ = repository.list_tracks()
        track_id = next(item.id for item in records if item.title == "晴天")
        file_path = tmp_path / "晴天.mp3"
        file_path.write_bytes(b"audio")
        task = repository.create_download(track_id)
        repository.update_download(task.id, status="done", file_path=str(file_path))

        downloaded = client.get(
            "/api/library", params={"status": "downloaded"}, headers=HEADERS
        ).json()
        assert downloaded["total"] == 1
        assert downloaded["items"][0]["downloaded"] is True
        assert downloaded["items"][0]["download_status"] == "done"
        assert downloaded["items"][0]["local_path"] == str(file_path)

        not_downloaded = client.get(
            "/api/library", params={"status": "not_downloaded"}, headers=HEADERS
        ).json()
        assert not_downloaded["total"] == 2

        paged = client.get(
            "/api/library", params={"page": 1, "page_size": 2}, headers=HEADERS
        ).json()
        assert paged["total"] == 3 and len(paged["items"]) == 2


def test_settings_get_and_update(client_factory, tmp_path: Path) -> None:
    with client_factory([]) as client:
        initial = client.get("/api/settings", headers=HEADERS).json()
        assert initial["data_dir"] == str((tmp_path / "data").resolve())
        assert initial["download_dir"].endswith("downloads")

        target = tmp_path / "my-music"
        updated = client.put(
            "/api/settings", json={"download_dir": str(target)}, headers=HEADERS
        )
        assert updated.status_code == 200
        assert updated.json()["download_dir"] == str(target.resolve())
        assert target.is_dir()

        fetched = client.get("/api/settings", headers=HEADERS).json()
        assert fetched["download_dir"] == str(target.resolve())

        empty = client.put("/api/settings", json={"download_dir": "   "}, headers=HEADERS)
        assert empty.status_code == 400
        assert empty.json()["error"]["code"] == "INVALID_REQUEST" or empty.json()["error"]["code"] == "INVALID_DOWNLOAD_DIR"

        blocking_file = tmp_path / "a-file"
        blocking_file.write_text("x", encoding="utf-8")
        invalid = client.put(
            "/api/settings", json={"download_dir": str(blocking_file)}, headers=HEADERS
        )
        assert invalid.status_code == 400
        assert invalid.json()["error"]["code"] == "INVALID_DOWNLOAD_DIR"


def test_restart_pending_ids_do_not_collide_with_persisted_negative_tracks(
    client_factory, tmp_path
) -> None:
    # 模拟上一会话：待定曲目试听/下载后按负临时 ID 落库
    repo = Repository(tmp_path / "data" / "music.db")
    repo.initialize()
    old_id = PENDING_ID_BASE - 1
    repo.insert_track_with_id(old_id, make_track("good", "old", title="旧待定曲目"))

    source = FakeSource("good", "Good", tracks=[make_track("good", "new", title="新曲目")])
    with client_factory([source]) as client:
        items = client.get("/api/search", params={"q": "x", "limit": 5}, headers=HEADERS).json()["items"]
    assert len(items) == 1
    assert items[0]["title"] == "新曲目"
    # 重启后的临时 ID 从已落库的最小负 ID 之下继续分配，不撞旧曲目也不误标已下载
    assert items[0]["id"] == old_id - 1
    assert items[0]["downloaded"] is False


def test_validation_and_not_found_error_envelopes(client_factory) -> None:
    with client_factory([]) as client:
        bad_body = client.patch(
            "/api/sources/good", json={"enabled": "not-a-bool"}, headers=HEADERS
        )
        assert bad_body.status_code == 422
        assert bad_body.json()["error"]["code"] == "INVALID_REQUEST"

        missing = client.get("/api/does-not-exist", headers=HEADERS)
        assert missing.status_code == 404
        assert missing.json()["error"]["code"] == "NOT_FOUND"
