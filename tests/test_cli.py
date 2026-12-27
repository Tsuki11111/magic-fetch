import sys
from pathlib import Path

import pytest

from magic_fetch.cli.main import build_parser, main
from magic_fetch.sources.registry import SourceRegistry
from tests.helpers import FakeSource, make_track


def test_parser_requires_subcommand() -> None:
    parser = build_parser()
    with pytest.raises(SystemExit):
        parser.parse_args([])


def test_parser_serve_accepts_data_dir_before_or_after_subcommand(tmp_path: Path) -> None:
    parser = build_parser()
    after = parser.parse_args(
        ["serve", "--host", "127.0.0.1", "--port", "9000", "--data-dir", str(tmp_path), "--parent-pid", "42"]
    )
    assert after.data_dir == str(tmp_path)
    assert after.port == 9000
    assert after.parent_pid == 42

    before = parser.parse_args(["--data-dir", str(tmp_path), "serve", "--port", "9000"])
    assert before.data_dir == str(tmp_path)

    default = parser.parse_args(["serve"])
    assert default.data_dir is None


def test_init_db_creates_database(tmp_path: Path, capsys) -> None:
    code = main(["--data-dir", str(tmp_path), "init-db"])
    assert code == 0
    assert (tmp_path / "music.db").exists()
    assert "数据库已初始化" in capsys.readouterr().out


def test_sources_lists_builtin_sources(tmp_path: Path, capsys) -> None:
    code = main(["--data-dir", str(tmp_path), "sources"])
    output = capsys.readouterr().out
    assert code == 0
    assert "audius" in output and "ccmixter" in output
    assert "公开授权" in output


def test_search_prints_table_and_does_not_persist(tmp_path: Path, capsys, monkeypatch) -> None:
    from magic_fetch.library.repository import Repository
    from magic_fetch.service.pending_tracks import PENDING_ID_BASE

    registry = SourceRegistry()
    registry.register(
        FakeSource(
            "fake", "Fake",
            tracks=[make_track("fake", "1", title="晴天", artist="周杰伦", duration_ms=269000)],
        )
    )
    monkeypatch.setattr("magic_fetch.cli.main.create_default_registry", lambda: registry)
    code = main(["--data-dir", str(tmp_path), "search", "晴天", "--limit", "5"])
    output = capsys.readouterr().out
    assert code == 0
    assert "晴天" in output and "周杰伦" in output and "04:29" in output
    assert str(PENDING_ID_BASE - 1) in output
    assert (tmp_path / "music.db").exists()
    repository = Repository(tmp_path / "music.db")
    assert repository.list_tracks()[1] == 0


def test_search_download_same_process_persists_and_downloads(tmp_path: Path, capsys, monkeypatch) -> None:
    import asyncio

    from magic_fetch.library.repository import Repository
    from magic_fetch.service.pending_tracks import PENDING_ID_BASE
    from magic_fetch.service.schemas import DownloadDTO

    registry = SourceRegistry()
    registry.register(
        FakeSource("fake", "Fake", tracks=[make_track("fake", "1", title="晴天")])
    )
    monkeypatch.setattr("magic_fetch.cli.main.create_default_registry", lambda: registry)

    class FakeDownloadManager:
        last = None

        def __init__(self, repository, registry, config, *, pending_store=None, **kwargs) -> None:
            self.repository = repository
            self.pending_store = pending_store
            self.tasks = {}
            FakeDownloadManager.last = self

        def start(self) -> None:
            pass

        async def stop(self) -> None:
            pass

        def create_tasks(self, track_ids):
            result = []
            for index, track_id in enumerate(track_ids, start=1):
                record = self.pending_store.persist(track_id, self.repository)
                task = DownloadDTO(
                    id=index,
                    track_id=track_id,
                    title=record.title if record else "?",
                    artist=record.artist if record else "",
                    status="done",
                    file_path=f"C:/dl/{index}.mp3",
                    received_bytes=10,
                    total_bytes=10,
                )
                self.tasks[index] = task
                result.append(task)
            return result

        def get_download(self, download_id: int):
            return self.tasks.get(download_id)

    monkeypatch.setattr("magic_fetch.cli.main.DownloadManager", FakeDownloadManager)
    code = main(["--data-dir", str(tmp_path), "search", "晴天", "--download", "1"])
    captured = capsys.readouterr()
    assert code == 0
    assert "[完成]" in captured.out
    repository = Repository(tmp_path / "music.db")
    record = repository.get_track(PENDING_ID_BASE - 1)
    assert record is not None and record.title == "晴天"
    assert asyncio.iscoroutinefunction(FakeDownloadManager.stop)

    bad_code = main(["--data-dir", str(tmp_path), "search", "晴天", "--download", "9"])
    assert bad_code == 1
    assert "序号无效" in capsys.readouterr().err


def test_search_returns_nonzero_when_empty(tmp_path: Path, capsys, monkeypatch) -> None:
    registry = SourceRegistry()
    registry.register(FakeSource("fake", "Fake", tracks=[]))
    monkeypatch.setattr("magic_fetch.cli.main.create_default_registry", lambda: registry)
    code = main(["--data-dir", str(tmp_path), "search", "nothing"])
    assert code == 1
    assert "没有找到结果" in capsys.readouterr().out


def test_parser_accepts_video_subcommand() -> None:
    parser = build_parser()
    args = parser.parse_args(["video", "BV1h7C1z6E3c"])
    assert args.command == "video"
    assert args.url == "BV1h7C1z6E3c"
    assert args.format == "m4a"

    mp4 = parser.parse_args(["video", "BV1h7C1z6E3c", "--format", "mp4"])
    assert mp4.format == "mp4"


def test_video_command_waits_for_export_and_prints_path(tmp_path: Path, capsys, monkeypatch) -> None:
    from magic_fetch.service.schemas import VideoExportDTO
    from magic_fetch.video.models import VideoRef

    class FakeManager:
        instances: list["FakeManager"] = []

        def __init__(self, *args, **kwargs) -> None:
            self.started = False
            self.stopped = False
            self.polls = 0
            self.formats: list[str] = []
            FakeManager.instances.append(self)

        def start(self) -> None:
            self.started = True

        async def stop(self) -> None:
            self.stopped = True

        async def create_export(self, url: str, format: str = "m4a") -> VideoExportDTO:
            self.formats.append(format)
            return VideoExportDTO(
                id=7,
                source_url="https://www.bilibili.com/video/BV1h7C1z6E3c",
                status="pending",
                created_at="t",
                updated_at="t",
            )

        def get_export(self, export_id: int) -> VideoExportDTO:
            self.polls += 1
            if self.polls == 1:
                return VideoExportDTO(
                    id=7,
                    source_url="https://www.bilibili.com/video/BV1h7C1z6E3c",
                    status="downloading",
                    received_bytes=50,
                    total_bytes=100,
                    created_at="t",
                    updated_at="t",
                )
            return VideoExportDTO(
                id=7,
                source_url="https://www.bilibili.com/video/BV1h7C1z6E3c",
                title="测试视频",
                uploader="测试UP主",
                status="done",
                file_path="C:/music/测试UP主 - 测试视频 [B站].m4a",
                file_size=100,
                created_at="t",
                updated_at="t",
            )

    class FakeNormalizer:
        def __init__(self, *args, **kwargs) -> None:
            self.closed = False

        async def normalize(self, raw: str) -> VideoRef:
            return VideoRef(
                video_id="BV1h7C1z6E3c",
                page=1,
                canonical_url="https://www.bilibili.com/video/BV1h7C1z6E3c",
                original_url=raw,
            )

        async def aclose(self) -> None:
            self.closed = True

    monkeypatch.setattr("magic_fetch.cli.main.VideoExportManager", FakeManager)
    monkeypatch.setattr("magic_fetch.cli.main.VideoUrlNormalizer", FakeNormalizer)
    monkeypatch.setattr("magic_fetch.cli.main.YtDlpVideoResolver", lambda: object())
    monkeypatch.setattr("magic_fetch.cli.main.SystemMediaToolchain", lambda **kwargs: object())
    monkeypatch.setattr("magic_fetch.cli.main.MediaStreamDownloader", lambda: object())

    code = main(["--data-dir", str(tmp_path), "video", "BV1h7C1z6E3c"])
    output = capsys.readouterr().out
    assert code == 0
    assert "测试UP主 - 测试视频 [B站].m4a" in output
    assert "[完成]" in output
    manager = FakeManager.instances[0]
    assert manager.started and manager.stopped
    assert manager.formats == ["m4a"]


def _patch_video_command(monkeypatch, normalizer_cls, manager_cls) -> None:
    monkeypatch.setattr("magic_fetch.cli.main.VideoExportManager", manager_cls)
    monkeypatch.setattr("magic_fetch.cli.main.VideoUrlNormalizer", normalizer_cls)
    monkeypatch.setattr("magic_fetch.cli.main.YtDlpVideoResolver", lambda: object())
    monkeypatch.setattr("magic_fetch.cli.main.SystemMediaToolchain", lambda **kwargs: object())
    monkeypatch.setattr("magic_fetch.cli.main.MediaStreamDownloader", lambda: object())


def _make_normalizer(target):
    class FakeNormalizer:
        def __init__(self, *args, **kwargs) -> None:
            pass

        async def normalize(self, raw: str):
            return target

        async def aclose(self) -> None:
            pass

    return FakeNormalizer


def test_video_command_mp4_explicit_page_uses_single_export(tmp_path: Path, capsys, monkeypatch) -> None:
    from magic_fetch.service.schemas import VideoExportDTO
    from magic_fetch.video.models import VideoRef

    class FakeManager:
        instances: list["FakeManager"] = []

        def __init__(self, *args, **kwargs) -> None:
            self.formats: list[str] = []
            self.batch_calls = 0
            FakeManager.instances.append(self)

        def start(self) -> None:
            pass

        async def stop(self) -> None:
            pass

        async def create_batch(self, url: str, format: str = "mp4"):
            self.batch_calls += 1
            raise AssertionError("显式 ?p= 链接应按单条导出")

        async def create_export(self, url: str, format: str = "m4a") -> VideoExportDTO:
            self.formats.append(format)
            return VideoExportDTO(
                id=9, source_url=url, status="pending", format=format, created_at="t", updated_at="t"
            )

        def get_export(self, export_id: int) -> VideoExportDTO:
            return VideoExportDTO(
                id=9,
                source_url="https://www.bilibili.com/video/BV1h7C1z6E3c?p=2",
                title="测试视频",
                uploader="测试UP主",
                status="done",
                format="mp4",
                file_path="C:/music/测试UP主 - 测试视频 [B站].mp4",
                created_at="t",
                updated_at="t",
            )

    target = VideoRef(
        video_id="BV1h7C1z6E3c",
        page=2,
        canonical_url="https://www.bilibili.com/video/BV1h7C1z6E3c?p=2",
        original_url="BV1h7C1z6E3c?p=2",
        page_explicit=True,
    )
    _patch_video_command(monkeypatch, _make_normalizer(target), FakeManager)
    code = main(["--data-dir", str(tmp_path), "video", "BV1h7C1z6E3c?p=2", "--format", "mp4"])
    output = capsys.readouterr().out
    assert code == 0
    assert ".mp4" in output and "[完成]" in output
    manager = FakeManager.instances[0]
    assert manager.formats == ["mp4"] and manager.batch_calls == 0


def test_video_command_mp4_falls_back_to_single_when_not_playlist(
    tmp_path: Path, capsys, monkeypatch
) -> None:
    from magic_fetch.service.errors import ApiError
    from magic_fetch.service.schemas import VideoExportDTO
    from magic_fetch.video.models import VideoRef

    class FakeManager:
        instances: list["FakeManager"] = []

        def __init__(self, *args, **kwargs) -> None:
            self.formats: list[str] = []
            self.batch_calls = 0
            FakeManager.instances.append(self)

        def start(self) -> None:
            pass

        async def stop(self) -> None:
            pass

        async def create_batch(self, url: str, format: str = "mp4"):
            self.batch_calls += 1
            raise ApiError(400, "NOT_PLAYLIST", "该链接不是多 P 视频或合集，请使用单条导出")

        async def create_export(self, url: str, format: str = "m4a") -> VideoExportDTO:
            self.formats.append(format)
            return VideoExportDTO(
                id=5, source_url=url, status="pending", format=format, created_at="t", updated_at="t"
            )

        def get_export(self, export_id: int) -> VideoExportDTO:
            return VideoExportDTO(
                id=5,
                source_url="https://www.bilibili.com/video/BV1h7C1z6E3c",
                title="测试视频",
                uploader="测试UP主",
                status="done",
                format="mp4",
                file_path="C:/music/测试UP主 - 测试视频 [B站].mp4",
                created_at="t",
                updated_at="t",
            )

    target = VideoRef(
        video_id="BV1h7C1z6E3c",
        page=1,
        canonical_url="https://www.bilibili.com/video/BV1h7C1z6E3c",
        original_url="BV1h7C1z6E3c",
    )
    _patch_video_command(monkeypatch, _make_normalizer(target), FakeManager)
    code = main(["--data-dir", str(tmp_path), "video", "BV1h7C1z6E3c", "--format", "mp4"])
    output = capsys.readouterr().out
    assert code == 0
    assert ".mp4" in output
    manager = FakeManager.instances[0]
    assert manager.batch_calls == 1 and manager.formats == ["mp4"]


def test_video_command_mp4_batch_prints_progress_and_summary(
    tmp_path: Path, capsys, monkeypatch
) -> None:
    from magic_fetch.service.schemas import VideoExportDTO
    from magic_fetch.video.models import VideoRef

    class FakeManager:
        instances: list["FakeManager"] = []

        def __init__(self, *args, **kwargs) -> None:
            self.batch_formats: list[str] = []
            FakeManager.instances.append(self)

        def start(self) -> None:
            pass

        async def stop(self) -> None:
            pass

        async def create_batch(self, url: str, format: str = "mp4"):
            self.batch_formats.append(format)
            items = [
                VideoExportDTO(
                    id=index,
                    source_url=f"https://www.bilibili.com/video/BV1bK411W797?p={index}",
                    status="pending",
                    format="mp4",
                    batch_id="batch123",
                    batch_index=index,
                    created_at="t",
                    updated_at="t",
                )
                for index in (1, 2)
            ]
            return "batch123", items

        def get_export(self, export_id: int) -> VideoExportDTO:
            return VideoExportDTO(
                id=export_id,
                source_url=f"https://www.bilibili.com/video/BV1bK411W797?p={export_id}",
                title=f"第{export_id}P",
                uploader="测试UP主",
                status="done",
                format="mp4",
                batch_id="batch123",
                batch_index=export_id,
                file_path=f"C:/music/测试UP主 - 第{export_id}P [B站].mp4",
                created_at="t",
                updated_at="t",
            )

    target = VideoRef(
        video_id="BV1bK411W797",
        page=1,
        canonical_url="https://www.bilibili.com/video/BV1bK411W797",
        original_url="BV1bK411W797",
    )
    _patch_video_command(monkeypatch, _make_normalizer(target), FakeManager)
    code = main(["--data-dir", str(tmp_path), "video", "BV1bK411W797", "--format", "mp4"])
    output = capsys.readouterr().out
    assert code == 0
    assert "批量导出：共 2 项" in output
    assert "[1/2] [完成]" in output and "[2/2] [完成]" in output
    assert "[汇总] 成功 2 / 2" in output
    assert FakeManager.instances[0].batch_formats == ["mp4"]


def test_video_command_m4a_rejects_collection_link(tmp_path: Path, capsys, monkeypatch) -> None:
    from magic_fetch.video.models import CollectionRef

    class FakeManager:
        def __init__(self, *args, **kwargs) -> None:
            pass

        def start(self) -> None:
            pass

        async def stop(self) -> None:
            pass

        async def create_export(self, url: str, format: str = "m4a"):
            raise AssertionError("合集链接不应走单条导出")

    target = CollectionRef(
        mid="2142762",
        sid="3662502",
        canonical_url="https://space.bilibili.com/2142762/lists/3662502?type=season",
        original_url="https://space.bilibili.com/2142762/lists/3662502",
    )
    _patch_video_command(monkeypatch, _make_normalizer(target), FakeManager)
    code = main(
        ["--data-dir", str(tmp_path), "video", "https://space.bilibili.com/2142762/lists/3662502"]
    )
    captured = capsys.readouterr()
    assert code == 1
    assert "合集链接请使用 --format mp4" in captured.err
