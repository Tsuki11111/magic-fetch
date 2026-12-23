"""SQLite 仓储：曲目、下载记录、设置与音源开关。

连接策略：每次操作新建连接（SQLite 本地开销很小），WAL 模式 + busy_timeout，
避免跨线程共享连接的问题。
"""

from __future__ import annotations

import json
import re
import sqlite3
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Sequence

from magic_fetch.domain.models import DownloadStatus, Track

_MIGRATION_FILENAME = re.compile(r"^(\d+)_[a-z0-9_]+\.sql$")
_UNSET: Any = object()

_UPSERT_TRACK_SQL = """
INSERT INTO tracks (
    source, source_track_id, title, artist, album, duration_ms, cover_url,
    playable, downloadable, unavailable_reason, license, source_url, extra_json,
    created_at, updated_at
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(source, source_track_id) DO UPDATE SET
    title = excluded.title,
    artist = excluded.artist,
    album = excluded.album,
    duration_ms = excluded.duration_ms,
    cover_url = excluded.cover_url,
    playable = excluded.playable,
    downloadable = excluded.downloadable,
    unavailable_reason = excluded.unavailable_reason,
    license = excluded.license,
    source_url = excluded.source_url,
    extra_json = excluded.extra_json,
    updated_at = excluded.updated_at
RETURNING id
"""

_INSERT_TRACK_WITH_ID_SQL = """
INSERT INTO tracks (
    id, source, source_track_id, title, artist, album, duration_ms, cover_url,
    playable, downloadable, unavailable_reason, license, source_url, extra_json,
    created_at, updated_at
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
"""

_DOWNLOADED_EXISTS = (
    "EXISTS (SELECT 1 FROM downloads d WHERE d.track_id = t.id AND d.status = 'done')"
)


def _utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def _escape_like(keyword: str) -> str:
    return keyword.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _split_sql(script: str) -> list[str]:
    """把迁移脚本拆成单条语句（我们的 DDL 不含触发器/分号字符串）。"""
    lines = [line for line in script.splitlines() if not line.strip().startswith("--")]
    return [statement.strip() for statement in "\n".join(lines).split(";") if statement.strip()]


@dataclass(frozen=True)
class TrackRecord:
    id: int
    source: str
    source_track_id: str
    title: str
    artist: str
    album: str | None
    duration_ms: int | None
    cover_url: str | None
    playable: bool
    downloadable: bool
    unavailable_reason: str | None
    license: str | None
    source_url: str | None
    extra: dict[str, Any]
    created_at: str
    updated_at: str

    def to_track(self) -> Track:
        return Track(
            source=self.source,
            source_track_id=self.source_track_id,
            title=self.title,
            artist=self.artist,
            album=self.album,
            duration_ms=self.duration_ms,
            cover_url=self.cover_url,
            playable=self.playable,
            downloadable=self.downloadable,
            unavailable_reason=self.unavailable_reason,
            license=self.license,
            source_url=self.source_url,
            extra=dict(self.extra),
        )


@dataclass(frozen=True)
class DownloadRecord:
    id: int
    track_id: int
    file_path: str | None
    format: str | None
    file_size: int | None
    status: str
    error: str | None
    created_at: str
    updated_at: str


@dataclass(frozen=True)
class VideoExportRecord:
    id: int
    source_url: str
    bvid: str | None
    page: int
    title: str
    uploader: str
    duration_ms: int | None
    cover_url: str | None
    audio_bitrate_kbps: int | None
    status: str
    received_bytes: int
    total_bytes: int | None
    file_path: str | None
    file_size: int | None
    error: str | None
    created_at: str
    updated_at: str
    format: str = "m4a"
    batch_id: str | None = None
    batch_index: int | None = None
    video_codec: str | None = None
    video_width: int | None = None
    video_height: int | None = None
    video_bitrate_kbps: int | None = None


def _row_to_track(row: sqlite3.Row) -> TrackRecord:
    try:
        extra = json.loads(row["extra_json"] or "{}")
    except json.JSONDecodeError:
        extra = {}
    return TrackRecord(
        id=row["id"],
        source=row["source"],
        source_track_id=row["source_track_id"],
        title=row["title"],
        artist=row["artist"],
        album=row["album"],
        duration_ms=row["duration_ms"],
        cover_url=row["cover_url"],
        playable=bool(row["playable"]),
        downloadable=bool(row["downloadable"]),
        unavailable_reason=row["unavailable_reason"],
        license=row["license"],
        source_url=row["source_url"],
        extra=extra if isinstance(extra, dict) else {},
        created_at=row["created_at"],
        updated_at=row["updated_at"],
    )


def _row_to_download(row: sqlite3.Row) -> DownloadRecord:
    return DownloadRecord(
        id=row["id"],
        track_id=row["track_id"],
        file_path=row["file_path"],
        format=row["format"],
        file_size=row["file_size"],
        status=row["status"],
        error=row["error"],
        created_at=row["created_at"],
        updated_at=row["updated_at"],
    )


def _row_to_video_export(row: sqlite3.Row) -> VideoExportRecord:
    return VideoExportRecord(
        id=row["id"],
        source_url=row["source_url"],
        bvid=row["bvid"],
        page=row["page"],
        title=row["title"],
        uploader=row["uploader"],
        duration_ms=row["duration_ms"],
        cover_url=row["cover_url"],
        audio_bitrate_kbps=row["audio_bitrate_kbps"],
        status=row["status"],
        received_bytes=row["received_bytes"],
        total_bytes=row["total_bytes"],
        file_path=row["file_path"],
        file_size=row["file_size"],
        error=row["error"],
        created_at=row["created_at"],
        updated_at=row["updated_at"],
        format=row["format"],
        batch_id=row["batch_id"],
        batch_index=row["batch_index"],
        video_codec=row["video_codec"],
        video_width=row["video_width"],
        video_height=row["video_height"],
        video_bitrate_kbps=row["video_bitrate_kbps"],
    )


class Repository:
    """SQLite 数据访问入口。所有 SQL 都集中在这里，服务层不直接写 SQL。"""

    def __init__(self, db_path: Path) -> None:
        self.db_path = Path(db_path)
        self.migrations_dir = Path(__file__).resolve().parent / "migrations"

    def _connect(self) -> sqlite3.Connection:
        connection = sqlite3.connect(self.db_path, timeout=5)
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA foreign_keys = ON")
        connection.execute("PRAGMA busy_timeout = 5000")
        return connection

    # ---------- 迁移 ----------

    def _migration_files(self) -> list[tuple[int, Path]]:
        files: list[tuple[int, Path]] = []
        for path in sorted(self.migrations_dir.glob("*.sql")):
            match = _MIGRATION_FILENAME.match(path.name)
            if match:
                files.append((int(match.group(1)), path))
        return sorted(files, key=lambda item: item[0])

    def initialize(self) -> None:
        """建库并应用尚未执行的迁移；重复调用无副作用。"""
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        with self._connect() as connection:
            connection.execute("PRAGMA journal_mode = WAL")
            connection.execute(
                "CREATE TABLE IF NOT EXISTS schema_migrations ("
                "version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)"
            )
            connection.commit()
            applied = {
                row["version"]
                for row in connection.execute("SELECT version FROM schema_migrations")
            }
            for version, path in self._migration_files():
                if version in applied:
                    continue
                connection.execute("BEGIN")
                try:
                    for statement in _split_sql(path.read_text(encoding="utf-8")):
                        connection.execute(statement)
                    connection.execute(
                        "INSERT INTO schema_migrations (version, applied_at) VALUES (?, ?)",
                        (version, _utc_now()),
                    )
                    connection.commit()
                except Exception:
                    connection.rollback()
                    raise

    # ---------- 曲目 ----------

    def upsert_tracks(self, tracks: Sequence[Track]) -> list[TrackRecord]:
        """按 (source, source_track_id) 幂等写入，返回带数据库 id 的记录。"""
        if not tracks:
            return []
        now = _utc_now()
        records: list[TrackRecord] = []
        with self._connect() as connection:
            for track in tracks:
                cursor = connection.execute(
                    _UPSERT_TRACK_SQL,
                    (
                        track.source,
                        track.source_track_id,
                        track.title,
                        track.artist,
                        track.album,
                        track.duration_ms,
                        track.cover_url,
                        int(track.playable),
                        int(track.downloadable),
                        track.unavailable_reason,
                        track.license,
                        track.source_url,
                        json.dumps(track.extra, ensure_ascii=False),
                        now,
                        now,
                    ),
                )
                track_id = cursor.fetchone()[0]
                row = connection.execute("SELECT * FROM tracks WHERE id = ?", (track_id,)).fetchone()
                records.append(_row_to_track(row))
        return records

    def get_track(self, track_id: int) -> TrackRecord | None:
        with self._connect() as connection:
            row = connection.execute("SELECT * FROM tracks WHERE id = ?", (track_id,)).fetchone()
        return _row_to_track(row) if row else None

    def get_track_by_key(self, source: str, source_track_id: str) -> TrackRecord | None:
        """按 (source, source_track_id) 查找曲目（搜索结果复用库中记录）。"""
        with self._connect() as connection:
            row = connection.execute(
                "SELECT * FROM tracks WHERE source = ? AND source_track_id = ?",
                (source, source_track_id),
            ).fetchone()
        return _row_to_track(row) if row else None

    def insert_track_with_id(self, track_id: int, track: Track) -> TrackRecord:
        """按显式 id 写入曲目（待定搜索曲目落库时保持原临时 id 不变）。"""
        existing = self.get_track(track_id)
        if existing is not None:
            return existing
        now = _utc_now()
        with self._connect() as connection:
            connection.execute(
                _INSERT_TRACK_WITH_ID_SQL,
                (
                    track_id,
                    track.source,
                    track.source_track_id,
                    track.title,
                    track.artist,
                    track.album,
                    track.duration_ms,
                    track.cover_url,
                    int(track.playable),
                    int(track.downloadable),
                    track.unavailable_reason,
                    track.license,
                    track.source_url,
                    json.dumps(track.extra, ensure_ascii=False),
                    now,
                    now,
                ),
            )
            row = connection.execute("SELECT * FROM tracks WHERE id = ?", (track_id,)).fetchone()
        return _row_to_track(row)

    def lowest_negative_track_id(self) -> int | None:
        """返回已落库的最小负曲目 ID（含下载记录引用的负 track_id）；库未初始化或无记录返回 None。"""
        try:
            with self._connect() as connection:
                tables = {
                    row[0]
                    for row in connection.execute(
                        "SELECT name FROM sqlite_master WHERE type = 'table'"
                    )
                }
                if not {"tracks", "downloads"} <= tables:
                    return None
                row = connection.execute(
                    "SELECT MIN(id) FROM ("
                    "SELECT id FROM tracks WHERE id < 0 "
                    "UNION ALL "
                    "SELECT track_id AS id FROM downloads WHERE track_id < 0)"
                ).fetchone()
        except sqlite3.OperationalError:
            return None
        return row[0] if row and row[0] is not None else None

    def mark_track_played(self, track_id: int, played_at: str | None = None) -> None:
        """记录/更新曲目最近一次在线试听时间（幂等：只保留一条记录）。"""
        timestamp = played_at or _utc_now()
        with self._connect() as connection:
            connection.execute(
                "UPDATE tracks SET played_at = ? WHERE id = ?", (timestamp, track_id)
            )

    def list_tracks(
        self,
        query: str | None = None,
        source: str | None = None,
        status: str = "all",
        page: int = 1,
        page_size: int = 50,
        *,
        played_only: bool = False,
    ) -> tuple[list[TrackRecord], int]:
        """分页查询曲库；played_only 只查在线试听过的曲目并按最近试听倒序。"""
        where = ["1 = 1"]
        params: list[Any] = []
        if played_only:
            where.append("t.played_at IS NOT NULL")
        keyword = (query or "").strip()
        if keyword:
            pattern = f"%{_escape_like(keyword)}%"
            where.append("(t.title LIKE ? ESCAPE '\\' OR t.artist LIKE ? ESCAPE '\\')")
            params.extend([pattern, pattern])
        if source:
            where.append("t.source = ?")
            params.append(source)
        if status == "downloaded":
            where.append(_DOWNLOADED_EXISTS)
        elif status == "not_downloaded":
            where.append(f"NOT {_DOWNLOADED_EXISTS}")
        where_sql = " AND ".join(where)
        order_sql = "t.played_at DESC, t.id DESC" if played_only else "t.id DESC"
        page = max(1, page)
        page_size = max(1, min(200, page_size))
        with self._connect() as connection:
            total = connection.execute(
                f"SELECT COUNT(*) FROM tracks t WHERE {where_sql}", params
            ).fetchone()[0]
            rows = connection.execute(
                f"SELECT t.* FROM tracks t WHERE {where_sql} ORDER BY {order_sql} LIMIT ? OFFSET ?",
                [*params, page_size, (page - 1) * page_size],
            ).fetchall()
        return [_row_to_track(row) for row in rows], int(total)

    def clear_history(self) -> tuple[int, int]:
        """清空全部试听记录并删除无下载记录的曲目，返回 (清除试听数, 删除曲目数)。"""
        with self._connect() as connection:
            cleared_cursor = connection.execute(
                "UPDATE tracks SET played_at = NULL WHERE played_at IS NOT NULL"
            )
            removed_cursor = connection.execute(
                "DELETE FROM tracks WHERE id NOT IN (SELECT DISTINCT track_id FROM downloads)"
            )
            cleared = max(0, cleared_cursor.rowcount)
            removed = max(0, removed_cursor.rowcount)
        return cleared, removed

    # ---------- 下载记录 ----------

    def create_download(self, track_id: int) -> DownloadRecord:
        now = _utc_now()
        with self._connect() as connection:
            cursor = connection.execute(
                "INSERT INTO downloads (track_id, status, created_at, updated_at) VALUES (?, ?, ?, ?)",
                (track_id, DownloadStatus.PENDING.value, now, now),
            )
            row = connection.execute(
                "SELECT * FROM downloads WHERE id = ?", (cursor.lastrowid,)
            ).fetchone()
        return _row_to_download(row)

    def get_download(self, download_id: int) -> DownloadRecord | None:
        with self._connect() as connection:
            row = connection.execute(
                "SELECT * FROM downloads WHERE id = ?", (download_id,)
            ).fetchone()
        return _row_to_download(row) if row else None

    def list_downloads(self, active_only: bool = False) -> list[DownloadRecord]:
        sql = "SELECT * FROM downloads"
        if active_only:
            sql += " WHERE status IN ('pending', 'downloading')"
        sql += " ORDER BY id"
        with self._connect() as connection:
            rows = connection.execute(sql).fetchall()
        return [_row_to_download(row) for row in rows]

    def downloads_by_track(self, track_ids: Sequence[int]) -> dict[int, list[DownloadRecord]]:
        if not track_ids:
            return {}
        placeholders = ",".join("?" for _ in track_ids)
        with self._connect() as connection:
            rows = connection.execute(
                f"SELECT * FROM downloads WHERE track_id IN ({placeholders}) ORDER BY id",
                list(track_ids),
            ).fetchall()
        grouped: dict[int, list[DownloadRecord]] = {}
        for row in rows:
            record = _row_to_download(row)
            grouped.setdefault(record.track_id, []).append(record)
        return grouped

    def find_reusable_download(self, track_id: int) -> DownloadRecord | None:
        """查找可复用的最新任务：进行中，或已完成且有文件路径。"""
        with self._connect() as connection:
            row = connection.execute(
                "SELECT * FROM downloads WHERE track_id = ? AND "
                "(status IN ('pending', 'downloading') OR (status = 'done' AND file_path IS NOT NULL)) "
                "ORDER BY id DESC LIMIT 1",
                (track_id,),
            ).fetchone()
        return _row_to_download(row) if row else None

    def update_download(
        self,
        download_id: int,
        *,
        status: str | Any = _UNSET,
        file_path: str | None | Any = _UNSET,
        format: str | None | Any = _UNSET,
        file_size: int | None | Any = _UNSET,
        error: str | None | Any = _UNSET,
    ) -> DownloadRecord | None:
        fields: dict[str, Any] = {}
        if status is not _UNSET:
            fields["status"] = status
        if file_path is not _UNSET:
            fields["file_path"] = file_path
        if format is not _UNSET:
            fields["format"] = format
        if file_size is not _UNSET:
            fields["file_size"] = file_size
        if error is not _UNSET:
            fields["error"] = error
        if not fields:
            return self.get_download(download_id)
        fields["updated_at"] = _utc_now()
        assignments = ", ".join(f"{column} = ?" for column in fields)
        values = [*fields.values(), download_id]
        with self._connect() as connection:
            connection.execute(f"UPDATE downloads SET {assignments} WHERE id = ?", values)
            row = connection.execute(
                "SELECT * FROM downloads WHERE id = ?", (download_id,)
            ).fetchone()
        return _row_to_download(row) if row else None

    def delete_download(self, download_id: int) -> None:
        with self._connect() as connection:
            connection.execute("DELETE FROM downloads WHERE id = ?", (download_id,))

    def recover_interrupted_downloads(self) -> list[int]:
        """启动恢复：把上次残留的 downloading 置为 failed，返回待重新排队的 pending 任务 id。"""
        now = _utc_now()
        with self._connect() as connection:
            connection.execute(
                "UPDATE downloads SET status = ?, error = ?, updated_at = ? WHERE status = ?",
                ("failed", "服务中断，请重试", now, DownloadStatus.DOWNLOADING.value),
            )
            rows = connection.execute(
                "SELECT id FROM downloads WHERE status = ? ORDER BY id",
                (DownloadStatus.PENDING.value,),
            ).fetchall()
        return [row["id"] for row in rows]

    # ---------- B 站视频导出记录 ----------

    def create_video_export(
        self,
        source_url: str,
        bvid: str | None,
        page: int,
        *,
        format: str = "m4a",
        batch_id: str | None = None,
        batch_index: int | None = None,
    ) -> VideoExportRecord:
        now = _utc_now()
        with self._connect() as connection:
            cursor = connection.execute(
                "INSERT INTO video_exports "
                "(source_url, bvid, page, status, format, batch_id, batch_index, created_at, updated_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (source_url, bvid, page, "pending", format, batch_id, batch_index, now, now),
            )
            row = connection.execute(
                "SELECT * FROM video_exports WHERE id = ?", (cursor.lastrowid,)
            ).fetchone()
        return _row_to_video_export(row)

    def create_video_export_batch(
        self,
        entries: list[tuple[str, str | None, int]],
        *,
        format: str = "mp4",
        batch_id: str | None = None,
    ) -> list[VideoExportRecord]:
        """单事务批量创建导出任务；entries 为 (source_url, bvid, page)，batch_index 从 1 递增。"""
        now = _utc_now()
        records: list[VideoExportRecord] = []
        with self._connect() as connection:
            for index, (source_url, bvid, page) in enumerate(entries, start=1):
                cursor = connection.execute(
                    "INSERT INTO video_exports "
                    "(source_url, bvid, page, status, format, batch_id, batch_index, created_at, updated_at) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    (source_url, bvid, page, "pending", format, batch_id, index, now, now),
                )
                row = connection.execute(
                    "SELECT * FROM video_exports WHERE id = ?", (cursor.lastrowid,)
                ).fetchone()
                records.append(_row_to_video_export(row))
        return records

    def get_video_export(self, export_id: int) -> VideoExportRecord | None:
        with self._connect() as connection:
            row = connection.execute(
                "SELECT * FROM video_exports WHERE id = ?", (export_id,)
            ).fetchone()
        return _row_to_video_export(row) if row else None

    def list_video_exports(self, active_only: bool = False) -> list[VideoExportRecord]:
        sql = "SELECT * FROM video_exports"
        if active_only:
            sql += " WHERE status IN ('pending', 'resolving', 'downloading', 'transcoding')"
        sql += " ORDER BY id DESC"
        with self._connect() as connection:
            rows = connection.execute(sql).fetchall()
        return [_row_to_video_export(row) for row in rows]

    def list_video_exports_by_batch(self, batch_id: str) -> list[VideoExportRecord]:
        with self._connect() as connection:
            rows = connection.execute(
                "SELECT * FROM video_exports WHERE batch_id = ? ORDER BY batch_index, id",
                (batch_id,),
            ).fetchall()
        return [_row_to_video_export(row) for row in rows]

    def find_reusable_video_export(
        self, source_url: str, format: str = "m4a"
    ) -> VideoExportRecord | None:
        """查找同一链接、同一格式可复用的最新任务：进行中，或已完成且有文件路径。"""
        with self._connect() as connection:
            row = connection.execute(
                "SELECT * FROM video_exports WHERE source_url = ? AND format = ? AND "
                "(status IN ('pending', 'resolving', 'downloading', 'transcoding') OR "
                "(status = 'done' AND file_path IS NOT NULL)) "
                "ORDER BY id DESC LIMIT 1",
                (source_url, format),
            ).fetchone()
        return _row_to_video_export(row) if row else None

    def update_video_export(
        self,
        export_id: int,
        *,
        bvid: str | None | Any = _UNSET,
        title: str | Any = _UNSET,
        uploader: str | Any = _UNSET,
        duration_ms: int | None | Any = _UNSET,
        cover_url: str | None | Any = _UNSET,
        audio_bitrate_kbps: int | None | Any = _UNSET,
        status: str | Any = _UNSET,
        received_bytes: int | Any = _UNSET,
        total_bytes: int | None | Any = _UNSET,
        file_path: str | None | Any = _UNSET,
        file_size: int | None | Any = _UNSET,
        error: str | None | Any = _UNSET,
        video_codec: str | None | Any = _UNSET,
        video_width: int | None | Any = _UNSET,
        video_height: int | None | Any = _UNSET,
        video_bitrate_kbps: int | None | Any = _UNSET,
    ) -> VideoExportRecord | None:
        fields: dict[str, Any] = {}
        if bvid is not _UNSET:
            fields["bvid"] = bvid
        if title is not _UNSET:
            fields["title"] = title
        if uploader is not _UNSET:
            fields["uploader"] = uploader
        if duration_ms is not _UNSET:
            fields["duration_ms"] = duration_ms
        if cover_url is not _UNSET:
            fields["cover_url"] = cover_url
        if audio_bitrate_kbps is not _UNSET:
            fields["audio_bitrate_kbps"] = audio_bitrate_kbps
        if status is not _UNSET:
            fields["status"] = status
        if received_bytes is not _UNSET:
            fields["received_bytes"] = received_bytes
        if total_bytes is not _UNSET:
            fields["total_bytes"] = total_bytes
        if file_path is not _UNSET:
            fields["file_path"] = file_path
        if file_size is not _UNSET:
            fields["file_size"] = file_size
        if error is not _UNSET:
            fields["error"] = error
        if video_codec is not _UNSET:
            fields["video_codec"] = video_codec
        if video_width is not _UNSET:
            fields["video_width"] = video_width
        if video_height is not _UNSET:
            fields["video_height"] = video_height
        if video_bitrate_kbps is not _UNSET:
            fields["video_bitrate_kbps"] = video_bitrate_kbps
        if not fields:
            return self.get_video_export(export_id)
        fields["updated_at"] = _utc_now()
        assignments = ", ".join(f"{column} = ?" for column in fields)
        values = [*fields.values(), export_id]
        with self._connect() as connection:
            connection.execute(f"UPDATE video_exports SET {assignments} WHERE id = ?", values)
            row = connection.execute(
                "SELECT * FROM video_exports WHERE id = ?", (export_id,)
            ).fetchone()
        return _row_to_video_export(row) if row else None

    def delete_video_export(self, export_id: int) -> None:
        with self._connect() as connection:
            connection.execute("DELETE FROM video_exports WHERE id = ?", (export_id,))

    def recover_interrupted_video_exports(self) -> list[int]:
        """启动恢复：把中断的活跃任务置为失败，返回待重新排队的 pending 任务 id。"""
        now = _utc_now()
        with self._connect() as connection:
            connection.execute(
                "UPDATE video_exports SET status = ?, error = ?, updated_at = ? "
                "WHERE status IN ('resolving', 'downloading', 'transcoding')",
                ("failed", "服务中断，请重试", now),
            )
            rows = connection.execute(
                "SELECT id FROM video_exports WHERE status = ? ORDER BY id", ("pending",)
            ).fetchall()
        return [row["id"] for row in rows]

    # ---------- 设置与音源开关 ----------

    def get_setting(self, key: str, default: str | None = None) -> str | None:
        with self._connect() as connection:
            row = connection.execute("SELECT value FROM settings WHERE key = ?", (key,)).fetchone()
        return row["value"] if row else default

    def set_setting(self, key: str, value: str) -> None:
        with self._connect() as connection:
            connection.execute(
                "INSERT INTO settings (key, value) VALUES (?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (key, value),
            )

    def get_source_configs(self) -> dict[str, bool]:
        with self._connect() as connection:
            rows = connection.execute("SELECT source, enabled FROM source_configs").fetchall()
        return {row["source"]: bool(row["enabled"]) for row in rows}

    def set_source_enabled(self, source: str, enabled: bool) -> None:
        with self._connect() as connection:
            connection.execute(
                "INSERT INTO source_configs (source, enabled, updated_at) VALUES (?, ?, ?) "
                "ON CONFLICT(source) DO UPDATE SET enabled = excluded.enabled, updated_at = excluded.updated_at",
                (source, int(enabled), _utc_now()),
            )
