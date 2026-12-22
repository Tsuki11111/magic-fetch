-- 0002 B 站视频音频导出任务表

CREATE TABLE IF NOT EXISTS video_exports (
    id                  INTEGER PRIMARY KEY AUTOINCREMENT,
    source_url          TEXT NOT NULL,
    bvid                TEXT,
    page                INTEGER NOT NULL DEFAULT 1,
    title               TEXT NOT NULL DEFAULT '',
    uploader            TEXT NOT NULL DEFAULT '',
    duration_ms         INTEGER,
    cover_url           TEXT,
    audio_bitrate_kbps  INTEGER,
    status              TEXT NOT NULL CHECK (status IN (
                            'pending', 'resolving', 'downloading', 'transcoding', 'done', 'failed', 'cancelled'
                        )),
    received_bytes      INTEGER NOT NULL DEFAULT 0,
    total_bytes         INTEGER,
    file_path           TEXT,
    file_size           INTEGER,
    error               TEXT,
    created_at          TEXT NOT NULL,
    updated_at          TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_video_exports_status ON video_exports(status);
CREATE INDEX IF NOT EXISTS idx_video_exports_bvid ON video_exports(bvid, page);
