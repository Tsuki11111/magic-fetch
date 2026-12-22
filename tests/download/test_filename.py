from pathlib import Path

import pytest

from magic_fetch.download.filename import (
    build_filename,
    ensure_within_directory,
    sanitize_extension,
    unique_path,
)


def test_build_filename_basic() -> None:
    assert build_filename("周杰伦", "晴天", "网易云音乐", "mp3") == "周杰伦 - 晴天 [网易云音乐].mp3"


def test_build_filename_without_artist_and_with_bad_chars() -> None:
    name = build_filename("", 'A/B:C*D?E"F<G>H|I', "Fake", "flac")
    assert "/" not in name and ":" not in name and "*" not in name and "?" not in name
    assert name.endswith(".flac")
    assert "[Fake]" in name


def test_build_filename_trims_and_handles_empty() -> None:
    assert build_filename("  ", "  ...  ", "", "mp3") == "..mp3" or build_filename("  ", "  ...  ", "", "mp3") == "未知曲目.mp3"
    # 只有点/空格时回退到默认名
    name = build_filename("", "   ", "", "mp3")
    assert name.startswith("未知曲目")


def test_build_filename_reserved_windows_names() -> None:
    assert build_filename("", "CON", "", "mp3").startswith("_CON")
    assert build_filename("", "nul", "", "mp3").startswith("_nul")
    assert build_filename("", "COM1", "", "mp3").startswith("_COM1")


def test_build_filename_length_limit() -> None:
    name = build_filename("歌手" * 80, "歌名" * 80, "来源", "mp3")
    assert len(Path(name).stem) <= 120
    assert name.endswith(".mp3")


def test_sanitize_extension() -> None:
    assert sanitize_extension("MP3") == "mp3"
    assert sanitize_extension("../exe") == "exe"
    assert sanitize_extension(None) == "mp3"
    assert sanitize_extension("") == "mp3"


def test_unique_path_adds_suffix(tmp_path: Path) -> None:
    first = unique_path(tmp_path, "a.mp3")
    assert first.name == "a.mp3"
    first.write_bytes(b"x")
    second = unique_path(tmp_path, "a.mp3")
    assert second.name == "a (2).mp3"
    second.write_bytes(b"x")
    assert unique_path(tmp_path, "a.mp3").name == "a (3).mp3"


def test_ensure_within_directory(tmp_path: Path) -> None:
    inside = tmp_path / "sub" / "a.mp3"
    assert ensure_within_directory(inside, tmp_path) == inside.resolve()
    with pytest.raises(ValueError):
        ensure_within_directory(tmp_path / ".." / "escape.mp3", tmp_path)
