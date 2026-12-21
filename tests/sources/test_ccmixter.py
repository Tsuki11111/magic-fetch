import httpx
import pytest

from music_fetch.domain.errors import SourceParseError, TrackNotPlayableError
from music_fetch.domain.models import Track
from music_fetch.sources.ccmixter import CcMixterSource

CCMIXTER_RESPONSE = [
    {
        "upload_id": 71400,
        "upload_name": "P A Y A S O",
        "user_name": "thatcrazylittleasian",
        "license_name": "Attribution Noncommercial  (3.0)",
        "license_url": "http://creativecommons.org/licenses/by-nc/3.0/",
        "file_page_url": "https://ccmixter.org/files/thatcrazylittleasian/71400",
        "files": [
            {
                "file_id": 130980,
                "file_nicname": "mp3",
                "file_name": "song.mp3",
                "download_url": "https://ccmixter.org/content/u/song.mp3",
                "file_format_info": "{'media-type': 'audio'}",
            }
        ],
    },
    {
        "upload_id": 71401,
        "upload_name": "No audio file",
        "user_name": "someone",
        "files": [],
    },
]


def make_source(handler) -> CcMixterSource:
    source = CcMixterSource(transport=httpx.MockTransport(handler))
    source.min_interval = 0
    source.max_retries = 0
    return source


async def test_search_maps_fields_and_license() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        assert str(request.url).startswith("https://ccmixter.org/api/query")
        assert request.url.params["f"] == "json"
        assert request.url.params["search"] == "lofi"
        return httpx.Response(200, json=CCMIXTER_RESPONSE)

    source = make_source(handler)
    tracks = await source.search("lofi", limit=5)
    await source.aclose()

    assert len(tracks) == 2
    first = tracks[0]
    assert first.source == "ccmixter"
    assert first.source_track_id == "71400"
    assert first.title == "P A Y A S O"
    assert first.artist == "thatcrazylittleasian"
    assert first.playable is True and first.downloadable is True
    assert first.license == (
        "Attribution Noncommercial  (3.0) (http://creativecommons.org/licenses/by-nc/3.0/)"
    )
    assert first.extra == {
        "file_url": "https://ccmixter.org/content/u/song.mp3",
        "file_ext": "mp3",
    }

    second = tracks[1]
    assert second.playable is False and second.downloadable is False
    assert second.unavailable_reason == "没有可播放的音频文件"


async def test_resolve_stream_and_download() -> None:
    source = make_source(lambda request: httpx.Response(500))
    track = Track(
        source="ccmixter",
        source_track_id="71400",
        title="t",
        playable=True,
        downloadable=True,
        license="CC BY-NC",
        extra={"file_url": "https://ccmixter.org/content/u/song.flac", "file_ext": "flac"},
    )
    stream = await source.resolve_stream(track)
    assert stream.url == "https://ccmixter.org/content/u/song.flac"
    assert stream.media_type == "audio/flac"
    assert stream.headers["Referer"] == "https://ccmixter.org/"
    assert "User-Agent" in stream.headers

    download = await source.resolve_download(track)
    assert download.file_ext == "flac"
    assert download.license == "CC BY-NC"
    assert download.headers["Referer"] == "https://ccmixter.org/"
    await source.aclose()


async def test_resolve_rejects_missing_file() -> None:
    source = make_source(lambda request: httpx.Response(500))
    track = Track(source="ccmixter", source_track_id="1", title="t", playable=True, downloadable=True)
    with pytest.raises(SourceParseError):
        await source.resolve_stream(track)

    not_playable = Track(source="ccmixter", source_track_id="1", title="t", playable=False)
    with pytest.raises(TrackNotPlayableError):
        await source.resolve_stream(not_playable)
    await source.aclose()


async def test_parse_error_on_non_list_payload() -> None:
    source = make_source(lambda request: httpx.Response(200, json={"oops": 1}))
    with pytest.raises(SourceParseError):
        await source.search("x", limit=1)
    await source.aclose()
