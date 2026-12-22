"""音源配置服务：列出内置音源与启停开关。"""

from __future__ import annotations

from magic_fetch.library.repository import Repository
from magic_fetch.service.errors import ApiError
from magic_fetch.service.schemas import SourceDTO
from magic_fetch.sources.registry import SourceRegistry


class SourceService:
    def __init__(self, repository: Repository, registry: SourceRegistry) -> None:
        self._repository = repository
        self._registry = registry

    def list_sources(self) -> list[SourceDTO]:
        configs = self._repository.get_source_configs()
        return [
            SourceDTO(
                name=source.name,
                display_name=source.display_name,
                is_public_licensed=source.is_public_licensed,
                enabled=configs.get(source.name, True),
            )
            for source in self._registry.all()
        ]

    def set_enabled(self, name: str, enabled: bool) -> SourceDTO:
        source = self._registry.get(name)
        if source is None:
            raise ApiError(404, "SOURCE_NOT_FOUND", "音源不存在")
        self._repository.set_source_enabled(name, enabled)
        return SourceDTO(
            name=source.name,
            display_name=source.display_name,
            is_public_licensed=source.is_public_licensed,
            enabled=enabled,
        )
