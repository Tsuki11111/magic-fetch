import ssl
from pathlib import Path

import httpx

from magic_fetch.config import AppConfig
from magic_fetch.download.manager import DownloadManager
from magic_fetch.library.repository import Repository
from magic_fetch.sources.registry import create_default_registry
from magic_fetch.streaming.proxy import StreamProxy
from magic_fetch.tls import shared_ssl_context
from magic_fetch.video.downloader import MediaStreamDownloader
from magic_fetch.video.url import VideoUrlNormalizer


def _client_ssl_context(client: httpx.AsyncClient) -> ssl.SSLContext | None:
    return client._transport._pool._ssl_context  # type: ignore[attr-defined]


def test_shared_ssl_context_is_cached_and_verifies() -> None:
    ctx = shared_ssl_context()
    assert shared_ssl_context() is ctx
    assert isinstance(ctx, ssl.SSLContext)
    assert ctx.verify_mode == ssl.CERT_REQUIRED
    assert ctx.check_hostname is True


def test_all_default_http_clients_reuse_shared_ssl_context(tmp_path: Path) -> None:
    ctx = shared_ssl_context()
    registry = create_default_registry()
    config = AppConfig(data_dir=tmp_path)
    repo = Repository(tmp_path / "music.db")
    repo.initialize()

    clients = [source._client for source in registry.all()]
    clients.append(VideoUrlNormalizer()._client)
    clients.append(MediaStreamDownloader()._client)
    clients.append(StreamProxy(repo, registry)._client)
    clients.append(DownloadManager(repo, registry, config)._client)

    assert len(clients) == 11
    assert all(_client_ssl_context(client) is ctx for client in clients)
