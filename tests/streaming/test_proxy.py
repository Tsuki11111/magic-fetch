from pathlib import Path

import httpx
import pytest

from magic_fetch.config import AppConfig
from magic_fetch.domain.models import StreamInfo, Track
from magic_fetch.library.repository import Repository
from magic_fetch.service.errors import ApiError
from magic_fetch.sources.registry import SourceRegistry
from magic_fetch.streaming.proxy import StreamProxy
from tests.helpers import FakeSource, make_track
from tests.http_helpers import make_response


class CountingSource(FakeSource):
    def __init__(self, *args, stream_urls: list[str], stream_headers: dict[str, str] | None = None, **kwargs):
        super().__init__(*args, **kwargs)
        self._stream_urls = list(stream_urls)
        self._stream_headers = stream_headers or {}
        self.resolve_calls = 0

    async def resolve_stream(self, track: Track) -> StreamInfo:
        self.resolve_calls += 1
        url = self._stream_urls[min(self.resolve_calls - 1, len(self._stream_urls) - 1)]
        return StreamInfo(url=url, headers=dict(self._stream_headers), media_type="audio/mpeg")


def make_proxy(tmp_path: Path, source, handler):
    config = AppConfig(data_dir=tmp_path / "data", token="t")
    config.ensure_directories()
    repository = Repository(config.db_path)
    repository.initialize()
    registry = SourceRegistry()
    registry.register(source)
    proxy = StreamProxy(repository, registry, transport=httpx.MockTransport(handler))
    return repository, proxy


async def collect(body) -> bytes:
    chunks = []
    async for chunk in body:
        chunks.append(chunk)
    return b"".join(chunks)


async def test_open_stream_forwards_range_and_adapter_headers(tmp_path: Path) -> None:
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["headers"] = dict(request.headers)
        if request.headers.get("range") == "bytes=0-3":
            return make_response(
                206,
                content=b"ABCD",
                headers={
                    "content-type": "audio/mpeg",
                    "content-range": "bytes 0-3/10",
                    "content-length": "4",
                    "accept-ranges": "bytes",
                },
            )
        return make_response(200, content=b"ABCDEFGHIJ", headers={"content-type": "audio/mpeg"})

    source = CountingSource(
        "fake", "Fake", stream_urls=["https://cdn.test/song.mp3"],
        stream_headers={"Referer": "https://site.test/"},
    )
    repository, proxy = make_proxy(tmp_path, source, handler)
    track = repository.upsert_tracks([make_track("fake", "1")])[0]

    handle = await proxy.open_stream(track.id, range_header="bytes=0-3")
    assert handle.status_code == 206
    assert handle.headers["Content-Range"] == "bytes 0-3/10"
    assert handle.headers["Content-Type"] == "audio/mpeg"
    assert handle.headers["Content-Length"] == "4"
    assert handle.headers["Accept-Ranges"] == "bytes"
    assert handle.headers["Cache-Control"] == "no-store"
    assert await collect(handle.body) == b"ABCD"
    assert captured["headers"]["referer"] == "https://site.test/"
    assert captured["headers"]["range"] == "bytes=0-3"
    assert captured["headers"]["accept-encoding"] == "identity"
    await proxy.aclose()


async def test_head_returns_headers_without_body(tmp_path: Path) -> None:
    handler = lambda request: make_response(
        200, content=b"DATA", headers={"content-type": "audio/mpeg", "content-length": "4"}
    )
    source = CountingSource("fake", "Fake", stream_urls=["https://cdn.test/song.mp3"])
    repository, proxy = make_proxy(tmp_path, source, handler)
    track = repository.upsert_tracks([make_track("fake", "1")])[0]
    handle = await proxy.open_stream(track.id, method="HEAD")
    assert handle.status_code == 200
    assert handle.body is None
    assert handle.headers["Content-Length"] == "4"
    await proxy.aclose()


async def test_redirect_is_followed(tmp_path: Path) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/redirect":
            return make_response(302, headers={"location": "https://cdn.test/final"})
        return make_response(200, content=b"FINAL")

    source = CountingSource("fake", "Fake", stream_urls=["https://cdn.test/redirect"])
    repository, proxy = make_proxy(tmp_path, source, handler)
    track = repository.upsert_tracks([make_track("fake", "1")])[0]
    handle = await proxy.open_stream(track.id)
    assert handle.status_code == 200
    assert await collect(handle.body) == b"FINAL"
    await proxy.aclose()


async def test_expired_url_is_re_resolved_once(tmp_path: Path) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "cdn.test" and request.url.path == "/old":
            return make_response(403)
        return make_response(200, content=b"NEW")

    source = CountingSource(
        "fake", "Fake", stream_urls=["https://cdn.test/old", "https://cdn.test/new"]
    )
    repository, proxy = make_proxy(tmp_path, source, handler)
    track = repository.upsert_tracks([make_track("fake", "1")])[0]
    handle = await proxy.open_stream(track.id)
    assert handle.status_code == 200
    assert await collect(handle.body) == b"NEW"
    assert source.resolve_calls == 2
    await proxy.aclose()


async def test_stream_info_is_cached(tmp_path: Path) -> None:
    handler = lambda request: make_response(200, content=b"OK")
    source = CountingSource("fake", "Fake", stream_urls=["https://cdn.test/song.mp3"])
    repository, proxy = make_proxy(tmp_path, source, handler)
    track = repository.upsert_tracks([make_track("fake", "1")])[0]

    for _ in range(2):
        handle = await proxy.open_stream(track.id)
        assert await collect(handle.body) == b"OK"
    assert source.resolve_calls == 1
    await proxy.aclose()


async def test_missing_or_unplayable_track_raises(tmp_path: Path) -> None:
    handler = lambda request: make_response(200, content=b"OK")
    source = CountingSource("fake", "Fake", stream_urls=["https://cdn.test/song.mp3"])
    repository, proxy = make_proxy(tmp_path, source, handler)
    with pytest.raises(ApiError) as missing:
        await proxy.open_stream(12345)
    assert missing.value.status_code == 404 and missing.value.code == "TRACK_NOT_FOUND"

    track = repository.upsert_tracks(
        [make_track("fake", "1", playable=False, unavailable_reason="VIP 内容不支持试听")]
    )[0]
    with pytest.raises(ApiError) as unplayable:
        await proxy.open_stream(track.id)
    assert unplayable.value.status_code == 409
    assert unplayable.value.code == "TRACK_NOT_PLAYABLE"
    await proxy.aclose()


async def test_upstream_failure_raises_502(tmp_path: Path) -> None:
    handler = lambda request: make_response(500)
    source = CountingSource("fake", "Fake", stream_urls=["https://cdn.test/song.mp3"])
    repository, proxy = make_proxy(tmp_path, source, handler)
    track = repository.upsert_tracks([make_track("fake", "1")])[0]
    with pytest.raises(ApiError) as error:
        await proxy.open_stream(track.id)
    assert error.value.status_code == 502 and error.value.code == "STREAM_UNAVAILABLE"
    await proxy.aclose()
