"""应用配置：数据目录与本地服务 token。"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

APP_NAME = "magic-fetch"


def _env(name: str, legacy: str) -> str | None:
    """读取新环境变量，并兼容旧版 MUSIC_FETCH_* 名称。"""
    return os.environ.get(name) or os.environ.get(legacy)


def default_data_dir() -> Path:
    """默认数据目录：Windows 用 %LOCALAPPDATA%\\magic-fetch，其他系统用 ~/.magic-fetch。"""
    local_app_data = os.environ.get("LOCALAPPDATA")
    if local_app_data:
        return Path(local_app_data) / APP_NAME
    return Path.home() / f".{APP_NAME}"


@dataclass(frozen=True)
class AppConfig:
    data_dir: Path
    token: str | None = None

    @property
    def db_path(self) -> Path:
        return self.data_dir / "music.db"

    @property
    def default_download_dir(self) -> Path:
        return self.data_dir / "downloads"

    @property
    def logs_dir(self) -> Path:
        return self.data_dir / "logs"

    def ensure_directories(self) -> None:
        """首次运行时创建数据目录结构；已存在则无动作。"""
        for directory in (self.data_dir, self.default_download_dir, self.logs_dir):
            directory.mkdir(parents=True, exist_ok=True)

    @classmethod
    def from_env(
        cls,
        data_dir: str | os.PathLike[str] | None = None,
        token: str | None = None,
    ) -> "AppConfig":
        raw_dir = data_dir or _env("MAGIC_FETCH_DATA_DIR", "MUSIC_FETCH_DATA_DIR") or default_data_dir()
        raw_token = token if token is not None else _env("MAGIC_FETCH_TOKEN", "MUSIC_FETCH_TOKEN")
        return cls(
            data_dir=Path(raw_dir).expanduser().resolve(),
            token=(raw_token or "").strip() or None,
        )
