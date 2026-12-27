from typing import Any

import pytest

from magic_fetch.domain.errors import VideoUnavailableError, VideoUrlError
from magic_fetch.video.models import ResolvedPlaylist, ResolvedVideo
from magic_fetch.video.resolver import (
    YtDlpVideoResolver,
    build_playlist_options,
    build_ytdlp_options,
)
from magic_fetch.video.url import parse_target, parse_video_page


def make_entry(**overrides: Any) -> dict[str, Any]:
    entry: dict[str, Any] = {
        "extractor": "BiliBili",
        "extractor_key": "BiliBili",
        "id": "BV1h7C1z6E3c",
        "title": "测试视频",
        "uploader": "测试UP主",
        "duration": 57.887,
        "thumbnail": "http://i0.hdslb.com/bfs/archive/cover.jpg",
        "webpage_url": "https://www.bilibili.com/video/BV1h7C1z6E3c",
        "formats": [
            {
                "format_id": "30216",
                "ext": "m4a",
                "acodec": "mp4a.40.2",
                "vcodec": "none",
                "abr": 66.36,
                "filesize_approx": 480172,
                "url": "https://upos-sz-mirrorbd.bilivideo.com/low.m4s",
                "http_headers": {"Referer": "https://www.bilibili.com/", "User-Agent": "UA"},
            },
            {
                "format_id": "30080",
                "ext": "mp4",
                "acodec": "none",
                "vcodec": "avc1.640032",
                "tbr": 3454.5,
                "url": "https://upos-sz-mirrorcos.bilivideo.com/video.m4s",
            },
            {
                "format_id": "30280",
                "ext": "m4a",
                "acodec": "mp4a.40.2",
                "vcodec": "none",
                "abr": 211.113,
                "filesize": 1527587,
                "url": "https://upos-sz-estgcos.bilivideo.com/high.m4s",
                "http_headers": {"Referer": "https://www.bilibili.com/", "User-Agent": "UA"},
            },
            {
                "format_id": "30232",
                "ext": "m4a",
                "acodec": "mp4a.40.2",
                "vcodec": "none",
                "abr": 120.971,
                "filesize_approx": 875331,
                "url": "https://upos-sz-estgcos.bilivideo.com/mid.m4s",
            },
            {
                "format_id": "bad-scheme",
                "acodec": "mp4a.40.2",
                "vcodec": None,
                "abr": 999,
                "url": "ftp://upos-sz-estgcos.bilivideo.com/nope.m4s",
            },
            {
                "format_id": "opus",
                "acodec": "opus",
                "vcodec": "none",
                "abr": 500,
                "url": "https://upos-sz-estgcos.bilivideo.com/opus.m4s",
            },
        ],
    }
    entry.update(overrides)
    return entry


async def test_resolves_metadata_and_picks_highest_aac_audio() -> None:
    captured: dict[str, Any] = {}

    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        captured["options"] = options
        captured["url"] = url
        return make_entry()

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    ref = parse_video_page("BV1h7C1z6E3c")
    resolved = await resolver.resolve(ref)

    assert captured["url"] == "https://www.bilibili.com/video/BV1h7C1z6E3c"
    options = captured["options"]
    assert options == build_ytdlp_options()
    assert options["skip_download"] is True and options["noplaylist"] is True
    forbidden = {"cookiesfrombrowser", "cookiefile", "username", "password", "netrc"}
    assert forbidden.isdisjoint(options.keys())

    assert resolved.info.bvid == "BV1h7C1z6E3c"
    assert resolved.info.title == "测试视频"
    assert resolved.info.uploader == "测试UP主"
    assert resolved.info.duration_ms == 57887
    assert resolved.info.cover_url == "http://i0.hdslb.com/bfs/archive/cover.jpg"
    assert resolved.info.source_url == "https://www.bilibili.com/video/BV1h7C1z6E3c"

    assert [stream.bitrate_kbps for stream in resolved.audio_streams] == [211, 121, 66]
    best = resolved.best_audio
    assert best is not None
    assert best.url == "https://upos-sz-estgcos.bilivideo.com/high.m4s"
    assert best.headers["Referer"] == "https://www.bilibili.com/"
    assert best.filesize == 1527587
    assert best.codec == "aac"
    assert resolved.audio_streams[1].filesize == 875331


async def test_multi_page_id_is_normalized_to_bvid() -> None:
    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        return make_entry(id="BV1h7C1z6E3c_p2", title="测试视频 p02 第二部分")

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    ref = parse_video_page("https://www.bilibili.com/video/BV1h7C1z6E3c?p=2")
    resolved = await resolver.resolve(ref)
    assert resolved.info.video_id == "BV1h7C1z6E3c"
    assert resolved.info.bvid == "BV1h7C1z6E3c"
    assert resolved.info.page == 2
    assert resolved.info.source_url == "https://www.bilibili.com/video/BV1h7C1z6E3c?p=2"


async def test_playlist_entries_pick_requested_page() -> None:
    page1 = make_entry(id="BV1h7C1z6E3c_p1", title="第一P", url="https://www.bilibili.com/video/BV1h7C1z6E3c?p=1")
    page2 = make_entry(id="BV1h7C1z6E3c_p2", title="第二P", url="https://www.bilibili.com/video/BV1h7C1z6E3c?p=2")

    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        return {"_type": "playlist", "entries": [page1, page2]}

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    resolved = await resolver.resolve(parse_video_page("https://www.bilibili.com/video/BV1h7C1z6E3c?p=2"))
    assert resolved.info.title == "第二P"

    with pytest.raises(VideoUnavailableError) as excinfo:
        await resolver.resolve(parse_video_page("https://www.bilibili.com/video/BV1h7C1z6E3c?p=9"))
    assert "分 P 9 不存在" in excinfo.value.user_message


async def test_rejects_non_uploader_extractor_and_missing_audio() -> None:
    def bangumi(options: dict[str, Any], url: str) -> dict[str, Any]:
        return make_entry(extractor_key="BiliBiliBangumi")

    resolver = YtDlpVideoResolver(extractor=bangumi, min_interval=0)
    with pytest.raises(VideoUrlError) as excinfo:
        await resolver.resolve(parse_video_page("BV1h7C1z6E3c"))
    assert "普通投稿视频" in excinfo.value.user_message

    video_only = make_entry(
        formats=[{"format_id": "30080", "acodec": "none", "vcodec": "avc1.640032", "url": "https://upos-sz-mirrorcos.bilivideo.com/v.m4s"}]
    )
    resolver = YtDlpVideoResolver(extractor=lambda options, url: video_only, min_interval=0)
    with pytest.raises(VideoUnavailableError) as excinfo:
        await resolver.resolve(parse_video_page("BV1h7C1z6E3c"))
    assert "AAC 音轨" in excinfo.value.user_message


@pytest.mark.parametrize(
    ("raw_message", "fragment"),
    [
        ("ERROR: [BiliBili] BV1: risk control triggered v_voucher", "风控"),
        ("ERROR: [BiliBili] BV1: You have exceeded the rate limit. Try again later", "风控"),
        (
            "ERROR: [BiliBili] BV1: Request is blocked by server (412), please wait and try later.",
            "风控",
        ),
        ("ERROR: Unable to download webpage: HTTP Error 412: Precondition Failed", "风控"),
        ("ERROR: This video is for premium members only", "登录或付费"),
        ("ERROR: 该视频为大会员专享", "登录或付费"),
        ("ERROR: HTTP Error 404: Not Found", "不存在或已失效"),
        ("ERROR: timed out while fetching webpage", "超时或网络异常"),
        ("ERROR: totally unexpected failure", "解析失败：totally unexpected failure"),
    ],
)
async def test_error_messages_are_mapped_to_chinese(raw_message: str, fragment: str) -> None:
    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        raise RuntimeError(raw_message)

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    with pytest.raises(VideoUnavailableError) as excinfo:
        await resolver.resolve(parse_video_page("BV1h7C1z6E3c"))
    assert fragment in excinfo.value.user_message


def _video_format(
    format_id: str,
    vcodec: str,
    width: int,
    height: int,
    tbr: float,
    url: str,
    **extra: Any,
) -> dict[str, Any]:
    item: dict[str, Any] = {
        "format_id": format_id,
        "ext": "mp4",
        "acodec": "none",
        "vcodec": vcodec,
        "width": width,
        "height": height,
        "fps": 30,
        "tbr": tbr,
        "filesize_approx": 1000000,
        "url": url,
        "http_headers": {"Referer": "https://www.bilibili.com/", "User-Agent": "UA"},
    }
    item.update(extra)
    return item


async def test_video_streams_are_filtered_and_sorted_avc_first() -> None:
    formats = make_entry()["formats"] + [
        _video_format("30077", "hvc1.1.6.L150.90", 1080, 1920, 2012.6, "https://upos-sz-mirrorhw.bilivideo.com/hevc1080.m4s"),
        _video_format("30080", "avc1.640032", 1080, 1920, 3454.6, "https://upos-sz-mirrorcos.bilivideo.com/avc1080.m4s"),
        _video_format("30064", "avc1.640028", 720, 1280, 1427.0, "https://upos-sz-mirrorcos.bilivideo.com/avc720.m4s"),
        _video_format("39999", "av01.0.08M.08", 1080, 1920, 9999.0, "https://upos-sz-mirrorcos.bilivideo.com/av1.m4s"),
    ]
    resolver = YtDlpVideoResolver(extractor=lambda options, url: make_entry(formats=formats), min_interval=0)
    resolved = await resolver.resolve(parse_video_page("BV1h7C1z6E3c"))

    assert [(s.codec, s.width, s.height) for s in resolved.video_streams] == [
        ("avc", 1080, 1920),
        ("hevc", 1080, 1920),
        ("avc", 720, 1280),
    ]
    best = resolved.best_video
    assert best is not None
    assert best.url == "https://upos-sz-mirrorcos.bilivideo.com/avc1080.m4s"
    assert best.bitrate_kbps == 3455
    assert best.fps == 30.0
    assert best.headers["Referer"] == "https://www.bilibili.com/"


async def test_resolve_target_detects_multi_p_playlist() -> None:
    captured: dict[str, Any] = {}

    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        captured["options"] = options
        captured["url"] = url
        return {
            "_type": "playlist",
            "title": "多 P 视频",
            "uploader": "UP主",
            "thumbnail": "https://i0.hdslb.com/cover.jpg",
            "entries": [
                {"_type": "url", "url": "https://www.bilibili.com/video/BV1bK411W797?p=1"},
                {"_type": "url", "url": "https://www.bilibili.com/video/BV1bK411W797?p=2"},
                {"_type": "url", "url": "https://www.bilibili.com/video/BV1bK411W797?p=3"},
            ],
        }

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    target = parse_video_page("https://www.bilibili.com/video/BV1bK411W797")
    result = await resolver.resolve_target(target)

    assert isinstance(result, ResolvedPlaylist)
    assert result.kind == "parts"
    assert result.title == "多 P 视频"
    assert result.uploader == "UP主"
    assert [entry.page for entry in result.entries] == [1, 2, 3]
    assert [entry.url for entry in result.entries] == [
        "https://www.bilibili.com/video/BV1bK411W797",
        "https://www.bilibili.com/video/BV1bK411W797?p=2",
        "https://www.bilibili.com/video/BV1bK411W797?p=3",
    ]
    assert all(entry.bvid == "BV1bK411W797" for entry in result.entries)

    assert captured["url"] == "https://www.bilibili.com/video/BV1bK411W797"
    assert captured["options"] == build_playlist_options()
    assert captured["options"]["noplaylist"] is False
    assert captured["options"]["extract_flat"] == "in_playlist"
    forbidden = {"cookiesfrombrowser", "cookiefile", "username", "password", "netrc"}
    assert forbidden.isdisjoint(captured["options"].keys())


async def test_resolve_target_returns_single_video_and_respects_explicit_page() -> None:
    calls: list[dict[str, Any]] = []

    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        calls.append({"options": options, "url": url})
        return make_entry()

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    single = await resolver.resolve_target(parse_video_page("BV1h7C1z6E3c"))
    assert isinstance(single, ResolvedVideo)
    assert calls[-1]["options"] == build_playlist_options()

    explicit = await resolver.resolve_target(
        parse_video_page("https://www.bilibili.com/video/BV1h7C1z6E3c?p=2")
    )
    assert isinstance(explicit, ResolvedVideo)
    assert calls[-1]["options"] == build_ytdlp_options()
    assert calls[-1]["url"] == "https://www.bilibili.com/video/BV1h7C1z6E3c?p=2"


async def test_resolve_target_parses_collection() -> None:
    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        assert url == "https://space.bilibili.com/2142762/lists/3662502?type=season"
        return {
            "_type": "playlist",
            "extractor_key": "BilibiliCollectionList",
            "title": "合集·黑神话悟空",
            "uploader": "老戴在此",
            "thumbnail": "https://archive.biliimg.com/cover.jpg",
            "entries": [
                {"_type": "url", "id": "BV1iy411i7ab", "url": "https://www.bilibili.com/video/BV1iy411i7ab"},
                {"_type": "url", "url": "https://www.bilibili.com/video/BV1bM4m1y7em"},
            ],
        }

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    target = parse_target("https://space.bilibili.com/2142762/channel/collectiondetail?sid=3662502")
    result = await resolver.resolve_target(target)

    assert isinstance(result, ResolvedPlaylist)
    assert result.kind == "collection"
    assert result.title == "合集·黑神话悟空"
    assert result.uploader == "老戴在此"
    assert [entry.bvid for entry in result.entries] == ["BV1iy411i7ab", "BV1bM4m1y7em"]
    assert [entry.url for entry in result.entries] == [
        "https://www.bilibili.com/video/BV1iy411i7ab",
        "https://www.bilibili.com/video/BV1bM4m1y7em",
    ]

    wrong = YtDlpVideoResolver(
        extractor=lambda options, url: {"extractor_key": "BilibiliSeriesList", "entries": []},
        min_interval=0,
    )
    with pytest.raises(VideoUrlError) as excinfo:
        await wrong.resolve_target(target)
    assert "合集" in excinfo.value.user_message

    empty = YtDlpVideoResolver(
        extractor=lambda options, url: {"extractor_key": "BilibiliCollectionList", "entries": []},
        min_interval=0,
    )
    with pytest.raises(VideoUnavailableError) as excinfo:
        await empty.resolve_target(target)
    assert "合集条目" in excinfo.value.user_message


async def test_resolve_target_single_entry_playlist_falls_back_to_single() -> None:
    calls: list[dict[str, Any]] = []

    def extractor(options: dict[str, Any], url: str) -> dict[str, Any]:
        calls.append(options)
        if options["extract_flat"] == "in_playlist":
            return {
                "_type": "playlist",
                "title": "单 P 视频",
                "entries": [{"_type": "url", "url": "https://www.bilibili.com/video/BV1h7C1z6E3c?p=1"}],
            }
        return make_entry()

    resolver = YtDlpVideoResolver(extractor=extractor, min_interval=0)
    result = await resolver.resolve_target(parse_video_page("BV1h7C1z6E3c"))
    assert isinstance(result, ResolvedVideo)
    assert len(calls) == 2
    assert calls[1]["noplaylist"] is True


def test_importing_resolver_does_not_load_yt_dlp() -> None:
    import subprocess
    import sys
    from pathlib import Path

    root = Path(__file__).resolve().parents[2]
    code = (
        "import sys; import magic_fetch.video.resolver; import magic_fetch.cli.main; "
        "assert 'yt_dlp' not in sys.modules, 'import 阶段不应加载 yt_dlp'"
    )
    result = subprocess.run([sys.executable, "-c", code], cwd=root, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr


def test_default_extract_imports_yt_dlp_on_demand(monkeypatch: pytest.MonkeyPatch) -> None:
    import sys
    import types

    from magic_fetch.video import resolver

    calls: dict[str, Any] = {}

    class FakeYDL:
        def __init__(self, options: dict[str, Any]) -> None:
            calls["options"] = options

        def __enter__(self) -> "FakeYDL":
            return self

        def __exit__(self, *exc_info: Any) -> bool:
            return False

        def extract_info(self, url: str, download: bool = False) -> dict[str, Any]:
            calls["url"] = url
            calls["download"] = download
            return {"id": "BV1h7C1z6E3c"}

    fake = types.ModuleType("yt_dlp")
    fake.YoutubeDL = FakeYDL  # type: ignore[attr-defined]
    monkeypatch.setitem(sys.modules, "yt_dlp", fake)

    assert resolver._default_extract({"quiet": True}, "https://example.com/v") == {"id": "BV1h7C1z6E3c"}
    assert calls == {"options": {"quiet": True}, "url": "https://example.com/v", "download": False}
