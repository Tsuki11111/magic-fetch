import httpx
import pytest

from magic_fetch.domain.errors import (
    SourceRequestError,
    SourceTimeoutError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import Track
from magic_fetch.sources.audius import AudiusSource

AUDIUS_SEARCH_RESPONSE = {
    "data": [
        {
            "id": "YmJWK",
            "title": "kirbytape mix vol. 13",
            "duration": 1690,
            "is_streamable": True,
            "is_stream_gated": False,
            "is_downloadable": True,
            "is_download_gated": False,
            "permalink": "/omgkirbyDAO/kirbytape-mix-vol-13",
            "artwork": {"150x150": "https://img/150.jpg", "480x480": "https://img/480.jpg"},
            "user": {"name": "omgkirby", "handle": "omgkirbyDAO"},
        },
        {
            "id": "abc123",
            "title": "VIP only",
            "duration": "bad-duration",
            "is_streamable": True,
            "is_downloadable": False,
            "user": {"name": "someone"},
        },
        {
            "id": "gated1",
            "title": "Gated track",
            "is_streamable": True,
            "is_stream_gated": True,
            "is_downloadable": True,
            "user": {"handle": "handle_only"},
        },
    ]
}


def make_source(handler, **attrs) -> AudiusSource:
    source = AudiusSource(transport=httpx.MockTransport(handler))
    source.min_interval = 0
    source.max_retries = 0
    for key, value in attrs.items():
        setattr(source, key, value)
    return source


async def test_search_maps_fields_and_flags() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["query"] = dict(request.url.params)
        return httpx.Response(200, json=AUDIUS_SEARCH_RESPONSE)

    source = make_source(handler)
    tracks = await source.search("lofi", limit=3)
    await source.aclose()

    assert seen["url"].startswith("https://api.audius.co/v1/tracks/search")
    assert seen["query"]["query"] == "lofi"
    assert seen["query"]["limit"] == "3"

    first, second, third = tracks
    assert first.source == "audius"
    assert first.source_track_id == "YmJWK"
    assert first.title == "kirbytape mix vol. 13"
    assert first.artist == "omgkirby"
    assert first.duration_ms == 1690 * 1000
    assert first.cover_url == "https://img/480.jpg"
    assert first.playable is True and first.downloadable is True
    assert first.unavailable_reason is None
    assert first.source_url == "https://audius.co/omgkirbyDAO/kirbytape-mix-vol-13"

    # 不可下载但可播：标出原因
    assert second.playable is True
    assert second.downloadable is False
    assert second.unavailable_reason == "作者未开放下载"
    assert second.duration_ms is None

    # 被门控：不可播，也不能下
    assert third.playable is False
    assert third.downloadable is False
    assert third.artist == "handle_only"


async def test_resolve_stream_and_download() -> None:
    source = make_source(lambda request: httpx.Response(500))
    track = Track(
        source="audius",
        source_track_id="YmJWK",
        title="t",
        playable=True,
        downloadable=True,
        extra={"track_id": "YmJWK"},
    )
    stream = await source.resolve_stream(track)
    assert stream.url == "https://api.audius.co/v1/tracks/YmJWK/stream?app_name=magic-fetch"
    assert stream.media_type == "audio/mpeg"

    download = await source.resolve_download(track)
    assert download.url == stream.url
    assert download.file_ext == "mp3"
    await source.aclose()


async def test_resolve_rejects_unavailable_tracks() -> None:
    source = make_source(lambda request: httpx.Response(500))
    not_playable = Track(source="audius", source_track_id="x", title="t", playable=False,
                         unavailable_reason="该曲目暂不可播放")
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(not_playable)

    not_downloadable = Track(source="audius", source_track_id="x", title="t", playable=True,
                             downloadable=False, unavailable_reason="作者未开放下载")
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(not_downloadable)
    await source.aclose()


async def test_http_errors_are_converted() -> None:
    source = make_source(lambda request: httpx.Response(503))
    with pytest.raises(SourceRequestError):
        await source.search("x", limit=1)
    await source.aclose()

    def timeout_handler(request: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("timeout", request=request)

    timeout_source = make_source(timeout_handler)
    with pytest.raises(SourceTimeoutError):
        await timeout_source.search("x", limit=1)
    await timeout_source.aclose()


async def test_parse_error_on_unexpected_payload() -> None:
    source = make_source(lambda request: httpx.Response(200, json={"unexpected": True}))
    from magic_fetch.domain.errors import SourceParseError

    with pytest.raises(SourceParseError):
        await source.search("x", limit=1)
    await source.aclose()
