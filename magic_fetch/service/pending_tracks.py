"""搜索结果待定曲目会话：只存在服务内存中，试听/下载时按原临时 ID 落库。"""

from __future__ import annotations

import threading
from dataclasses import dataclass

from magic_fetch.domain.models import Track
from magic_fetch.library.repository import Repository, TrackRecord

# 保留的临时 ID 区间起点：单调递减的负数，远离数据库自增正 ID 与 Flutter 本地页负 ID。
# 待定曲目试听/下载时会按原临时 ID 落库，因此服务重启后新会话必须从已落库的最小负 ID
# 之下继续分配（for_repository），否则临时 ID 会与历史曲目撞号：旧下载记录被误显示到新行，
# 且 DownloadManager / StreamProxy 会先按 id 命中旧曲目而操作错对象。
PENDING_ID_BASE = -(1 << 52)


@dataclass(frozen=True)
class PendingTrack:
    id: int
    track: Track


class PendingTrackStore:
    """一轮搜索抓取结果的临时存放处；服务重启 / 新搜索 / 清空会话即丢弃。"""

    def __init__(self, *, start_seq: int = 0) -> None:
        self._next_seq = max(0, start_seq)
        self._by_id: dict[int, PendingTrack] = {}
        self._by_key: dict[tuple[str, str], int] = {}
        self._lock = threading.Lock()

    @classmethod
    def for_repository(cls, repository: Repository) -> "PendingTrackStore":
        """按库中已落库的最小负 ID 续号，保证新会话的临时 ID 不与历史曲目撞号。"""
        lowest = repository.lowest_negative_track_id()
        if lowest is None:
            return cls()
        return cls(start_seq=max(0, PENDING_ID_BASE - lowest))

    @staticmethod
    def _key(track: Track) -> tuple[str, str]:
        return (track.source, track.source_track_id)

    def begin_session(self) -> int:
        """开始新一轮搜索：丢弃上一轮待定曲目，返回丢弃数量。"""
        with self._lock:
            removed = len(self._by_id)
            self._by_id.clear()
            self._by_key.clear()
            return removed

    def add(self, track: Track) -> int:
        """加入待定表并返回临时 ID；同一会话内同 (source, source_track_id) 去重。"""
        key = self._key(track)
        with self._lock:
            existing = self._by_key.get(key)
            if existing is not None:
                return existing
            self._next_seq += 1
            temp_id = PENDING_ID_BASE - self._next_seq
            self._by_id[temp_id] = PendingTrack(id=temp_id, track=track)
            self._by_key[key] = temp_id
            return temp_id

    def get(self, track_id: int) -> Track | None:
        with self._lock:
            pending = self._by_id.get(track_id)
        return pending.track if pending else None

    def clear(self) -> int:
        """清空当前会话，返回移除数量。"""
        with self._lock:
            removed = len(self._by_id)
            self._by_id.clear()
            self._by_key.clear()
            return removed

    def persist(self, track_id: int, repository: Repository) -> TrackRecord | None:
        """把待定曲目按原临时 ID 写入 tracks 并移出待定表；不存在返回 None。"""
        with self._lock:
            pending = self._by_id.get(track_id)
            if pending is None:
                return None
            record = repository.insert_track_with_id(pending.id, pending.track)
            self._by_id.pop(track_id, None)
            self._by_key.pop(self._key(pending.track), None)
            return record

    def __len__(self) -> int:
        with self._lock:
            return len(self._by_id)
