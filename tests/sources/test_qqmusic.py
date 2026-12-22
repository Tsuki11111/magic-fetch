import json

import httpx
import pytest

from magic_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from magic_fetch.domain.models import Track
from magic_fetch.sources.qqmusic import QQMusicSource

QQ_SEARCH_RESPONSE = {
    "code": 0,
    "data": {
        "keyword": "晴天",
        "song": {
            "list": [
                {
                    "songmid": "0039MnYb0qxYhV",
                    "songname": "晴天",
                    "singer": [{"name": "周杰伦"}],
                    "albumname": "叶惠美",
                    "albummid": "000MkMni19ClKG",
                    "interval": 269,
                    "pay": {"payplay": 0},
                    "strMediaMid": "0026sBll1i4WKT",
                },
                {
                    "songmid": "004VIP000000001",
                    "songname": "VIP 曲目",
                    "singer": [{"name": "某人"}],
                    "albumname": "专辑",
                    "albummid": "",
                    "interval": 200,
                    "pay": {"payplay": 1},
                },
            ]
        },
    },
}

VKEY_RESPONSE = {
    "code": 0,
    "req_0": {
        "code": 0,
        "data": {
            "sip": ["http://aqqmusic.tc.qq.com/"],
            "midurlinfo": [
                {
                    "songmid": "0039MnYb0qxYhV",
                    "purl": "C4000039MnYb0qxYhV.m4a?vkey=ABC&guid=1000000000",
                    "filename": "C400晴天.m4a",
                }
            ],
        },
    },
}


def make_source(handler) -> QQMusicSource:
    source = QQMusicSource(transport=httpx.MockTransport(handler))
    source.min_interval = 0
    source.max_retries = 0
    return source


async def test_search_maps_fields_and_pay_flag() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["params"] = dict(request.url.params)
        seen["referer"] = request.headers.get("Referer")
        return httpx.Response(200, json=QQ_SEARCH_RESPONSE)

    source = make_source(handler)
    tracks = await source.search("晴天", limit=2)
    await source.aclose()

    assert seen["url"].startswith("https://c.y.qq.com/soso/fcgi-bin/client_search_cp")
    assert seen["params"]["w"] == "晴天"
    assert seen["params"]["format"] == "json"
    assert seen["params"]["n"] == "2"
    assert seen["referer"] == "https://y.qq.com/"

    first, second = tracks
    assert first.source == "qqmusic"
    assert first.source_track_id == "0039MnYb0qxYhV"
    assert first.title == "晴天"
    assert first.artist == "周杰伦"
    assert first.album == "叶惠美"
    assert first.duration_ms == 269000
    assert first.cover_url == "https://y.gtimg.cn/music/photo_new/T002R300x300M000000MkMni19ClKG.jpg"
    assert first.playable is True and first.downloadable is True
    assert first.source_url == "https://y.qq.com/n/ryqq/songDetail/0039MnYb0qxYhV"

    assert second.playable is False and second.downloadable is False
    assert second.unavailable_reason == "VIP/付费内容暂不支持试听与下载"
    assert second.cover_url is None


async def test_resolve_stream_requests_vkey_and_builds_url() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["data"] = json.loads(request.url.params["data"])
        seen["referer"] = request.headers.get("Referer")
        return httpx.Response(200, json=VKEY_RESPONSE)

    source = make_source(handler)
    track = Track(
        source="qqmusic",
        source_track_id="0039MnYb0qxYhV",
        title="晴天",
        playable=True,
        downloadable=True,
        extra={"songmid": "0039MnYb0qxYhV"},
    )
    stream = await source.resolve_stream(track)

    assert seen["url"].startswith("https://u.y.qq.com/cgi-bin/musicu.fcg")
    assert seen["referer"] == "https://y.qq.com/"
    param = seen["data"]["req_0"]["param"]
    assert param["songmid"] == ["0039MnYb0qxYhV"]
    assert param["songtype"] == [0]
    assert seen["data"]["req_0"]["module"] == "vkey.GetVkeyServer"

    assert stream.url == (
        "http://aqqmusic.tc.qq.com/C4000039MnYb0qxYhV.m4a?vkey=ABC&guid=1000000000"
    )
    assert stream.media_type == "audio/mp4"
    assert stream.expires_at is not None
    assert stream.headers["Referer"] == "https://y.qq.com/"

    download = await source.resolve_download(track)
    assert download.url == stream.url
    assert download.file_ext == "m4a"
    await source.aclose()


async def test_empty_purl_raises_not_playable() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            json={
                "req_0": {
                    "data": {
                        "sip": ["http://aqqmusic.tc.qq.com/"],
                        "midurlinfo": [{"songmid": "x", "purl": "", "filename": ""}],
                    }
                }
            },
        )

    source = make_source(handler)
    track = Track(
        source="qqmusic",
        source_track_id="x",
        title="t",
        playable=True,
        downloadable=True,
        extra={"songmid": "x"},
    )
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(track)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(track)
    await source.aclose()


async def test_resolve_rejects_unavailable_and_missing_mid() -> None:
    source = make_source(lambda request: httpx.Response(500))
    unavailable = Track(source="qqmusic", source_track_id="x", title="t")
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(unavailable)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(unavailable)
    await source.aclose()

    parse_source = make_source(lambda request: httpx.Response(500))
    bad = Track(
        source="qqmusic", source_track_id="", title="t", playable=True, downloadable=True, extra={}
    )
    with pytest.raises(SourceParseError):
        await parse_source.resolve_stream(bad)
    await parse_source.aclose()


async def test_parse_error_on_unexpected_payload() -> None:
    source = make_source(lambda request: httpx.Response(200, json={"unexpected": True}))
    with pytest.raises(SourceParseError):
        await source.search("x", limit=1)
    await source.aclose()
