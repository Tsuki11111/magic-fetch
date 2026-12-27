"""视频服务：链接解析预览（单条/多 P/合集）与 ffmpeg 工具状态（导出任务由 VideoExportManager 负责）。"""

from __future__ import annotations

from magic_fetch.domain.errors import VideoError, VideoUnavailableError, VideoUrlError
from magic_fetch.service.errors import ApiError
from magic_fetch.service.schemas import VideoEntryDTO, VideoInfoDTO, VideoToolsDTO
from magic_fetch.video.models import MAX_BATCH_SIZE, ResolvedPlaylist
from magic_fetch.video.resolver import VideoResolver
from magic_fetch.video.tools import MediaToolchain
from magic_fetch.video.url import VideoUrlNormalizer


class VideoService:
    def __init__(
        self,
        normalizer: VideoUrlNormalizer,
        resolver: VideoResolver,
        toolchain: MediaToolchain,
    ) -> None:
        self._normalizer = normalizer
        self._resolver = resolver
        self._toolchain = toolchain

    async def resolve(self, raw_url: str) -> VideoInfoDTO:
        try:
            target = await self._normalizer.normalize(raw_url)
            resolved = await self._resolver.resolve_target(target)
        except VideoUrlError as error:
            raise ApiError(400, "INVALID_VIDEO_URL", error.user_message) from error
        except VideoUnavailableError as error:
            raise ApiError(422, "VIDEO_UNAVAILABLE", error.user_message) from error
        except VideoError as error:
            raise ApiError(422, "VIDEO_UNAVAILABLE", error.user_message) from error
        if isinstance(resolved, ResolvedPlaylist):
            entries = resolved.entries
            if len(entries) > MAX_BATCH_SIZE:
                unit = "个分 P" if resolved.kind == "parts" else "个视频"
                raise ApiError(
                    422,
                    "VIDEO_BATCH_TOO_LARGE",
                    f"该合集共 {len(entries)} {unit}，单次最多导出 {MAX_BATCH_SIZE} 个",
                )
            return VideoInfoDTO(
                bvid="",
                page=1,
                url=target.canonical_url,
                title=resolved.title,
                uploader=resolved.uploader,
                cover_url=resolved.cover_url,
                kind=resolved.kind,
                entry_count=len(entries),
                entries=[
                    VideoEntryDTO(bvid=entry.bvid, page=entry.page, url=entry.url)
                    for entry in entries
                ],
            )
        info = resolved.info
        best_audio = resolved.best_audio
        best_video = resolved.best_video
        return VideoInfoDTO(
            bvid=info.bvid or target.video_id,
            page=info.page,
            url=info.source_url,
            title=info.title,
            uploader=info.uploader,
            duration_ms=info.duration_ms,
            cover_url=info.cover_url,
            audio_bitrate_kbps=best_audio.bitrate_kbps if best_audio else None,
            kind="single",
            video_codec=best_video.codec if best_video else None,
            video_width=best_video.width if best_video else None,
            video_height=best_video.height if best_video else None,
            video_bitrate_kbps=best_video.bitrate_kbps if best_video else None,
            video_filesize=best_video.filesize if best_video else None,
        )

    async def tools_status(self) -> VideoToolsDTO:
        status = await self._toolchain.status()
        return VideoToolsDTO(
            ffmpeg_available=status.ffmpeg_available,
            ffprobe_available=status.ffprobe_available,
            ffmpeg_version=status.ffmpeg_version,
            message=status.message,
            ffprobe_version=status.ffprobe_version,
            ffmpeg_path=status.ffmpeg_path,
            ffprobe_path=status.ffprobe_path,
            ffmpeg_source=status.ffmpeg_source,
            ffprobe_source=status.ffprobe_source,
        )

    async def aclose(self) -> None:
        await self._normalizer.aclose()
