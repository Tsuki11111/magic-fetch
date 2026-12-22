-- 0004 在线试听历史：记录最近试听时间；清理旧版「仅搜索、无下载记录」的遗留曲目

ALTER TABLE tracks ADD COLUMN played_at TEXT;
CREATE INDEX IF NOT EXISTS idx_tracks_played_at ON tracks(played_at);
DELETE FROM tracks WHERE id NOT IN (SELECT DISTINCT track_id FROM downloads);
