import sqlite3
from pathlib import Path

from magic_fetch.domain.models import Track
from magic_fetch.library.repository import Repository

PENDING_ID = -(1 << 52) - 1


def make_track(source: str = "fake", track_id: str = "1", **overrides) -> Track:
    fields = {
        "source": source,
        "source_track_id": track_id,
        "title": "晴天",
        "artist": "周杰伦",
        "playable": True,
        "downloadable": True,
    }
    fields.update(overrides)
    return Track(**fields)


def new_repo(tmp_path: Path) -> Repository:
    repo = Repository(tmp_path / "music.db")
    repo.initialize()
    return repo


def test_migration_0004_adds_played_at_and_cleans_legacy_tracks(tmp_path: Path) -> None:
    db_path = tmp_path / "music.db"
    migrations_dir = Repository(db_path).migrations_dir
    conn = sqlite3.connect(db_path)
    for name in ("0001_init.sql", "0002_video_exports.sql", "0003_video_mp4_exports.sql"):
        conn.executescript((migrations_dir / name).read_text(encoding="utf-8"))
    conn.execute(
        "CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)"
    )
    conn.executemany(
        "INSERT INTO schema_migrations (version, applied_at) VALUES (?, '2026-12-20T00:00:00+00:00')",
        [(1,), (2,), (3,)],
    )
    now = "2026-12-20T00:00:00+00:00"
    for sid, title in (("1", "仅搜索"), ("2", "已下载"), ("3", "失败记录")):
        conn.execute(
            "INSERT INTO tracks (source, source_track_id, title, artist, playable, downloadable, "
            "created_at, updated_at) VALUES ('fake', ?, ?, '歌手', 1, 1, ?, ?)",
            (sid, title, now, now),
        )
    conn.execute(
        "INSERT INTO downloads (track_id, status, created_at, updated_at) VALUES (2, 'done', ?, ?)",
        (now, now),
    )
    conn.execute(
        "INSERT INTO downloads (track_id, status, created_at, updated_at) VALUES (3, 'failed', ?, ?)",
        (now, now),
    )
    conn.commit()
    conn.close()

    repo = Repository(db_path)
    repo.initialize()

    columns = {row[1] for row in sqlite3.connect(db_path).execute("PRAGMA table_info(tracks)")}
    assert "played_at" in columns
    indexes = {row[1] for row in sqlite3.connect(db_path).execute("PRAGMA index_list(tracks)")}
    assert "idx_tracks_played_at" in indexes

    records, total = repo.list_tracks()
    assert total == 2
    assert {record.title for record in records} == {"已下载", "失败记录"}
    # 不回溯旧数据：历史初始为空
    assert repo.list_tracks(played_only=True)[1] == 0
    # 下载记录不受迁移清理影响
    assert len(repo.list_downloads()) == 2


def test_insert_track_with_id_keeps_negative_id_and_autoincrement(tmp_path: Path) -> None:
    repo = new_repo(tmp_path)
    record = repo.insert_track_with_id(PENDING_ID, make_track(track_id="pending-1", title="待定曲目"))
    assert record.id == PENDING_ID
    assert record.title == "待定曲目"
    assert repo.get_track(PENDING_ID).title == "待定曲目"
    assert repo.get_track_by_key("fake", "pending-1").id == PENDING_ID

    normal = repo.upsert_tracks([make_track(track_id="normal-1")])[0]
    assert normal.id > 0
    # 显式负 id 不影响后续自增序列
    normal2 = repo.upsert_tracks([make_track(track_id="normal-2")])[0]
    assert normal2.id == normal.id + 1


def test_mark_track_played_and_history_ordering(tmp_path: Path) -> None:
    repo = new_repo(tmp_path)
    a, b, _c = repo.upsert_tracks(
        [
            make_track(track_id="1", title="A"),
            make_track(track_id="2", title="B"),
            make_track(track_id="3", title="C"),
        ]
    )
    repo.mark_track_played(a.id, "2026-12-22T01:00:00+00:00")
    repo.mark_track_played(b.id, "2026-12-22T03:00:00+00:00")
    # 重复试听只更新时间并置顶
    repo.mark_track_played(a.id, "2026-12-22T04:00:00+00:00")

    records, total = repo.list_tracks(played_only=True)
    assert total == 2
    assert [record.title for record in records] == ["A", "B"]
    # 全部曲目仍为 3 首；历史不包含未试听的 C
    assert repo.list_tracks()[1] == 3

    assert repo.list_tracks(query="A", played_only=True)[1] == 1
    assert repo.list_tracks(source="other", played_only=True)[1] == 0
    assert repo.list_tracks(played_only=True, page=1, page_size=1)[0][0].title == "A"


def test_clear_history_removes_unplayed_tracks_without_downloads(tmp_path: Path) -> None:
    repo = new_repo(tmp_path)
    a, b, c, d = repo.upsert_tracks(
        [
            make_track(track_id="1", title="A"),
            make_track(track_id="2", title="B"),
            make_track(track_id="3", title="C"),
            make_track(track_id="4", title="D"),
        ]
    )
    file_path = tmp_path / "a.mp3"
    file_path.write_bytes(b"audio")
    done = repo.create_download(a.id)
    repo.update_download(done.id, status="done", file_path=str(file_path))
    failed = repo.create_download(c.id)
    repo.update_download(failed.id, status="failed", error="失败")
    repo.mark_track_played(a.id, "2026-12-22T01:00:00+00:00")
    repo.mark_track_played(b.id, "2026-12-22T02:00:00+00:00")

    cleared, removed = repo.clear_history()
    assert (cleared, removed) == (2, 2)
    remaining = {record.title for record in repo.list_tracks()[0]}
    assert remaining == {"A", "C"}
    assert repo.list_tracks(played_only=True)[1] == 0
    # 下载记录与本地文件不受影响
    assert len(repo.list_downloads()) == 2
    assert file_path.exists()
    # 幂等
    assert repo.clear_history() == (0, 0)
