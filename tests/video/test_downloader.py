from __future__ import annotations

import pytest

from magic_fetch.video.downloader import is_allowed_media_url


@pytest.mark.parametrize(
    "url",
    [
        "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/audio.m4s",
        "https://xy150x139x246x166xy.mcdn.bilivideo.cn:8082/v1/resource/audio.m4s",
        "https://upos-hz-mirrorakam.akamaized.net/audio.m4s",
        "https://upos-sz-mirrorali.acgvideo.com/audio.m4s",
        "https://xy120x222x159x49xy.edge.mountaintoys.cn:8082/v1/resource/audio.m4s",
        "https://b-baaa9g06lu4rch6cg12gg7zeu8wj.edge.mountaintoys.cn:4483/upgcxcode/audio.m4s",
        "https://mountaintoys.cn/audio.m4s",
        "https://UPOS-SZ-MIRRORCOS.BILIVIDEO.COM/audio.m4s",
    ],
)
def test_allowed_audio_urls(url: str) -> None:
    assert is_allowed_media_url(url) is True


@pytest.mark.parametrize(
    "url",
    [
        "https://evil.example.com/audio.m4s",
        "https://mountaintoys.cn.evil.com/audio.m4s",
        "https://evilmountaintoys.cn/audio.m4s",
        "https://bilivideo.com.evil.com/audio.m4s",
        "https://evilbilivideo.com/audio.m4s",
        "ftp://upos-sz-mirrorcos.bilivideo.com/audio.m4s",
        "file:///C:/audio.m4s",
        "https:///audio.m4s",
        "not a url",
    ],
)
def test_disallowed_audio_urls(url: str) -> None:
    assert is_allowed_media_url(url) is False
