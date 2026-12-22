-- 0003 B 站视频 MP4 导出与多 P/合集批量

ALTER TABLE video_exports ADD COLUMN format TEXT NOT NULL DEFAULT 'm4a';
ALTER TABLE video_exports ADD COLUMN batch_id TEXT;
ALTER TABLE video_exports ADD COLUMN batch_index INTEGER;
ALTER TABLE video_exports ADD COLUMN video_codec TEXT;
ALTER TABLE video_exports ADD COLUMN video_width INTEGER;
ALTER TABLE video_exports ADD COLUMN video_height INTEGER;
ALTER TABLE video_exports ADD COLUMN video_bitrate_kbps INTEGER;
CREATE INDEX IF NOT EXISTS idx_video_exports_batch ON video_exports(batch_id);
