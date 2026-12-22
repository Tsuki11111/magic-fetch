"""下载文件命名：清洗非法字符、规避 Windows 保留名、防路径穿越。"""

from __future__ import annotations

import re
from pathlib import Path

_INVALID_CHARS = re.compile(r'[<>:"/\\|?*\x00-\x1f]')
_MULTI_SPACE = re.compile(r"\s+")
_RESERVED_NAMES = {
    "CON", "PRN", "AUX", "NUL",
    *(f"COM{index}" for index in range(1, 10)),
    *(f"LPT{index}" for index in range(1, 10)),
}
_MAX_STEM_LENGTH = 120


def sanitize_component(text: str) -> str:
    """清洗单段文件名字符串。"""
    cleaned = _INVALID_CHARS.sub("_", text or "")
    cleaned = _MULTI_SPACE.sub(" ", cleaned).strip().rstrip(". ")
    if len(cleaned) > _MAX_STEM_LENGTH:
        cleaned = cleaned[:_MAX_STEM_LENGTH].rstrip(". ")
    return cleaned


def sanitize_extension(extension: str | None) -> str:
    cleaned = re.sub(r"[^a-z0-9]", "", (extension or "").lower())
    return cleaned[:5] or "mp3"


def build_filename(artist: str, title: str, source_label: str, extension: str | None) -> str:
    """生成 `歌手 - 歌名 [来源].扩展名` 形式的文件名。"""
    artist_part = sanitize_component(artist)
    title_part = sanitize_component(title) or "未知曲目"
    label_part = sanitize_component(source_label)
    stem = f"{artist_part} - {title_part}" if artist_part else title_part
    if label_part:
        stem = f"{stem} [{label_part}]"
    stem = stem[:_MAX_STEM_LENGTH].rstrip(". ") or "未知曲目"
    if stem.upper().split(".")[0] in _RESERVED_NAMES:
        stem = "_" + stem
    return f"{stem}.{sanitize_extension(extension)}"


def unique_path(directory: Path, filename: str) -> Path:
    """若目标文件已存在，则追加 ` (2)`、` (3)` … 直到不冲突。"""
    directory = Path(directory)
    candidate = directory / filename
    if not candidate.exists():
        return candidate
    stem = Path(filename).stem
    suffix = Path(filename).suffix
    for index in range(2, 10000):
        candidate = directory / f"{stem} ({index}){suffix}"
        if not candidate.exists():
            return candidate
    raise OSError("同名文件过多，无法生成唯一文件名")


def ensure_within_directory(path: Path, directory: Path) -> Path:
    """确认最终路径位于目标目录内，否则抛 ValueError。"""
    resolved_dir = Path(directory).resolve()
    resolved_path = Path(path).resolve()
    if not resolved_path.is_relative_to(resolved_dir):
        raise ValueError("文件路径超出下载目录")
    return resolved_path
