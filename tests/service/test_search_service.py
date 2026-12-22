from pathlib import Path

from magic_fetch.domain.errors import SourceTimeoutError
from magic_fetch.library.repository import Repository
from magic_fetch.service.search_service import SearchService
from magic_fetch.sources.registry import SourceRegistry
from tests.helpers import FakeSource, make_track


def make_repo(tmp_path: Path) -> Repository:
    repo = Repository(tmp_path / "music.db")
    repo.initialize()
    return repo


async def test_per_source_timeout_is_isolated(tmp_path: Path) -> None:
    good = FakeSource("good", "Good", tracks=[make_track("good", "1", title="ok")])
    slow = FakeSource("slow", "Slow", tracks=[make_track("slow", "1")], delay=1.0)
    registry = SourceRegistry()
    registry.register(good)
    registry.register(slow)
    repo = make_repo(tmp_path)
    service = SearchService(repo, registry, per_source_timeout=0.05)

    result = await service.search("x")
    await registry.aclose()

    assert [item.track.title for item in result.items] == ["ok"]
    assert result.items[0].record is None and result.items[0].id < 0
    assert repo.list_tracks()[1] == 0
    assert len(result.failures) == 1
    assert result.failures[0].source == "slow"
    assert "超时" in result.failures[0].message
    assert good.closed and slow.closed


async def test_unexpected_exception_becomes_generic_failure(tmp_path: Path) -> None:
    broken = FakeSource("broken", "Broken", error=RuntimeError("boom"))
    registry = SourceRegistry()
    registry.register(broken)
    service = SearchService(make_repo(tmp_path), registry)
    result = await service.search("x")
    assert result.items == []
    assert result.failures[0].source == "broken"
    assert result.failures[0].message == "搜索失败，请稍后重试"


async def test_source_error_message_and_disabled_source(tmp_path: Path) -> None:
    failing = FakeSource("bad", "Bad", error=SourceTimeoutError("自定义错误"))
    good = FakeSource("good", "Good", tracks=[make_track("good", "1")])
    registry = SourceRegistry()
    registry.register(failing)
    registry.register(good)
    repo = make_repo(tmp_path)
    repo.set_source_enabled("bad", False)
    service = SearchService(repo, registry)

    result = await service.search("x")
    assert result.failures == []
    assert len(result.items) == 1
    assert failing.search_calls == []

    repo.set_source_enabled("bad", True)
    result = await service.search("x")
    assert result.failures[0].message == "自定义错误"
    await registry.aclose()


async def test_empty_sources_returns_empty_result(tmp_path: Path) -> None:
    service = SearchService(make_repo(tmp_path), SourceRegistry())
    result = await service.search("x")
    assert result.items == [] and result.failures == []
