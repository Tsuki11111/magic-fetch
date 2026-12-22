from pathlib import Path

import pytest

from magic_fetch.library.repository import Repository


@pytest.fixture
def repository(tmp_path: Path) -> Repository:
    repo = Repository(tmp_path / "music.db")
    repo.initialize()
    return repo


def test_migration_0002_is_applied_and_idempotent(tmp_path: Path) -> None:
    db_path = tmp_path / "music.db"
    repo = Repository(db_path)
    repo.initialize()
    repo.initialize()
    record = repo.create_video_export("https://www.bilibili.com/video/BV1h7C1z6E3c", "BV1h7C1z6E3c", 1)
    assert record.id >= 1
    assert record.status == "pending"
    assert record.page == 1


def test_video_export_crud_and_ordering(repository: Repository) -> None:
    first = repository.create_video_export("https://www.bilibili.com/video/BV1h7C1z6E3c", "BV1h7C1z6E3c", 1)
    second = repository.create_video_export("https://www.bilibili.com/video/BV1h7C1z6E3d", None, 2)

    listed = repository.list_video_exports()
    assert [item.id for item in listed] == [second.id, first.id]
    assert repository.get_video_export(first.id) == first
    assert repository.get_video_export(9999) is None

    updated = repository.update_video_export(
        first.id,
        title="标题",
        uploader="UP主",
        duration_ms=1000,
        cover_url="https://cover",
        audio_bitrate_kbps=211,
        status="downloading",
        received_bytes=10,
        total_bytes=100,
    )
    assert updated is not None
    assert updated.title == "标题" and updated.uploader == "UP主"
    assert updated.status == "downloading" and updated.received_bytes == 10
    assert updated.bvid == "BV1h7C1z6E3c"
    assert repository.update_video_export(9999, status="failed") is None

    cleared = repository.update_video_export(first.id, file_path=None, error=None)
    assert cleared is not None and cleared.error is None

    repository.delete_video_export(second.id)
    assert repository.get_video_export(second.id) is None


def test_find_reusable_and_recover_interrupted(repository: Repository) -> None:
    url = "https://www.bilibili.com/video/BV1h7C1z6E3c"
    assert repository.find_reusable_video_export(url) is None

    pending = repository.create_video_export(url, "BV1h7C1z6E3c", 1)
    assert repository.find_reusable_video_export(url).id == pending.id

    done_no_file = repository.create_video_export(url, "BV1h7C1z6E3c", 1)
    repository.update_video_export(done_no_file.id, status="done", file_path=None)
    repository.delete_video_export(pending.id)
    assert repository.find_reusable_video_export(url) is None

    done_with_file = repository.create_video_export(url, "BV1h7C1z6E3c", 1)
    repository.update_video_export(done_with_file.id, status="done", file_path="C:/music/a.m4a")
    assert repository.find_reusable_video_export(url).id == done_with_file.id

    failed = repository.create_video_export(url, "BV1h7C1z6E3c", 1)
    repository.update_video_export(failed.id, status="failed", error="boom")
    assert repository.find_reusable_video_export(url).id == done_with_file.id

    # 启动恢复：中断的活跃任务置 failed，pending 返回重新排队
    downloading = repository.create_video_export("https://www.bilibili.com/video/BV1h7C1z6E3e", None, 1)
    repository.update_video_export(downloading.id, status="downloading")
    transcoding = repository.create_video_export("https://www.bilibili.com/video/BV1h7C1z6E3f", None, 1)
    repository.update_video_export(transcoding.id, status="transcoding")
    requeue = repository.create_video_export("https://www.bilibili.com/video/BV1h7C1z6E3g", None, 1)

    pending_ids = repository.recover_interrupted_video_exports()
    assert pending_ids == [requeue.id]
    for interrupted in (downloading, transcoding):
        record = repository.get_video_export(interrupted.id)
        assert record is not None
        assert record.status == "failed" and record.error == "服务中断，请重试"


def test_migration_0003_adds_format_fields_with_m4a_default(repository: Repository) -> None:
    legacy = repository.create_video_export(
        "https://www.bilibili.com/video/BV1h7C1z6E3c", "BV1h7C1z6E3c", 1
    )
    assert legacy.format == "m4a"
    assert legacy.batch_id is None and legacy.batch_index is None
    assert legacy.video_codec is None and legacy.video_width is None
    assert legacy.video_height is None and legacy.video_bitrate_kbps is None

    mp4 = repository.create_video_export(
        "https://www.bilibili.com/video/BV1h7C1z6E3c",
        "BV1h7C1z6E3c",
        1,
        format="mp4",
        batch_id="batch-1",
        batch_index=2,
    )
    assert mp4.format == "mp4"
    assert mp4.batch_id == "batch-1" and mp4.batch_index == 2

    updated = repository.update_video_export(
        mp4.id,
        video_codec="avc",
        video_width=1080,
        video_height=1920,
        video_bitrate_kbps=3455,
    )
    assert updated is not None
    assert (updated.video_codec, updated.video_width, updated.video_height) == ("avc", 1080, 1920)
    assert updated.video_bitrate_kbps == 3455


def test_create_batch_and_list_by_batch(repository: Repository) -> None:
    records = repository.create_video_export_batch(
        [
            ("https://www.bilibili.com/video/BV1bK411W797?p=1", "BV1bK411W797", 1),
            ("https://www.bilibili.com/video/BV1bK411W797?p=2", "BV1bK411W797", 2),
            ("https://www.bilibili.com/video/BV1bK411W797?p=3", "BV1bK411W797", 3),
        ],
        format="mp4",
        batch_id="batch-xyz",
    )
    assert [item.batch_index for item in records] == [1, 2, 3]
    assert all(item.format == "mp4" and item.batch_id == "batch-xyz" for item in records)
    assert all(item.status == "pending" and item.page == index for index, item in enumerate(records, 1))

    listed = repository.list_video_exports_by_batch("batch-xyz")
    assert [item.id for item in listed] == [item.id for item in records]
    assert repository.list_video_exports_by_batch("missing") == []


def test_reuse_is_isolated_by_format(repository: Repository) -> None:
    url = "https://www.bilibili.com/video/BV1h7C1z6E3c"
    audio = repository.create_video_export(url, "BV1h7C1z6E3c", 1)
    repository.update_video_export(audio.id, status="done", file_path="C:/music/a.m4a")

    assert repository.find_reusable_video_export(url, "m4a").id == audio.id
    assert repository.find_reusable_video_export(url, "mp4") is None

    video = repository.create_video_export(url, "BV1h7C1z6E3c", 1, format="mp4")
    repository.update_video_export(video.id, status="done", file_path="C:/music/a.mp4")
    assert repository.find_reusable_video_export(url, "m4a").id == audio.id
    assert repository.find_reusable_video_export(url, "mp4").id == video.id
