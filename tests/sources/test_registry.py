import httpx
import pytest

from music_fetch.domain.models import Track
from music_fetch.domain.source import MusicSource
from music_fetch.sources.registry import SourceRegistry, create_default_registry


class FakeSource(MusicSource):
    name = "fake"
    display_name = "Fake"

    async def search(self, keyword: str, limit: int) -> list[Track]:
        return []

    async def resolve_stream(self, track: Track):
        raise NotImplementedError

    async def resolve_download(self, track: Track):
        raise NotImplementedError


def test_registry_register_get_and_duplicate() -> None:
    registry = SourceRegistry()
    source = FakeSource()
    registry.register(source)
    assert registry.get("fake") is source
    assert registry.all() == [source]
    with pytest.raises(ValueError):
        registry.register(FakeSource())


def test_default_registry_contains_builtin_sources() -> None:
    registry = create_default_registry(transport=httpx.MockTransport(lambda r: httpx.Response(200)))
    names = [source.name for source in registry.all()]
    assert names == ["audius", "ccmixter", "netease", "qqmusic", "kugou", "kuwo", "migu"]
    public_names = {source.name for source in registry.all() if source.is_public_licensed}
    assert public_names == {"audius", "ccmixter"}
