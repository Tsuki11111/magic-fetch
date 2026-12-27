import time
from pathlib import Path

import httpx
from fastapi.testclient import TestClient

from magic_fetch.config import AppConfig
from magic_fetch.domain.errors import VideoUnavailableError
from magic_fetch.library.repository import Repository
from magic_fetch.service.app import create_app
from magic_fetch.sources.registry import SourceRegistry
from magic_fetch.video.downloader import MediaStreamDownloader
from magic_fetch.video.manager import VideoExportManager
from magic_fetch.video.models import PlaylistEntry, ResolvedPlaylist
from magic_fetch.video.url import VideoUrlNormalizer
from tests.video.fakes import (
    VIDEO_BYTES,
    FakeResolver,
    FakeToolchain,
    audio_handler,
    make_resolved,
    make_video_stream,
    media_handler,
)

TOKEN = "test-token"
HEADERS = {"X-Magic-Fetch-Token": TOKEN}


def _playlist(*urls: str, kind: str = "parts", title: str = "多 P 测试") -> ResolvedPlaylist:
    entries = tuple(
        PlaylistEntry(bvid="BV1bK411W797", page=index, url=url)
        for index, url in enumerate(urls, start=1)
    )
    return ResolvedPlaylist(
        kind=kind, title=title, uploader="测试UP主", cover_url=None, entries=entries
    )


def build_client(
    tmp_path: Path,
    *,
    resolver=None,
    toolchain=None,
    handler=None,
    normalizer=None,
) -> TestClient:
    config = AppConfig(data_dir=tmp_path / "data", token=TOKEN)
    repository = Repository(config.db_path)
    registry = SourceRegistry()
    normalizer = normalizer or VideoUrlNormalizer()
    resolver = resolver or FakeResolver(make_resolved())
    toolchain = toolchain or FakeToolchain()
    downloader = MediaStreamDownloader(
        transport=httpx.MockTransport(handler or audio_handler()), min_interval=0
    )
    manager = VideoExportManager(repository, config, normalizer, resolver, toolchain, downloader)
    app = create_app(
        config,
        registry=registry,
        repository=repository,
        video_normalizer=normalizer,
        video_resolver=resolver,
        media_toolchain=toolchain,
        video_downloader=downloader,
        video_manager=manager,
    )
    return TestClient(app)


def test_video_tools_requires_token_and_reports_status(tmp_path: Path) -> None:
    with build_client(tmp_path) as client:
        assert client.get("/api/video/tools").status_code == 401
        response = client.get("/api/video/tools", headers=HEADERS)
        assert response.status_code == 200
        body = response.json()
        assert body == {
            "ffmpeg_available": True,
            "ffprobe_available": True,
            "ffmpeg_version": "ffmpeg version test 1.0",
            "message": None,
            "ffprobe_version": None,
            "ffmpeg_path": None,
            "ffprobe_path": None,
            "ffmpeg_source": None,
            "ffprobe_source": None,
        }

    with build_client(tmp_path / "missing", toolchain=FakeToolchain(ready=False)) as client:
        body = client.get("/api/video/tools", headers=HEADERS).json()
        assert body["ffmpeg_available"] is False and body["ffprobe_available"] is False
        assert "未检测到 ffmpeg" in body["message"]


def test_resolve_preview_and_error_envelopes(tmp_path: Path) -> None:
    with build_client(tmp_path) as client:
        response = client.post("/api/video/resolve", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS)
        assert response.status_code == 200
        assert response.json() == {
            "bvid": "BV1h7C1z6E3c",
            "page": 1,
            "url": "https://www.bilibili.com/video/BV1h7C1z6E3c",
            "title": "测试视频",
            "uploader": "测试UP主",
            "duration_ms": 57887,
            "cover_url": "https://i0.hdslb.com/cover.jpg",
            "audio_bitrate_kbps": 211,
            "kind": "single",
            "video_codec": None,
            "video_width": None,
            "video_height": None,
            "video_bitrate_kbps": None,
            "video_filesize": None,
            "entry_count": 0,
            "entries": [],
        }

        bad = client.post("/api/video/resolve", json={"url": "https://example.com/x"}, headers=HEADERS)
        assert bad.status_code == 400
        assert bad.json()["error"]["code"] == "INVALID_VIDEO_URL"

        missing = client.post("/api/video/resolve", json={}, headers=HEADERS)
        assert missing.status_code == 422
        assert missing.json()["error"]["code"] == "INVALID_REQUEST"

        assert client.post("/api/video/resolve", json={"url": "BV1h7C1z6E3c"}).status_code == 401

    unavailable = FakeResolver(error=VideoUnavailableError("视频不存在或已失效"))
    with build_client(tmp_path / "unavailable", resolver=unavailable) as client:
        response = client.post("/api/video/resolve", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS)
        assert response.status_code == 422
        assert response.json()["error"] == {
            "code": "VIDEO_UNAVAILABLE",
            "message": "视频不存在或已失效",
        }


def test_resolve_single_includes_best_video_stream(tmp_path: Path) -> None:
    resolved = make_resolved(video_streams=(make_video_stream(),))
    with build_client(tmp_path, resolver=FakeResolver(target_result=resolved)) as client:
        body = client.post(
            "/api/video/resolve", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS
        ).json()
        assert body["kind"] == "single"
        assert body["video_codec"] == "avc"
        assert body["video_width"] == 1080 and body["video_height"] == 1920
        assert body["video_bitrate_kbps"] == 3455
        assert body["video_filesize"] == len(VIDEO_BYTES)
        assert body["entry_count"] == 0 and body["entries"] == []


def test_resolve_playlist_and_collection(tmp_path: Path) -> None:
    urls = (
        "https://www.bilibili.com/video/BV1bK411W797?p=1",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
    )
    with build_client(tmp_path / "parts", resolver=FakeResolver(target_result=_playlist(*urls))) as client:
        response = client.post("/api/video/resolve", json={"url": "BV1bK411W797"}, headers=HEADERS)
        assert response.status_code == 200
        body = response.json()
        assert body["kind"] == "parts"
        assert body["bvid"] == "" and body["page"] == 1
        assert body["url"] == "https://www.bilibili.com/video/BV1bK411W797"
        assert body["title"] == "多 P 测试" and body["uploader"] == "测试UP主"
        assert body["entry_count"] == 2
        assert body["entries"] == [
            {"bvid": "BV1bK411W797", "page": 1, "url": urls[0]},
            {"bvid": "BV1bK411W797", "page": 2, "url": urls[1]},
        ]

    collection_url = "https://space.bilibili.com/2142762/lists/3662502?type=season"
    collection = _playlist(
        *[f"https://www.bilibili.com/video/BV1bK411W79{index}?p=1" for index in range(3)],
        kind="collection",
        title="合集测试",
    )
    with build_client(
        tmp_path / "collection", resolver=FakeResolver(target_result=collection)
    ) as client:
        response = client.post(
            "/api/video/resolve", json={"url": collection_url}, headers=HEADERS
        )
        assert response.status_code == 200
        body = response.json()
        assert body["kind"] == "collection"
        assert body["url"] == collection_url
        assert body["title"] == "合集测试"
        assert body["entry_count"] == 3
        assert [entry["url"] for entry in body["entries"]] == [
            entry.url for entry in collection.entries
        ]


def test_resolve_batch_too_large_returns_422(tmp_path: Path) -> None:
    big = _playlist(
        *[f"https://www.bilibili.com/video/BV1bK411W79{index}?p={index}" for index in range(1, 52)]
    )
    with build_client(tmp_path, resolver=FakeResolver(target_result=big)) as client:
        response = client.post("/api/video/resolve", json={"url": "BV1bK411W797"}, headers=HEADERS)
        assert response.status_code == 422
        error = response.json()["error"]
        assert error["code"] == "VIDEO_BATCH_TOO_LARGE"
        assert "51" in error["message"] and "50" in error["message"]


def test_export_flow_retry_cancel_delete(tmp_path: Path) -> None:
    with build_client(tmp_path) as client:
        created = client.post(
            "/api/video/exports", json={"url": "https://www.bilibili.com/video/BV1h7C1z6E3c"}, headers=HEADERS
        )
        assert created.status_code == 200
        task = created.json()
        assert task["status"] == "pending"
        assert task["bvid"] == "BV1h7C1z6E3c"

        deadline = time.time() + 5
        current = task
        while time.time() < deadline:
            listed = client.get("/api/video/exports", headers=HEADERS).json()["items"]
            current = next(item for item in listed if item["id"] == task["id"])
            if current["status"] in ("done", "failed"):
                break
            time.sleep(0.02)
        assert current["status"] == "done", current
        file_path = Path(current["file_path"])
        assert file_path.exists()
        assert current["file_size"] == file_path.stat().st_size
        assert current["title"] == "测试视频"

        active = client.get("/api/video/exports", params={"active": 1}, headers=HEADERS).json()
        assert active["items"] == []

        retry = client.post(f"/api/video/exports/{task['id']}/retry", headers=HEADERS)
        assert retry.status_code == 409 and retry.json()["error"]["code"] == "VIDEO_EXPORT_NOT_RETRYABLE"
        cancel = client.post(f"/api/video/exports/{task['id']}/cancel", headers=HEADERS)
        assert cancel.status_code == 409 and cancel.json()["error"]["code"] == "VIDEO_EXPORT_NOT_CANCELLABLE"

        removed = client.delete(f"/api/video/exports/{task['id']}/file", headers=HEADERS)
        assert removed.status_code == 200 and removed.json() == {"removed": True}
        assert not file_path.exists()

        items = client.get("/api/video/exports", headers=HEADERS).json()["items"]
        assert len(items) == 1
        assert items[0]["id"] == task["id"] and items[0]["status"] == "done"
        assert items[0]["file_path"] is None and items[0]["file_size"] is None

        again = client.delete(f"/api/video/exports/{task['id']}/file", headers=HEADERS)
        assert again.status_code == 404 and again.json()["error"]["code"] == "FILE_NOT_FOUND"

        for method, path in (
            ("post", "/api/video/exports/9999/retry"),
            ("post", "/api/video/exports/9999/cancel"),
            ("delete", "/api/video/exports/9999/file"),
        ):
            response = getattr(client, method)(path, headers=HEADERS)
            assert response.status_code == 404
            assert response.json()["error"]["code"] == "VIDEO_EXPORT_NOT_FOUND"


def test_export_validation_and_missing_ffmpeg(tmp_path: Path) -> None:
    with build_client(tmp_path / "nofm", toolchain=FakeToolchain(ready=False)) as client:
        response = client.post("/api/video/exports", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS)
        assert response.status_code == 409
        assert response.json()["error"]["code"] == "FFMPEG_NOT_AVAILABLE"

    with build_client(tmp_path / "bad") as client:
        bad = client.post("/api/video/exports", json={"url": "https://example.com/x"}, headers=HEADERS)
        assert bad.status_code == 400 and bad.json()["error"]["code"] == "INVALID_VIDEO_URL"

        missing = client.post("/api/video/exports", json={}, headers=HEADERS)
        assert missing.status_code == 422 and missing.json()["error"]["code"] == "INVALID_REQUEST"

        assert client.post("/api/video/exports", json={"url": "BV1h7C1z6E3c"}).status_code == 401


def _wait_terminal(client: TestClient, ids: list[int], timeout: float = 5.0) -> dict[int, dict]:
    deadline = time.time() + timeout
    listed: dict[int, dict] = {}
    while time.time() < deadline:
        items = client.get("/api/video/exports", headers=HEADERS).json()["items"]
        listed = {item["id"]: item for item in items}
        if all(listed.get(item_id, {}).get("status") in ("done", "failed", "cancelled") for item_id in ids):
            return listed
        time.sleep(0.02)
    return listed


def test_mp4_export_flow_records_video_metadata(tmp_path: Path) -> None:
    resolved = make_resolved(video_streams=(make_video_stream(),))
    with build_client(
        tmp_path, resolver=FakeResolver(resolved), handler=media_handler()
    ) as client:
        created = client.post(
            "/api/video/exports",
            json={"url": "https://www.bilibili.com/video/BV1h7C1z6E3c", "format": "mp4"},
            headers=HEADERS,
        )
        assert created.status_code == 200
        task = created.json()
        assert task["format"] == "mp4" and task["status"] == "pending"
        assert task["video_codec"] is None

        current = _wait_terminal(client, [task["id"]])[task["id"]]
        assert current["status"] == "done", current
        assert current["format"] == "mp4"
        assert current["video_codec"] == "avc"
        assert current["video_width"] == 1080 and current["video_height"] == 1920
        assert current["video_bitrate_kbps"] == 3455
        assert Path(current["file_path"]).suffix == ".mp4"
        assert Path(current["file_path"]).exists()


def test_export_format_validation_and_collection_requires_batch(tmp_path: Path) -> None:
    with build_client(tmp_path) as client:
        bad = client.post(
            "/api/video/exports", json={"url": "BV1h7C1z6E3c", "format": "wav"}, headers=HEADERS
        )
        assert bad.status_code == 400
        assert bad.json()["error"]["code"] == "INVALID_EXPORT_FORMAT"

        collection = client.post(
            "/api/video/exports",
            json={"url": "https://space.bilibili.com/2142762/lists/3662502"},
            headers=HEADERS,
        )
        assert collection.status_code == 400
        assert collection.json()["error"]["code"] == "BATCH_REQUIRED"


def test_batch_create_runs_serially_to_done(tmp_path: Path) -> None:
    urls = (
        "https://www.bilibili.com/video/BV1bK411W797?p=1",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
    )
    resolved = make_resolved(video_streams=(make_video_stream(),))
    resolver = FakeResolver(resolved, target_result=_playlist(*urls))
    with build_client(tmp_path, resolver=resolver, handler=media_handler()) as client:
        response = client.post(
            "/api/video/exports/batch", json={"url": "BV1bK411W797"}, headers=HEADERS
        )
        assert response.status_code == 200
        body = response.json()
        batch_id = body["batch_id"]
        items = body["items"]
        assert batch_id is not None
        assert [item["batch_index"] for item in items] == [1, 2]
        assert [item["page"] for item in items] == [1, 2]
        assert all(item["format"] == "mp4" and item["batch_id"] == batch_id for item in items)

        listed = _wait_terminal(client, [item["id"] for item in items])
        for item in items:
            assert listed[item["id"]]["status"] == "done", listed[item["id"]]
            assert Path(listed[item["id"]]["file_path"]).suffix == ".mp4"
            assert listed[item["id"]]["video_codec"] == "avc"


def test_batch_cancel_marks_pending_items_and_unknown_batch(tmp_path: Path) -> None:
    urls = (
        "https://www.bilibili.com/video/BV1bK411W797?p=1",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
    )
    resolved = make_resolved(video_streams=(make_video_stream(),))
    resolver = FakeResolver(resolved, target_result=_playlist(*urls))
    # 不进入 with：不触发 lifespan，工作协程未启动，任务保持 pending
    config = AppConfig(data_dir=tmp_path / "data", token=TOKEN)
    config.ensure_directories()
    Repository(config.db_path).initialize()
    client = build_client(tmp_path, resolver=resolver, handler=media_handler())
    response = client.post(
        "/api/video/exports/batch", json={"url": "BV1bK411W797"}, headers=HEADERS
    )
    assert response.status_code == 200
    batch_id = response.json()["batch_id"]
    cancelled = client.post(f"/api/video/exports/batch/{batch_id}/cancel", headers=HEADERS)
    assert cancelled.status_code == 200
    assert [item["status"] for item in cancelled.json()["items"]] == ["cancelled", "cancelled"]

    missing = client.post("/api/video/exports/batch/nope/cancel", headers=HEADERS)
    assert missing.status_code == 404
    assert missing.json()["error"]["code"] == "BATCH_NOT_FOUND"


def test_batch_validation_and_missing_ffmpeg(tmp_path: Path) -> None:
    with build_client(tmp_path / "single") as client:
        not_playlist = client.post(
            "/api/video/exports/batch", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS
        )
        assert not_playlist.status_code == 400
        assert not_playlist.json()["error"]["code"] == "NOT_PLAYLIST"

        bad_format = client.post(
            "/api/video/exports/batch",
            json={"url": "BV1bK411W797", "format": "m4a"},
            headers=HEADERS,
        )
        assert bad_format.status_code == 400
        assert bad_format.json()["error"]["code"] == "INVALID_EXPORT_FORMAT"

        bad_url = client.post(
            "/api/video/exports/batch", json={"url": "https://example.com/x"}, headers=HEADERS
        )
        assert bad_url.status_code == 400
        assert bad_url.json()["error"]["code"] == "INVALID_VIDEO_URL"

    big = _playlist(
        *[f"https://www.bilibili.com/video/BV1bK411W79{index}?p={index}" for index in range(1, 52)]
    )
    with build_client(tmp_path / "big", resolver=FakeResolver(target_result=big)) as client:
        too_large = client.post(
            "/api/video/exports/batch", json={"url": "BV1bK411W797"}, headers=HEADERS
        )
        assert too_large.status_code == 422
        assert too_large.json()["error"]["code"] == "VIDEO_BATCH_TOO_LARGE"

    no_ffmpeg = FakeResolver(
        target_result=_playlist("https://www.bilibili.com/video/BV1bK411W797?p=1")
    )
    with build_client(
        tmp_path / "nofm", resolver=no_ffmpeg, toolchain=FakeToolchain(ready=False)
    ) as client:
        response = client.post(
            "/api/video/exports/batch", json={"url": "BV1bK411W797"}, headers=HEADERS
        )
        assert response.status_code == 409
        assert response.json()["error"]["code"] == "FFMPEG_NOT_AVAILABLE"


def test_delete_export_record_and_cleanup(tmp_path: Path) -> None:
    with build_client(tmp_path) as client:
        created = client.post(
            "/api/video/exports", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS
        ).json()
        done = _wait_terminal(client, [created["id"]])[created["id"]]
        assert done["status"] == "done"
        file_path = Path(done["file_path"])
        assert file_path.exists()

        removed = client.delete(f"/api/video/exports/{created['id']}", headers=HEADERS)
        assert removed.status_code == 200 and removed.json() == {"removed": True}
        assert file_path.exists()
        assert client.get("/api/video/exports", headers=HEADERS).json()["items"] == []

        missing = client.delete(f"/api/video/exports/{created['id']}", headers=HEADERS)
        assert missing.status_code == 404
        assert missing.json()["error"]["code"] == "VIDEO_EXPORT_NOT_FOUND"
        assert client.delete(f"/api/video/exports/{created['id']}").status_code == 401

        again = client.post(
            "/api/video/exports", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS
        ).json()
        again_done = _wait_terminal(client, [again["id"]])[again["id"]]
        again_file = Path(again_done["file_path"])
        assert again_file.exists()
        removed_with_file = client.delete(
            f"/api/video/exports/{again['id']}", params={"delete_file": 1}, headers=HEADERS
        )
        assert removed_with_file.status_code == 200
        assert not again_file.exists()

        third = client.post(
            "/api/video/exports", json={"url": "BV1h7C1z6E3c"}, headers=HEADERS
        ).json()
        third_done = _wait_terminal(client, [third["id"]])[third["id"]]
        third_file = Path(third_done["file_path"])
        client.delete(f"/api/video/exports/{third['id']}/file", headers=HEADERS)
        assert not third_file.exists()

        cleanup = client.post("/api/video/exports/cleanup", headers=HEADERS)
        assert cleanup.status_code == 200 and cleanup.json() == {"removed": 1}
        assert client.get("/api/video/exports", headers=HEADERS).json()["items"] == []
        assert client.post("/api/video/exports/cleanup").status_code == 401


def test_short_link_is_normalized_before_storing(tmp_path: Path) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            302,
            headers={"location": "https://www.bilibili.com/video/BV1h7C1z6E3c?p=2"},
            request=request,
        )

    normalizer = VideoUrlNormalizer(transport=httpx.MockTransport(handler))
    with build_client(tmp_path, normalizer=normalizer) as client:
        created = client.post(
            "/api/video/exports", json={"url": "https://b23.tv/abc"}, headers=HEADERS
        )
        assert created.status_code == 200
        body = created.json()
        assert body["source_url"] == "https://www.bilibili.com/video/BV1h7C1z6E3c?p=2"
        assert body["page"] == 2
        assert body["bvid"] == "BV1h7C1z6E3c"
