import httpx
import pytest

from magic_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import Track
from magic_fetch.sources.netease import NeteaseSource

NETEASE_RESPONSE = {
    "code": 200,
    "result": {
        "songCount": 3,
        "songs": [
            {
                "id": 111,
                "name": "晴天",
                "artists": [{"name": "周杰伦"}],
                "album": {"name": "叶惠美"},
                "duration": 269000,
                "fee": 0,
            },
            {
                "id": 222,
                "name": "免费低音质",
                "artists": [{"name": "A"}, {"name": "B"}],
                "album": {"name": "专辑"},
                "duration": 1000,
                "fee": 8,
            },
            {
                "id": 333,
                "name": "VIP 曲目",
                "artists": [{"name": "C"}],
                "album": {"name": "VIP"},
                "duration": 2000,
                "fee": 1,
            },
            {
                "id": 444,
                "name": "未知计费",
                "artists": [],
                "album": {},
                "duration": 2000,
            },
        ],
    },
}


def make_source(handler) -> NeteaseSource:
    source = NeteaseSource(transport=httpx.MockTransport(handler))
    source.min_interval = 0
    source.max_retries = 0
    return source


async def test_search_maps_fields_and_fee_rule() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["params"] = dict(request.url.params)
        seen["referer"] = request.headers.get("Referer")
        return httpx.Response(200, json=NETEASE_RESPONSE)

    source = make_source(handler)
    tracks = await source.search("晴天", limit=4)
    await source.aclose()

    assert seen["url"].startswith("https://music.163.com/api/search/get/web")
    assert seen["params"]["s"] == "晴天"
    assert seen["params"]["type"] == "1"
    assert seen["params"]["limit"] == "4"
    assert seen["referer"] == "https://music.163.com/"

    assert len(tracks) == 4
    first, second, third, fourth = tracks
    assert first.source == "netease"
    assert first.source_track_id == "111"
    assert first.title == "晴天"
    assert first.artist == "周杰伦"
    assert first.album == "叶惠美"
    assert first.duration_ms == 269000
    assert first.playable is True and first.downloadable is True
    assert first.source_url == "https://music.163.com/song?id=111"
    assert first.extra == {"song_id": "111", "fee": 0}

    assert second.artist == "A、B"
    assert second.playable is True and second.downloadable is True

    assert third.playable is False and third.downloadable is False
    assert third.unavailable_reason == "VIP/付费内容暂不支持试听与下载"

    # fee 缺失视为不可用，保守处理
    assert fourth.playable is False and fourth.downloadable is False


async def test_resolve_stream_and_download() -> None:
    source = make_source(lambda request: httpx.Response(500))
    track = Track(
        source="netease", source_track_id="111", title="晴天", playable=True, downloadable=True
    )
    stream = await source.resolve_stream(track)
    assert stream.url == "https://music.163.com/song/media/outer/url?id=111.mp3"
    assert stream.headers["Referer"] == "https://music.163.com/"
    assert stream.media_type == "audio/mpeg"

    download = await source.resolve_download(track)
    assert download.url == stream.url
    assert download.file_ext == "mp3"
    assert download.headers["Referer"] == "https://music.163.com/"
    await source.aclose()


async def test_resolve_rejects_unavailable_tracks() -> None:
    source = make_source(lambda request: httpx.Response(500))
    unavailable = Track(
        source="netease",
        source_track_id="333",
        title="VIP",
        unavailable_reason="VIP/付费内容暂不支持试听与下载",
    )
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(unavailable)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(unavailable)
    await source.aclose()


async def test_parse_error_on_unexpected_payload() -> None:
    source = make_source(lambda request: httpx.Response(200, json={"unexpected": True}))
    with pytest.raises(SourceParseError):
        await source.search("x", limit=1)
    await source.aclose()
