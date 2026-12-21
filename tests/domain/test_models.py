from music_fetch.domain.models import DownloadInfo, DownloadStatus, StreamInfo, Track


def test_track_defaults() -> None:
    track = Track(source="audius", source_track_id="1", title="测试")
    assert track.playable is False
    assert track.downloadable is False
    assert track.extra == {}
    assert track.artist == ""


def test_stream_and_download_info_defaults() -> None:
    stream = StreamInfo(url="https://example.com/a.mp3")
    assert stream.headers == {}
    assert stream.expires_at is None
    download = DownloadInfo(url="https://example.com/a.mp3")
    assert download.file_ext == "mp3"


def test_download_status_values() -> None:
    assert {status.value for status in DownloadStatus} == {
        "pending",
        "downloading",
        "done",
        "failed",
        "cancelled",
    }
