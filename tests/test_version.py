"""版本号一致性：四处（pubspec / pyproject / __init__ / app_version.dart）必须相同。"""

from __future__ import annotations

import re
import tomllib
from pathlib import Path

import magic_fetch

ROOT = Path(__file__).resolve().parents[1]


def _pubspec_version() -> str:
    text = (ROOT / "app" / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:\s*([0-9A-Za-z.\-+]+)\s*$", text, re.MULTILINE)
    assert match is not None, "pubspec.yaml 缺少 version"
    return match.group(1).split("+", 1)[0]


def _dart_version() -> str:
    text = (ROOT / "app" / "lib" / "core" / "app_version.dart").read_text(encoding="utf-8")
    match = re.search(r"const String appVersion = '([^']+)';", text)
    assert match is not None, "app_version.dart 缺少 appVersion"
    return match.group(1)


def test_version_consistent_across_languages() -> None:
    pyproject = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    versions = {
        "pyproject": pyproject["project"]["version"],
        "magic_fetch.__version__": magic_fetch.__version__,
        "pubspec": _pubspec_version(),
        "app_version.dart": _dart_version(),
    }
    assert len(set(versions.values())) == 1, versions
    assert versions["pyproject"] == "1.7.2"
