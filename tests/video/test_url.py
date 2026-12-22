import httpx
import pytest

from magic_fetch.domain.errors import VideoUrlError
from magic_fetch.video.models import CollectionRef
from magic_fetch.video.url import VideoUrlNormalizer, parse_target, parse_video_page


def test_parse_bv_av_and_full_urls_with_page() -> None:
    bv = parse_video_page("BV1h7C1z6E3c")
    assert bv.video_id == "BV1h7C1z6E3c"
    assert bv.page == 1
    assert bv.canonical_url == "https://www.bilibili.com/video/BV1h7C1z6E3c"
    assert bv.bvid == "BV1h7C1z6E3c"
    assert bv.original_url == "BV1h7C1z6E3c"

    av = parse_video_page("AV170001")
    assert av.video_id == "av170001"
    assert av.bvid is None
    assert av.canonical_url == "https://www.bilibili.com/video/av170001"

    full = parse_video_page(
        "https://www.bilibili.com/video/BV1h7C1z6E3c/?p=2&spm_id_from=333.337&vd_source=abc"
    )
    assert full.video_id == "BV1h7C1z6E3c"
    assert full.page == 2
    assert full.canonical_url == "https://www.bilibili.com/video/BV1h7C1z6E3c?p=2"

    mobile = parse_video_page("m.bilibili.com/video/av12345?p=3")
    assert mobile.video_id == "av12345"
    assert mobile.page == 3
    assert mobile.canonical_url == "https://www.bilibili.com/video/av12345?p=3"


@pytest.mark.parametrize(
    ("raw", "fragment"),
    [
        ("", "请输入"),
        ("hello", "仅支持 B 站视频链接"),
        ("https://example.com/video/BV1h7C1z6E3c", "仅支持 B 站视频链接"),
        ("https://evilbilibili.com/video/BV1h7C1z6E3c", "仅支持 B 站视频链接"),
        ("https://www.bilibili.com/bangumi/play/ep123", "番剧"),
        ("https://www.bilibili.com/cheese/play/ep123", "课程"),
        ("https://www.bilibili.com/live/123", "直播"),
        ("https://www.bilibili.com/space/123", "普通投稿视频"),
        ("https://www.bilibili.com/video/BV1h7C1z6E3c?p=abc", "正整数"),
        ("https://www.bilibili.com/video/BV1h7C1z6E3c?p=0", "正整数"),
        ("ftp://www.bilibili.com/video/BV1h7C1z6E3c", "http/https"),
    ],
)
def test_parse_rejects_unsupported_inputs(raw: str, fragment: str) -> None:
    with pytest.raises(VideoUrlError) as excinfo:
        parse_video_page(raw)
    assert fragment in excinfo.value.user_message


async def test_short_link_follows_bilibili_redirect() -> None:
    requested: list[str] = []

    def handler(request: httpx.Request) -> httpx.Response:
        requested.append(str(request.url))
        return httpx.Response(
            302,
            headers={"location": "https://www.bilibili.com/video/BV1h7C1z6E3c?p=2&share_source=copy"},
            request=request,
        )

    normalizer = VideoUrlNormalizer(transport=httpx.MockTransport(handler))
    try:
        ref = await normalizer.normalize("b23.tv/abc123")
    finally:
        await normalizer.aclose()
    assert requested == ["https://b23.tv/abc123"]
    assert ref.video_id == "BV1h7C1z6E3c"
    assert ref.page == 2
    assert ref.canonical_url == "https://www.bilibili.com/video/BV1h7C1z6E3c?p=2"
    assert ref.original_url == "b23.tv/abc123"


async def test_short_link_rejects_external_or_invalid_target() -> None:
    def external(request: httpx.Request) -> httpx.Response:
        return httpx.Response(302, headers={"location": "https://evil.example/video/1"}, request=request)

    normalizer = VideoUrlNormalizer(transport=httpx.MockTransport(external))
    try:
        with pytest.raises(VideoUrlError) as excinfo:
            await normalizer.normalize("https://b23.tv/x")
    finally:
        await normalizer.aclose()
    assert "非 B 站" in excinfo.value.user_message

    def not_found(request: httpx.Request) -> httpx.Response:
        return httpx.Response(404, request=request)

    normalizer = VideoUrlNormalizer(transport=httpx.MockTransport(not_found))
    try:
        with pytest.raises(VideoUrlError) as excinfo:
            await normalizer.normalize("https://b23.tv/x")
    finally:
        await normalizer.aclose()
    assert "404" in excinfo.value.user_message


def test_page_explicit_flag_distinguishes_explicit_part() -> None:
    assert parse_video_page("BV1h7C1z6E3c").page_explicit is False
    assert parse_video_page("https://www.bilibili.com/video/BV1h7C1z6E3c").page_explicit is False
    assert parse_video_page("https://www.bilibili.com/video/BV1h7C1z6E3c?p=1").page_explicit is True
    two = parse_video_page("https://www.bilibili.com/video/BV1h7C1z6E3c?p=2")
    assert two.page == 2 and two.page_explicit is True


@pytest.mark.parametrize(
    "raw",
    [
        "https://space.bilibili.com/2142762/channel/collectiondetail?sid=57445",
        "https://space.bilibili.com/2142762/lists/3662502?type=season",
        "https://space.bilibili.com/2142762/lists/3662502",
    ],
)
def test_parse_collection_links(raw: str) -> None:
    target = parse_target(raw)
    assert isinstance(target, CollectionRef)
    assert target.mid == (target.canonical_url.split("/")[3])
    assert target.canonical_url.startswith("https://space.bilibili.com/")
    assert target.canonical_url.endswith("?type=season")
    assert target.original_url == raw


@pytest.mark.parametrize(
    ("raw", "fragment"),
    [
        ("https://space.bilibili.com/2142762/channel/seriesdetail?sid=547718", "系列"),
        ("https://space.bilibili.com/2142762/lists/3662502?type=series", "系列"),
        ("https://space.bilibili.com/2142762/favlist?fid=123", "收藏夹"),
        ("https://space.bilibili.com/2142762/upload/video", "UP 主空间"),
        ("https://space.bilibili.com/2142762", "UP 主空间"),
        ("https://space.bilibili.com/2142762/channel/collectiondetail", "合集编号"),
    ],
)
def test_parse_rejects_unsupported_space_links(raw: str, fragment: str) -> None:
    with pytest.raises(VideoUrlError) as excinfo:
        parse_target(raw)
    assert fragment in excinfo.value.user_message


async def test_normalize_accepts_collection_and_short_link_to_collection() -> None:
    normalizer = VideoUrlNormalizer(
        transport=httpx.MockTransport(lambda request: httpx.Response(404, request=request))
    )
    try:
        target = await normalizer.normalize(
            "space.bilibili.com/2142762/channel/collectiondetail?sid=57445"
        )
    finally:
        await normalizer.aclose()
    assert isinstance(target, CollectionRef)
    assert target.canonical_url == "https://space.bilibili.com/2142762/lists/57445?type=season"

    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            302,
            headers={"location": "https://space.bilibili.com/2142762/lists/3662502?type=season"},
            request=request,
        )

    normalizer = VideoUrlNormalizer(transport=httpx.MockTransport(handler))
    try:
        short = await normalizer.normalize("https://b23.tv/col1")
    finally:
        await normalizer.aclose()
    assert isinstance(short, CollectionRef)
    assert short.original_url == "https://b23.tv/col1"
    assert short.sid == "3662502"
