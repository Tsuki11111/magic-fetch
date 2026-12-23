from pathlib import Path

import pytest

from magic_fetch.domain.models import DownloadStatus, Track
from magic_fetch.library.repository import Repository


@pytest.fixture
def repository(tmp_path: Path) -> Repository:
    repo = Repository(tmp_path / "music.db")
    repo.initialize()
    return repo


def make_track(source: str = "audius", track_id: str = "t1", **overrides) -> Track:
    fields = {
        "source": source,
        "source_track_id": track_id,
        "title": "晴天",
        "artist": "周杰伦",
        "album": "叶惠美",
        "duration_ms": 269000,
        "cover_url": "https://example.com/cover.jpg",
        "playable": True,
        "downloadable": True,
        "license": "测试授权",
        "source_url": "https://example.com/track",
        "extra": {"k": "v"},
    }
    fields.update(overrides)
    return Track(**fields)


def test_lowest_negative_track_id_reports_smallest_persisted_negative(repository: Repository) -> None:
    assert repository.lowest_negative_track_id() is None
    assert repository.upsert_tracks([make_track(track_id="p1")])[0].id > 0
    assert repository.lowest_negative_track_id() is None

    # 库尚未初始化时返回 None，而不是抛错
    assert Repository(repository.db_path.parent / "fresh.db").lowest_negative_track_id() is None

    repository.insert_track_with_id(-4503599627370519, make_track(track_id="n1"))
    repository.insert_track_with_id(-4503599627370521, make_track(track_id="n2"))
    assert repository.lowest_negative_track_id() == -4503599627370521


def test_initialize_is_idempotent(tmp_path: Path) -> None:
    db_path = tmp_path / "music.db"
    repo = Repository(db_path)
    repo.initialize()
    repo.initialize()
    assert db_path.exists()


def test_upsert_tracks_is_idempotent_and_updates_fields(repository: Repository) -> None:
    first = repository.upsert_tracks([make_track()])
    second = repository.upsert_tracks([make_track(title="晴天（更新）")])
    assert first[0].id == second[0].id
    records, total = repository.list_tracks()
    assert total == 1
    assert records[0].title == "晴天（更新）"
    assert records[0].extra == {"k": "v"}


def test_list_tracks_search_chinese_and_filters(repository: Repository) -> None:
    repository.upsert_tracks(
        [
            make_track(source="audius", track_id="t1", title="晴天", artist="周杰伦"),
            make_track(source="netease", track_id="t2", title="稻香", artist="周杰伦"),
            make_track(source="netease", track_id="t3", title="Lofi Mix", artist="DJ"),
        ]
    )
    found, total = repository.list_tracks(query="周杰伦")
    assert total == 2
    assert {record.title for record in found} == {"晴天", "稻香"}

    song, total = repository.list_tracks(query="晴天")
    assert total == 1 and song[0].source == "audius"

    netease, total = repository.list_tracks(source="netease")
    assert total ==2
    assert all(record.source == "netease" for record in netease)

    # LIKE 通配符按字面匹配
    _, total = repository.list_tracks(query="%")
    assert total == 0


def test_list_tracks_download_status_filter(repository: Repository) -> None:
    records = repository.upsert_tracks([make_track(track_id="t1"), make_track(track_id="t2")])
    task = repository.create_download(records[0].id)
    repository.update_download(task.id, status=DownloadStatus.DONE.value, file_path="x.mp3")

    downloaded, total = repository.list_tracks(status="downloaded")
    assert total == 1 and downloaded[0].id == records[0].id

    remaining, total = repository.list_tracks(status="not_downloaded")
    assert total == 1 and remaining[0].id == records[1].id


def test_list_tracks_pagination(repository: Repository) -> None:
    repository.upsert_tracks([make_track(track_id=str(i)) for i in range(5)])
    page1, total = repository.list_tracks(page=1, page_size=2)
    page2, _ = repository.list_tracks(page=2, page_size=2)
    assert total == 5
    assert len(page1) == 2 and len(page2) == 2
    assert {item.id for item in page1}.isdisjoint({item.id for item in page2})


def test_download_lifecycle_and_reusable_lookup(repository: Repository) -> None:
    track = repository.upsert_tracks([make_track()])[0]
    task = repository.create_download(track.id)
    assert task.status == "pending"
    assert repository.find_reusable_download(track.id).id == task.id

    updated = repository.update_download(task.id, status="done", file_path="a.mp3", format="mp3", file_size=123)
    assert updated.status == "done" and updated.file_size == 123
    assert repository.find_reusable_download(track.id).id == task.id

    listed = repository.downloads_by_track([track.id])
    assert [record.id for record in listed[track.id]] == [task.id]

    repository.delete_download(task.id)
    assert repository.get_download(task.id) is None


def test_recover_interrupted_downloads(repository: Repository) -> None:
    tracks = repository.upsert_tracks([make_track(track_id="t1"), make_track(track_id="t2")])
    stuck = repository.create_download(tracks[0].id)
    repository.update_download(stuck.id, status="downloading")
    pending = repository.create_download(tracks[1].id)

    pending_ids = repository.recover_interrupted_downloads()
    assert pending_ids == [pending.id]
    assert repository.get_download(stuck.id).status == "failed"
    assert repository.get_download(stuck.id).error == "服务中断，请重试"


def test_settings_and_source_configs(repository: Repository) -> None:
    assert repository.get_setting("download_dir") is None
    repository.set_setting("download_dir", "D:/music")
    repository.set_setting("download_dir", "D:/music2")
    assert repository.get_setting("download_dir") == "D:/music2"

    assert repository.get_source_configs() == {}
    repository.set_source_enabled("netease", False)
    repository.set_source_enabled("netease", True)
    assert repository.get_source_configs() == {"netease": True}
