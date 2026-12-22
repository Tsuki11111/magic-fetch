from pathlib import Path

from magic_fetch.library.repository import Repository
from magic_fetch.service.pending_tracks import PENDING_ID_BASE, PendingTrackStore
from tests.helpers import make_track


def _repo(tmp_path: Path) -> Repository:
    repo = Repository(tmp_path / "music.db")
    repo.initialize()
    return repo


def test_pending_store_session_dedupe_and_persist(tmp_path: Path) -> None:
    repo = _repo(tmp_path)
    store = PendingTrackStore()
    first = make_track("fake", "1", title="晴天")
    duplicate = make_track("fake", "1", title="晴天（重复）")
    second = make_track("fake", "2", title="稻香")

    id1 = store.add(first)
    assert id1 == PENDING_ID_BASE - 1
    # 同一会话同 (source, source_track_id) 去重
    assert store.add(duplicate) == id1
    id2 = store.add(second)
    assert id2 < id1
    assert len(store) == 2
    assert store.get(id1).title == "晴天"
    assert store.get(12345) is None

    # 落库保持原临时 ID，并移出待定表
    record = store.persist(id1, repo)
    assert record is not None and record.id == id1 and record.title == "晴天"
    assert repo.get_track(id1).id == id1
    assert store.get(id1) is None
    assert len(store) == 1
    assert store.persist(id1, repo) is None


def test_pending_store_begin_session_and_clear(tmp_path: Path) -> None:
    repo = _repo(tmp_path)
    store = PendingTrackStore()
    id1 = store.add(make_track("fake", "1"))
    assert store.begin_session() == 1
    assert len(store) == 0
    assert store.get(id1) is None

    # 新会话的临时 ID 不复用旧值
    id2 = store.add(make_track("fake", "1"))
    assert id2 < id1
    id3 = store.add(make_track("fake", "2"))
    assert store.clear() == 2
    assert store.clear() == 0
    assert store.persist(id2, repo) is None
    assert store.add(make_track("fake", "2")) < id3
