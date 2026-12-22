"""业务错误体系。user_message 为可直接展示给用户的中文说明。"""

from __future__ import annotations


class MagicFetchError(Exception):
    """业务错误基类。"""

    def __init__(self, user_message: str) -> None:
        super().__init__(user_message)
        self.user_message = user_message


class SourceError(MagicFetchError):
    """音源适配器错误基类。"""


class SourceTimeoutError(SourceError):
    """请求音源超时。"""


class SourceRequestError(SourceError):
    """请求音源返回异常状态或网络错误。"""


class SourceParseError(SourceError):
    """音源返回的数据结构无法解析。"""


class TrackNotPlayableError(SourceError):
    """曲目当前不可播放（如 VIP/付费/已下架）。"""


class TrackNotDownloadableError(SourceError):
    """曲目不允许下载（如 VIP/付费/作者未开放下载）。"""


class VideoError(MagicFetchError):
    """B 站视频导出相关错误基类。"""


class VideoUrlError(VideoError):
    """视频链接格式或类型不支持。"""


class VideoUnavailableError(VideoError):
    """视频当前无法解析或不允许导出（不存在/需登录/付费/风控/无可用音轨）。"""


class MediaToolError(MagicFetchError):
    """ffmpeg / ffprobe 缺失或执行失败。"""

