-- 0001 初始表结构：曲目、下载、设置、音源开关

CREATE TABLE IF NOT EXISTS tracks (
    id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    source             TEXT NOT NULL,
    source_track_id    TEXT NOT NULL,
    title              TEXT NOT NULL,
    artist             TEXT NOT NULL DEFAULT '',
    album              TEXT,
    duration_ms        INTEGER,
    cover_url          TEXT,
    playable           INTEGER NOT NULL DEFAULT 0,
    downloadable       INTEGER NOT NULL DEFAULT 0,
    unavailable_reason TEXT,
    license            TEXT,
    source_url         TEXT,
    extra_json         TEXT NOT NULL DEFAULT '{}',
    created_at         TEXT NOT NULL,
    updated_at         TEXT NOT NULL,
    UNIQUE (source, source_track_id)
);

CREATE INDEX IF NOT EXISTS idx_tracks_title ON tracks(title);
CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist);

CREATE TABLE IF NOT EXISTS downloads (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    track_id   INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    file_path  TEXT,
    format     TEXT,
    file_size  INTEGER,
    status     TEXT NOT NULL CHECK (status IN ('pending', 'downloading', 'done', 'failed', 'cancelled')),
    error      TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_downloads_track ON downloads(track_id, status);

CREATE TABLE IF NOT EXISTS settings (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS source_configs (
    source     TEXT PRIMARY KEY,
    enabled    INTEGER NOT NULL DEFAULT 1,
    updated_at TEXT NOT NULL
);
