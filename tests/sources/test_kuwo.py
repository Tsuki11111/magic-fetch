import httpx
import pytest

from music_fetch.domain.errors import (
    SourceParseError,
    TrackNotDownloadableError,
    TrackNotPlayableError,
)
from music_fetch.domain.models import Track
from music_fetch.sources.kuwo import KuwoSource

# 酷我搜索接口返回单引号包裹的类 JSON 文本
KUWO_SEARCH_TEXT = """{'TOTAL': '2', 'abslist': [
  {'MUSICRID': 'MUSIC_633926596', 'SONGNAME': '晴天', 'ARTIST': '周杰伦', 'ALBUM': '叶惠美',
   'DURATION': '269', 'PAY': '0', 'web_albumpic_short': '120/s4s56/58/291211030.jpg',
   'web_artistpic_short': '120/s4s86/98/292238370.jpg', 'MINFO': 'level:ff'},
  {'MUSICRID': 'MUSIC_100000', 'SONGNAME': 'A&nbsp;B\\\\u0026C', 'ARTIST': '某某',
   'ALBUM': '', 'DURATION': 'bad', 'PAY': '1', 'web_albumpic_short': ''}
]}"""


def make_source(handler) -> KuwoSource:
    source = KuwoSource(transport=httpx.MockTransport(handler))
    source.min_interval = 0
    source.max_retries = 0
    return source


async def test_search_parses_legacy_text_and_maps_fields() -> None:
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["url"] = str(request.url)
        seen["params"] = dict(request.url.params)
        return httpx.Response(200, text=KUWO_SEARCH_TEXT)

    source = make_source(handler)
    tracks = await source.search("晴天", limit=2)
    await source.aclose()

    assert seen["url"].startswith("http://search.kuwo.cn/r.s")
    assert seen["params"]["all"] == "晴天"
    assert seen["params"]["rn"] == "2"
    assert seen["params"]["rformat"] == "json"

    first, second = tracks
    assert first.source == "kuwo"
    assert first.source_track_id == "633926596"
    assert first.title == "晴天"
    assert first.artist == "周杰伦"
    assert first.album == "叶惠美"
    assert first.duration_ms == 269000
    assert first.cover_url == "https://img4.kuwo.cn/star/albumcover/120/s4s56/58/291211030.jpg"
    assert first.playable is True and first.downloadable is True
    assert first.source_url == "https://www.kuwo.cn/play_detail/633926596"

    assert second.title == "A B&C"
    assert second.album is None
    assert second.duration_ms is None
    assert second.cover_url is None
    assert second.playable is False and second.downloadable is False
    assert second.unavailable_reason == "VIP/付费内容暂不支持试听与下载"


async def test_resolve_stream_uses_anti_server_url() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        assert str(request.url).startswith("http://antiserver.kuwo.cn/anti.s")
        assert request.url.params["rid"] == "MUSIC_633926596"
        assert request.url.params["format"] == "mp3"
        return httpx.Response(200, text="http://kw-lv.kuwo.cn/url/633926596.mp3")

    source = make_source(handler)
    track = Track(
        source="kuwo",
        source_track_id="633926596",
        title="晴天",
        playable=True,
        downloadable=True,
        extra={"rid": "633926596"},
    )
    stream = await source.resolve_stream(track)
    assert stream.url == "http://kw-lv.kuwo.cn/url/633926596.mp3"
    assert stream.media_type == "audio/mpeg"
    assert stream.headers["Referer"] == "https://www.kuwo.cn/"

    download = await source.resolve_download(track)
    assert download.url == stream.url
    assert download.file_ext == "mp3"
    await source.aclose()


async def test_non_url_response_marks_not_playable() -> None:
    source = make_source(lambda request: httpx.Response(200, text="format error"))
    track = Track(
        source="kuwo",
        source_track_id="1",
        title="t",
        playable=True,
        downloadable=True,
        extra={"rid": "1"},
    )
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(track)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(track)
    await source.aclose()


async def test_resolve_rejects_unavailable_track() -> None:
    source = make_source(lambda request: httpx.Response(500))
    unavailable = Track(source="kuwo", source_track_id="1", title="t")
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(unavailable)
    with pytest.raises(TrackNotDownloadableError):
        await source.resolve_download(unavailable)
    await source.aclose()


async def test_parse_error_on_unparseable_text() -> None:
    source = make_source(lambda request: httpx.Response(200, text="<html>boom</html>"))
    with pytest.raises(SourceParseError):
        await source.search("x", limit=1)
    await source.aclose()
