import httpx
import pytest

from magic_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import Track
from magic_fetch.sources.migu import MiguSource

MIGU_SEARCH_RESPONSE = {
    "code": "000000",
    "songResultData": {
        "result": [
            {
                "id": "60057500001",
                "contentId": "60057500001",
                "copyrightId": "60057500001",
                "name": "晴天",
                "resourceType": "2",
                "vipType": "",
                "singers": [{"name": "周杰伦"}],
                "albums": [{"name": "叶惠美"}],
                "imgItems": [
                    {"imgSizeType": "01", "img": "https://cdn.migu.cn/small.jpg"},
                    {"imgSizeType": "03", "img": "https://cdn.migu.cn/big.webp"},
                ],
            },
            {
                "id": "60057500002",
                "contentId": "60057500002",
                "copyrightId": "60057500002",
                "name": "VIP 曲目",
                "resourceType": "2",
                "vipType": "1",
                "singers": [{"name": "A"}, {"name": "B"}],
                "albums": [],
                "imgItems": [],
            },
        ]
    },
}


def make_source(handler) -> MiguSource:
    source = MiguSource(transport=httpx.MockTransport(handler))
    source.min_interval = 0
    source.max_retries = 0
    return source


async def test_search_maps_fields_and_vip_rule() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["params"] = dict(request.url.params)
        seen["ua"] = request.headers.get("User-Agent")
        seen["channel"] = request.headers.get("channel")
        return httpx.Response(200, json=MIGU_SEARCH_RESPONSE)

    source = make_source(handler)
    tracks = await source.search("晴天", limit=2)
    await source.aclose()

    assert seen["url"].startswith(
        "https://pd.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do"
    )
    assert seen["params"]["text"] == "晴天"
    assert seen["params"]["pageSize"] == "2"
    assert seen["ua"] == "okhttp/3.4.1"
    assert seen["channel"] == "0146951"

    first, second = tracks
    assert first.source == "migu"
    assert first.source_track_id == "60057500001"
    assert first.title == "晴天"
    assert first.artist == "周杰伦"
    assert first.album == "叶惠美"
    assert first.duration_ms is None
    assert first.cover_url == "https://cdn.migu.cn/big.webp"
    assert first.playable is True and first.downloadable is True
    assert first.extra["content_id"] == "60057500001"
    assert first.extra["copyright_id"] == "60057500001"

    assert second.artist == "A、B"
    assert second.playable is False and second.downloadable is False
    assert second.unavailable_reason == "VIP/付费内容暂不支持试听与下载"
    assert second.cover_url is None


async def test_resolve_follows_302_location_without_following_redirect() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["params"] = dict(request.url.params)
        return httpx.Response(
            302,
            headers={"Location": "https://freetyst.nf.migu.cn/public/song/60057500001.mp3"},
        )

    source = make_source(handler)
    track = Track(
        source="migu",
        source_track_id="60057500001",
        title="晴天",
        playable=True,
        downloadable=True,
        extra={"content_id": "60057500001", "copyright_id": "60057500001", "resource_type": "2"},
    )
    stream = await source.resolve_stream(track)

    assert seen["url"].startswith(
        "https://app.pd.nf.migu.cn/MIGUM2.0/v1.0/content/sub/listenSong.do"
    )
    assert seen["params"]["copyrightId"] == "60057500001"
    assert seen["params"]["contentId"] == "60057500001"
    assert seen["params"]["resourceType"] == "2"
    assert stream.url == "https://freetyst.nf.migu.cn/public/song/60057500001.mp3"
    assert stream.media_type == "audio/mpeg"

    download = await source.resolve_download(track)
    assert download.url == stream.url
    assert download.file_ext == "mp3"
    await source.aclose()


async def test_json_200_without_location_marks_not_playable() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(200, json={"code": "200000", "info": "暂不提供试听地址"})

    source = make_source(handler)
    track = Track(
        source="migu",
        source_track_id="1",
        title="t",
        playable=True,
        downloadable=True,
        extra={"content_id": "1", "copyright_id": "1", "resource_type": "2"},
    )
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(track)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(track)
    await source.aclose()


async def test_resolve_rejects_unavailable_track() -> None:
    source = make_source(lambda request: httpx.Response(500))
    unavailable = Track(source="migu", source_track_id="1", title="t")
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(unavailable)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(unavailable)
    await source.aclose()


async def test_search_truncates_to_limit() -> None:
    source = make_source(lambda request: httpx.Response(200, json=MIGU_SEARCH_RESPONSE))
    tracks = await source.search("晴天", limit=1)
    await source.aclose()
    assert len(tracks) == 1
    assert tracks[0].source_track_id == "60057500001"


async def test_parse_error_on_unexpected_payload() -> None:
    source = make_source(lambda request: httpx.Response(200, json={"unexpected": True}))
    with pytest.raises(SourceParseError):
        await source.search("x", limit=1)
    await source.aclose()
