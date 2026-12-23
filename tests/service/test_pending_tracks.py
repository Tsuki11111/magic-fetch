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


def test_pending_store_for_repository_continues_below_persisted_ids(tmp_path: Path) -> None:
    repo = _repo(tmp_path)
    first_session = PendingTrackStore.for_repository(repo)
    old_id = first_session.add(make_track("fake", "1", title="旧待定曲目"))
    assert old_id == PENDING_ID_BASE - 1
    assert first_session.persist(old_id, repo).id == old_id

    # 模拟服务重启：新会话跳过库中已落库的负 ID，不与旧曲目撞号
    restarted = PendingTrackStore.for_repository(repo)
    new_id = restarted.add(make_track("fake", "2", title="新待定曲目"))
    assert new_id == old_id - 1
    record = restarted.persist(new_id, repo)
    assert record is not None and record.id == new_id and record.title == "新待定曲目"
    assert repo.get_track(old_id).title == "旧待定曲目"


def test_pending_store_for_repository_without_negative_ids_starts_at_base(tmp_path: Path) -> None:
    repo = _repo(tmp_path)
    positive = repo.upsert_tracks([make_track("fake", "pos", title="普通曲目")])[0]
    assert positive.id > 0
    store = PendingTrackStore.for_repository(repo)
    assert store.add(make_track("fake", "1")) == PENDING_ID_BASE - 1

    # 库尚未初始化（例如首次启动时 create_app 先于 initialize 构造待定表）也不报错
    uninitialized = Repository(tmp_path / "missing-parent" / "music.db")
    assert uninitialized.lowest_negative_track_id() is None
    assert PendingTrackStore.for_repository(uninitialized).add(make_track("fake", "1")) == PENDING_ID_BASE - 1
