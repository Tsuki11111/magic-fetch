"""FastAPI 应用：本地侧车服务，仅监听 127.0.0.1，除健康检查外均需 token。"""

from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from pathlib import Path
from typing import AsyncIterator

from fastapi import APIRouter, Depends, FastAPI, Header, Query, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response, StreamingResponse
from starlette.background import BackgroundTask
from starlette.exceptions import HTTPException as StarletteHTTPException

from magic_fetch import __version__
from magic_fetch.config import AppConfig
from magic_fetch.download.manager import DownloadManager
from magic_fetch.library.repository import Repository
from magic_fetch.service.context import AppContext
from magic_fetch.service.errors import ApiError
from magic_fetch.service.library_service import LibraryService
from magic_fetch.service.pending_tracks import PendingTrackStore
from magic_fetch.service.schemas import (
    DownloadCreateRequest,
    DownloadCreateResponse,
    DownloadDTO,
    DownloadListResponse,
    HistoryClearDTO,
    LibraryResponse,
    SearchResponse,
    SearchSessionClearDTO,
    SettingsDTO,
    SettingsUpdate,
    SourceDTO,
    SourceFailureDTO,
    SourceUpdate,
    VideoExportBatchCreateRequest,
    VideoExportBatchDTO,
    VideoExportCleanupDTO,
    VideoExportCreateRequest,
    VideoExportDTO,
    VideoExportListResponse,
    VideoInfoDTO,
    VideoResolveRequest,
    VideoToolsDTO,
)
from magic_fetch.service.search_service import SearchService
from magic_fetch.service.source_service import SourceService
from magic_fetch.service.video_service import VideoService
from magic_fetch.sources.registry import SourceRegistry, create_default_registry
from magic_fetch.streaming.proxy import StreamProxy
from magic_fetch.video.downloader import MediaStreamDownloader
from magic_fetch.video.manager import VideoExportManager
from magic_fetch.video.resolver import VideoResolver, YtDlpVideoResolver
from magic_fetch.video.tools import MediaToolchain, SystemMediaToolchain
from magic_fetch.video.url import VideoUrlNormalizer

logger = logging.getLogger(__name__)


def create_app(
    config: AppConfig,
    *,
    registry: SourceRegistry | None = None,
    repository: Repository | None = None,
    stream_proxy: StreamProxy | None = None,
    download_manager: DownloadManager | None = None,
    per_source_timeout: float = 8.0,
    video_normalizer: VideoUrlNormalizer | None = None,
    video_resolver: VideoResolver | None = None,
    media_toolchain: MediaToolchain | None = None,
    video_downloader: MediaStreamDownloader | None = None,
    video_manager: VideoExportManager | None = None,
    pending_store: PendingTrackStore | None = None,
) -> FastAPI:
    source_registry = registry or create_default_registry()
    repo = repository or Repository(config.db_path)
    normalizer = video_normalizer or VideoUrlNormalizer()
    resolver = video_resolver or YtDlpVideoResolver()
    toolchain = media_toolchain or SystemMediaToolchain(data_dir=config.data_dir)
    downloader = video_downloader or MediaStreamDownloader()
    export_manager = video_manager or VideoExportManager(
        repo, config, normalizer, resolver, toolchain, downloader
    )
    store = pending_store if pending_store is not None else PendingTrackStore.for_repository(repo)
    context = AppContext(
        config=config,
        repository=repo,
        registry=source_registry,
        pending_store=store,
        search_service=SearchService(
            repo, source_registry, pending_store=store, per_source_timeout=per_source_timeout
        ),
        library_service=LibraryService(repo),
        source_service=SourceService(repo, source_registry),
        stream_proxy=stream_proxy or StreamProxy(repo, source_registry, pending_store=store),
        download_manager=download_manager
        or DownloadManager(repo, source_registry, config, pending_store=store),
        video_service=VideoService(normalizer, resolver, toolchain),
        video_manager=export_manager,
    )

    @asynccontextmanager
    async def lifespan(_: FastAPI) -> AsyncIterator[None]:
        context.config.ensure_directories()
        context.repository.initialize()
        context.download_manager.start()
        context.video_manager.start()
        try:
            yield
        finally:
            await context.video_manager.stop()
            await context.video_service.aclose()
            await context.download_manager.stop()
            await context.stream_proxy.aclose()
            await context.registry.aclose()

    app = FastAPI(title="magic-fetch", version=__version__, lifespan=lifespan)
    app.state.ctx = context

    _register_error_handlers(app)

    def get_ctx(request: Request) -> AppContext:
        return request.app.state.ctx

    def token_matches(ctx: AppContext, candidate: str | None) -> bool:
        expected = ctx.config.token
        return bool(expected) and candidate == expected

    def require_token(
        request: Request,
        x_magic_fetch_token: str | None = Header(default=None, alias="X-Magic-Fetch-Token"),
        x_music_fetch_token: str | None = Header(default=None, alias="X-Music-Fetch-Token"),
    ) -> AppContext:
        ctx = get_ctx(request)
        # 兼容旧版请求头 X-Music-Fetch-Token
        if not (token_matches(ctx, x_magic_fetch_token) or token_matches(ctx, x_music_fetch_token)):
            raise ApiError(401, "UNAUTHORIZED", "缺少或错误的访问 token")
        return ctx

    def require_stream_token(
        request: Request,
        x_magic_fetch_token: str | None = Header(default=None, alias="X-Magic-Fetch-Token"),
        x_music_fetch_token: str | None = Header(default=None, alias="X-Music-Fetch-Token"),
        token: str | None = Query(default=None),
    ) -> AppContext:
        ctx = get_ctx(request)
        if not (
            token_matches(ctx, x_magic_fetch_token)
            or token_matches(ctx, x_music_fetch_token)
            or token_matches(ctx, token)
        ):
            raise ApiError(401, "UNAUTHORIZED", "缺少或错误的访问 token")
        return ctx

    def settings_dto(ctx: AppContext) -> SettingsDTO:
        download_dir = ctx.repository.get_setting("download_dir") or str(
            ctx.config.default_download_dir
        )
        return SettingsDTO(download_dir=download_dir, data_dir=str(ctx.config.data_dir))

    router = APIRouter(prefix="/api")

    @router.get("/health")
    async def health(ctx: AppContext = Depends(get_ctx)) -> dict[str, str]:
        return {"status": "ok", "version": __version__, "data_dir": str(ctx.config.data_dir)}

    @router.get("/sources")
    async def list_sources(ctx: AppContext = Depends(require_token)) -> list[SourceDTO]:
        return ctx.source_service.list_sources()

    @router.patch("/sources/{name}")
    async def update_source(
        name: str, body: SourceUpdate, ctx: AppContext = Depends(require_token)
    ) -> SourceDTO:
        return ctx.source_service.set_enabled(name, body.enabled)

    @router.get("/search")
    async def search(
        q: str = Query(..., min_length=1, max_length=100),
        limit: int = Query(default=20, ge=1, le=50),
        sources: str | None = Query(default=None),
        ctx: AppContext = Depends(require_token),
    ) -> SearchResponse:
        keyword = q.strip()
        if not keyword:
            raise ApiError(400, "INVALID_QUERY", "搜索关键词不能为空")
        source_filter = (
            [item.strip() for item in sources.split(",") if item.strip()] if sources else None
        )
        result = await ctx.search_service.search(keyword, limit=limit, sources=source_filter)
        dtos = []
        for item in result.items:
            if item.record is not None:
                dtos.append(ctx.library_service.to_dtos([item.record])[0])
            else:
                dtos.append(ctx.library_service.pending_to_dto(item.id, item.track))
        failures = [
            SourceFailureDTO(source=failure.source, message=failure.message)
            for failure in result.failures
        ]
        return SearchResponse(items=dtos, failures=failures)

    @router.delete("/search/session")
    async def clear_search_session(
        ctx: AppContext = Depends(require_token),
    ) -> SearchSessionClearDTO:
        return SearchSessionClearDTO(removed=ctx.pending_store.clear())

    @router.get("/library")
    async def library(
        q: str | None = Query(default=None),
        source: str | None = Query(default=None),
        status: str = Query(default="all", pattern="^(all|downloaded|not_downloaded)$"),
        page: int = Query(default=1, ge=1),
        page_size: int = Query(default=50, ge=1, le=200),
        ctx: AppContext = Depends(require_token),
    ) -> LibraryResponse:
        items, total = ctx.library_service.list_tracks(
            query=q, source=source, status=status, page=page, page_size=page_size
        )
        return LibraryResponse(items=items, total=total)

    @router.delete("/library/history")
    async def clear_history(ctx: AppContext = Depends(require_token)) -> HistoryClearDTO:
        cleared, removed_tracks = ctx.library_service.clear_history()
        return HistoryClearDTO(cleared=cleared, removed_tracks=removed_tracks)

    @router.get("/settings")
    async def get_settings(ctx: AppContext = Depends(require_token)) -> SettingsDTO:
        return settings_dto(ctx)

    @router.put("/settings")
    async def update_settings(
        body: SettingsUpdate, ctx: AppContext = Depends(require_token)
    ) -> SettingsDTO:
        raw = body.download_dir.strip()
        if not raw:
            raise ApiError(400, "INVALID_DOWNLOAD_DIR", "下载目录不能为空")
        target = Path(raw).expanduser()
        try:
            target.mkdir(parents=True, exist_ok=True)
            probe = target / ".magic-fetch-write-test"
            probe.write_text("ok", encoding="utf-8")
            probe.unlink()
        except OSError as error:
            raise ApiError(400, "INVALID_DOWNLOAD_DIR", "下载目录不可写，请选择其他目录") from error
        ctx.repository.set_setting("download_dir", str(target.resolve()))
        return settings_dto(ctx)

    @router.api_route("/stream/{track_id}", methods=["GET", "HEAD"])
    async def stream_track(
        track_id: int,
        request: Request,
        ctx: AppContext = Depends(require_stream_token),
    ) -> Response:
        handle = await ctx.stream_proxy.open_stream(
            track_id, method=request.method, range_header=request.headers.get("range")
        )
        if request.method.upper() == "HEAD" or handle.body is None:
            return Response(status_code=handle.status_code, headers=handle.headers)
        return StreamingResponse(
            handle.body,
            status_code=handle.status_code,
            headers=handle.headers,
            background=BackgroundTask(handle.close),
        )

    @router.post("/downloads")
    async def create_downloads(
        body: DownloadCreateRequest, ctx: AppContext = Depends(require_token)
    ) -> DownloadCreateResponse:
        tasks = ctx.download_manager.create_tasks(body.track_ids)
        return DownloadCreateResponse(tasks=tasks)

    @router.get("/downloads")
    async def list_downloads(
        active: int = Query(default=0, ge=0, le=1),
        ctx: AppContext = Depends(require_token),
    ) -> DownloadListResponse:
        items = ctx.download_manager.list_downloads(active_only=bool(active))
        return DownloadListResponse(items=items)

    @router.post("/downloads/{download_id}/retry")
    async def retry_download(
        download_id: int, ctx: AppContext = Depends(require_token)
    ) -> DownloadDTO:
        return ctx.download_manager.retry(download_id)

    @router.post("/downloads/{download_id}/cancel")
    async def cancel_download(
        download_id: int, ctx: AppContext = Depends(require_token)
    ) -> DownloadDTO:
        return ctx.download_manager.cancel(download_id)

    @router.delete("/tracks/{track_id}/file")
    async def delete_track_file(
        track_id: int, ctx: AppContext = Depends(require_token)
    ) -> dict[str, bool]:
        ctx.library_service.delete_local_file(track_id)
        return {"removed": True}

    @router.get("/video/tools")
    async def get_video_tools(ctx: AppContext = Depends(require_token)) -> VideoToolsDTO:
        return await ctx.video_service.tools_status()

    @router.post("/video/resolve")
    async def resolve_video(
        body: VideoResolveRequest, ctx: AppContext = Depends(require_token)
    ) -> VideoInfoDTO:
        return await ctx.video_service.resolve(body.url)

    @router.post("/video/exports")
    async def create_video_export(
        body: VideoExportCreateRequest, ctx: AppContext = Depends(require_token)
    ) -> VideoExportDTO:
        return await ctx.video_manager.create_export(body.url, format=body.format)

    @router.post("/video/exports/batch")
    async def create_video_export_batch(
        body: VideoExportBatchCreateRequest, ctx: AppContext = Depends(require_token)
    ) -> VideoExportBatchDTO:
        batch_id, items = await ctx.video_manager.create_batch(body.url, format=body.format)
        return VideoExportBatchDTO(batch_id=batch_id, items=items)

    @router.post("/video/exports/batch/{batch_id}/cancel")
    async def cancel_video_export_batch(
        batch_id: str, ctx: AppContext = Depends(require_token)
    ) -> VideoExportListResponse:
        return VideoExportListResponse(items=ctx.video_manager.cancel_batch(batch_id))

    @router.post("/video/exports/cleanup")
    async def cleanup_video_exports(
        ctx: AppContext = Depends(require_token),
    ) -> VideoExportCleanupDTO:
        return VideoExportCleanupDTO(removed=ctx.video_manager.clear_finished_exports())

    @router.get("/video/exports")
    async def list_video_exports(
        active: int = Query(default=0, ge=0, le=1),
        ctx: AppContext = Depends(require_token),
    ) -> VideoExportListResponse:
        return VideoExportListResponse(
            items=ctx.video_manager.list_exports(active_only=bool(active))
        )

    @router.post("/video/exports/{export_id}/retry")
    async def retry_video_export(
        export_id: int, ctx: AppContext = Depends(require_token)
    ) -> VideoExportDTO:
        return ctx.video_manager.retry(export_id)

    @router.post("/video/exports/{export_id}/cancel")
    async def cancel_video_export(
        export_id: int, ctx: AppContext = Depends(require_token)
    ) -> VideoExportDTO:
        return ctx.video_manager.cancel(export_id)

    @router.delete("/video/exports/{export_id}/file")
    async def delete_video_export_file(
        export_id: int, ctx: AppContext = Depends(require_token)
    ) -> dict[str, bool]:
        ctx.video_manager.delete_file(export_id)
        return {"removed": True}

    @router.delete("/video/exports/{export_id}")
    async def delete_video_export(
        export_id: int,
        delete_file: int = Query(default=0, ge=0, le=1),
        ctx: AppContext = Depends(require_token),
    ) -> dict[str, bool]:
        ctx.video_manager.delete_export(export_id, delete_file=bool(delete_file))
        return {"removed": True}

    app.include_router(router)
    return app


def _register_error_handlers(app: FastAPI) -> None:
    @app.exception_handler(ApiError)
    async def handle_api_error(_: Request, exc: ApiError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={"error": {"code": exc.code, "message": exc.message}},
        )

    @app.exception_handler(RequestValidationError)
    async def handle_validation_error(_: Request, __: RequestValidationError) -> JSONResponse:
        return JSONResponse(
            status_code=422,
            content={"error": {"code": "INVALID_REQUEST", "message": "请求参数不合法"}},
        )

    @app.exception_handler(StarletteHTTPException)
    async def handle_http_error(_: Request, exc: StarletteHTTPException) -> JSONResponse:
        code = "NOT_FOUND" if exc.status_code == 404 else "HTTP_ERROR"
        message = "接口不存在" if exc.status_code == 404 else str(exc.detail)
        return JSONResponse(
            status_code=exc.status_code, content={"error": {"code": code, "message": message}}
        )

    @app.exception_handler(Exception)
    async def handle_unexpected_error(request: Request, exc: Exception) -> JSONResponse:
        logger.exception("处理请求 %s 时发生未预期异常", request.url.path, exc_info=exc)
        return JSONResponse(
            status_code=500,
            content={"error": {"code": "INTERNAL_ERROR", "message": "服务内部错误，请查看日志"}},
        )
