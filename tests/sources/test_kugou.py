import httpx
import pytest

from music_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from music_fetch.sources.kugou import KugouSource

KUGOU_RESPONSE = {
    "status": 1,
    "data": {
        "total": 2,
        "info": [
            {
                "hash": "ABC123",
                "filename": "周杰伦 - 晴天",
                "songname": "晴天",
                "singername": "周杰伦",
                "album_name": "叶惠美",
                "album_id": "12345",
                "duration": 269,
                "pay_type": 0,
                "privilege": 8,
                "filesize": 8000000,
            },
            {
                "hash": "",
                "songname": "无效条目",
            },
        ],
    },
}


def make_source(handler) -> KugouSource:
    source = KugouSource(transport=httpx.MockTransport(handler))
    source.min_interval = 0
    source.max_retries = 0
    return source


async def test_search_maps_metadata_and_marks_unavailable() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["params"] = dict(request.url.params)
        return httpx.Response(200, json=KUGOU_RESPONSE)

    source = make_source(handler)
    tracks = await source.search("晴天", limit=2)
    await source.aclose()

    assert seen["url"].startswith("https://mobiles.kugou.com/api/v3/search/song")
    assert seen["params"]["keyword"] == "晴天"
    assert seen["params"]["pagesize"] == "2"

    assert len(tracks) == 1
    track = tracks[0]
    assert track.source == "kugou"
    assert track.source_track_id == "ABC123"
    assert track.title == "晴天"
    assert track.artist == "周杰伦"
    assert track.album == "叶惠美"
    assert track.duration_ms == 269000
    assert track.playable is False
    assert track.downloadable is False
    assert "需登录" in (track.unavailable_reason or "")
    assert track.extra["hash"] == "ABC123"


async def test_resolve_always_raises_with_reason() -> None:
    from music_fetch.domain.models import Track

    source = make_source(lambda request: httpx.Response(500))
    track = Track(
        source="kugou",
        source_track_id="ABC123",
        title="晴天",
        unavailable_reason="酷狗当前需登录后才能播放与下载，仅支持查看搜索结果",
    )
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(track)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(track)
    await source.aclose()


async def test_parse_error_on_unexpected_payload() -> None:
    source = make_source(lambda request: httpx.Response(200, json={"unexpected": True}))
    with pytest.raises(SourceParseError):
        await source.search("x", limit=1)
    await source.aclose()
