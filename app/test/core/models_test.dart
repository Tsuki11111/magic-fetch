import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/models.dart';

void main() {
  test('TrackDto.fromJson 解析全部字段并支持缺失字段默认值', () {
    final track = TrackDto.fromJson({
      'id': 7,
      'source': 'netease',
      'source_track_id': '111',
      'title': '晴天',
      'artist': '周杰伦',
      'album': '叶惠美',
      'duration_ms': 269000,
      'cover_url': 'https://img/cover.jpg',
      'playable': true,
      'downloadable': false,
      'unavailable_reason': null,
      'license': null,
      'source_url': 'https://music.163.com/song?id=111',
      'downloaded': true,
      'download_status': 'done',
      'local_path': 'C:/dl/晴天.mp3',
    });
    expect(track.id, 7);
    expect(track.source, 'netease');
    expect(track.artist, '周杰伦');
    expect(track.album, '叶惠美');
    expect(track.durationMs, 269000);
    expect(track.playable, isTrue);
    expect(track.downloadable, isFalse);
    expect(track.downloaded, isTrue);
    expect(track.downloadStatus, 'done');
    expect(track.localPath, 'C:/dl/晴天.mp3');

    final minimal = TrackDto.fromJson({
      'id': 1,
      'source': 'audius',
      'source_track_id': 'x',
      'title': 't',
    });
    expect(minimal.artist, '');
    expect(minimal.playable, isFalse);
    expect(minimal.downloadable, isFalse);
    expect(minimal.downloaded, isFalse);
    expect(minimal.durationMs, isNull);
  });

  test('DownloadDto 状态与进度计算', () {
    final active = DownloadDto.fromJson({
      'id': 1,
      'track_id': 2,
      'title': '晴天',
      'status': 'downloading',
      'received_bytes': 50,
      'total_bytes': 200,
    });
    expect(active.isActive, isTrue);
    expect(active.isDone, isFalse);
    expect(active.progress, closeTo(0.25, 0.0001));

    final unknownTotal = DownloadDto.fromJson({
      'id': 2,
      'track_id': 2,
      'title': 't',
      'status': 'pending',
    });
    expect(unknownTotal.progress, isNull);
    expect(unknownTotal.isActive, isTrue);

    final done = DownloadDto.fromJson({
      'id': 3,
      'track_id': 2,
      'title': 't',
      'status': 'done',
      'received_bytes': 100,
      'total_bytes': 100,
      'file_path': 'C:/dl/t.mp3',
    });
    expect(done.isDone, isTrue);
    expect(done.isActive, isFalse);
    expect(done.filePath, 'C:/dl/t.mp3');
  });

  test('SearchResultDto 解析结果与失败源', () {
    final result = SearchResultDto.fromJson({
      'items': [
        {
          'id': 1,
          'source': 'netease',
          'source_track_id': '111',
          'title': '晴天',
          'artist': '周杰伦',
          'playable': true,
          'downloadable': true,
        }
      ],
      'failures': [
        {'source': 'kugou', 'message': '搜索超时'}
      ],
    });
    expect(result.items.single.title, '晴天');
    expect(result.failures.single.source, 'kugou');
    expect(result.failures.single.message, '搜索超时');
  });

  test('SourceDto 与 SettingsDto 解析', () {
    final source = SourceDto.fromJson({
      'name': 'audius',
      'display_name': 'Audius',
      'is_public_licensed': true,
      'enabled': true,
    });
    expect(source.displayName, 'Audius');
    expect(source.isPublicLicensed, isTrue);
    final settings = SettingsDto.fromJson({
      'download_dir': 'C:/dl',
      'data_dir': 'C:/data',
    });
    expect(settings.downloadDir, 'C:/dl');
    expect(settings.dataDir, 'C:/data');
  });

  test('VideoToolsDto 与 VideoInfoDto 解析', () {
    final ready = VideoToolsDto.fromJson({
      'ffmpeg_available': true,
      'ffprobe_available': true,
      'ffmpeg_version': 'ffmpeg version 9.1',
      'message': null,
    });
    expect(ready.ready, isTrue);
    expect(ready.ffmpegVersion, 'ffmpeg version 9.1');

    final missing = VideoToolsDto.fromJson({
      'ffmpeg_available': true,
      'ffprobe_available': false,
      'message': '未检测到 ffprobe',
    });
    expect(missing.ready, isFalse);
    expect(missing.message, contains('ffprobe'));

    final info = VideoInfoDto.fromJson({
      'bvid': 'BV1h7C1z6E3c',
      'page': 2,
      'url': 'https://www.bilibili.com/video/BV1h7C1z6E3c?p=2',
      'title': '测试视频',
      'uploader': '测试UP主',
      'duration_ms': 57887,
      'cover_url': 'https://i0.hdslb.com/a.jpg',
      'audio_bitrate_kbps': 211,
    });
    expect(info.bvid, 'BV1h7C1z6E3c');
    expect(info.page, 2);
    expect(info.title, '测试视频');
    expect(info.uploader, '测试UP主');
    expect(info.durationMs, 57887);
    expect(info.coverUrl, 'https://i0.hdslb.com/a.jpg');
    expect(info.audioBitrateKbps, 211);

    final minimal = VideoInfoDto.fromJson({'bvid': 'BV1xx', 'title': 't', 'uploader': 'u', 'url': 'u'});
    expect(minimal.page, 1);
    expect(minimal.audioBitrateKbps, isNull);
    expect(minimal.kind, 'single');
    expect(minimal.isPlaylist, isFalse);
    expect(minimal.entries, isEmpty);

    final single = VideoInfoDto.fromJson({
      'bvid': 'BV1h7C1z6E3c',
      'url': 'https://www.bilibili.com/video/BV1h7C1z6E3c',
      'title': '测试视频',
      'uploader': '测试UP主',
      'kind': 'single',
      'video_codec': 'avc',
      'video_width': 1080,
      'video_height': 1920,
      'video_bitrate_kbps': 3455,
      'video_filesize': 24996952,
    });
    expect(single.isPlaylist, isFalse);
    expect(single.resolutionLabel, '1080P');
    expect(single.codecLabel, 'H.264');
    expect(single.videoSizeLabel, '约 24 MB');
    expect(single.videoSummaryLabel, '1080P · H.264 · 约 24 MB');

    final parts = VideoInfoDto.fromJson({
      'bvid': '',
      'url': 'https://www.bilibili.com/video/BV1bK411W797',
      'title': '多 P 测试',
      'uploader': '测试UP主',
      'kind': 'parts',
      'entry_count': 2,
      'entries': [
        {'bvid': 'BV1bK411W797', 'page': 1, 'url': 'https://www.bilibili.com/video/BV1bK411W797?p=1'},
        {'bvid': 'BV1bK411W797', 'page': 2, 'url': 'https://www.bilibili.com/video/BV1bK411W797?p=2'},
      ],
    });
    expect(parts.isPlaylist, isTrue);
    expect(parts.isParts, isTrue);
    expect(parts.isCollection, isFalse);
    expect(parts.entryCount, 2);
    expect(parts.entries.map((entry) => entry.page), [1, 2]);
    expect(parts.videoSummaryLabel, isNull);

    final collection = VideoInfoDto.fromJson({
      'kind': 'collection',
      'url': 'https://space.bilibili.com/2142762/lists/3662502?type=season',
      'title': '合集测试',
      'uploader': '',
      'entry_count': 64,
    });
    expect(collection.isPlaylist, isTrue);
    expect(collection.isCollection, isTrue);
    expect(collection.entryCount, 64);
  });

  test('VideoExportDto 格式、批次与视频画质字段', () {
    final audio = VideoExportDto.fromJson({'id': 1, 'source_url': 'u', 'status': 'done'});
    expect(audio.format, 'm4a');
    expect(audio.isMp4, isFalse);
    expect(audio.inBatch, isFalse);
    expect(audio.formatLabel, 'm4a');

    final video = VideoExportDto.fromJson({
      'id': 2,
      'source_url': 'u',
      'status': 'done',
      'format': 'mp4',
      'batch_id': 'b1',
      'batch_index': 3,
      'video_codec': 'avc',
      'video_width': 1080,
      'video_height': 1920,
      'video_bitrate_kbps': 3455,
    });
    expect(video.isMp4, isTrue);
    expect(video.inBatch, isTrue);
    expect(video.batchId, 'b1');
    expect(video.batchIndex, 3);
    expect(video.videoBitrateKbps, 3455);
    expect(video.formatLabel, 'mp4 · 1080P · H.264');

    final hevc = VideoExportDto.fromJson({
      'id': 3,
      'source_url': 'u',
      'status': 'transcoding',
      'format': 'mp4',
      'video_codec': 'hevc',
    });
    expect(hevc.formatLabel, 'mp4 · HEVC');

    final batch = VideoExportBatchDto.fromJson({
      'batch_id': 'b1',
      'items': [
        {'id': 1, 'source_url': 'u', 'status': 'pending', 'format': 'mp4', 'batch_index': 1},
        {'id': 2, 'source_url': 'u', 'status': 'pending', 'format': 'mp4', 'batch_index': 2},
      ],
    });
    expect(batch.batchId, 'b1');
    expect(batch.items.map((item) => item.batchIndex), [1, 2]);
    expect(batch.items.every((item) => item.isMp4), isTrue);
  });

  test('VideoExportDto 状态、进度与文件字段', () {
    final downloading = VideoExportDto.fromJson({
      'id': 1,
      'source_url': 'https://www.bilibili.com/video/BV1h7C1z6E3c',
      'status': 'downloading',
      'received_bytes': 25,
      'total_bytes': 100,
    });
    expect(downloading.isActive, isTrue);
    expect(downloading.isDone, isFalse);
    expect(downloading.progress, closeTo(0.25, 0.0001));
    expect(downloading.hasFile, isFalse);

    final transcoding = VideoExportDto.fromJson({'id': 2, 'source_url': 'u', 'status': 'transcoding'});
    expect(transcoding.isActive, isTrue);
    expect(transcoding.progress, isNull);

    final done = VideoExportDto.fromJson({
      'id': 3,
      'source_url': 'u',
      'status': 'done',
      'file_path': 'C:/dl/UP主 - 标题 [B站].m4a',
      'file_size': 1536000,
    });
    expect(done.isDone, isTrue);
    expect(done.isActive, isFalse);
    expect(done.hasFile, isTrue);
    expect(done.fileSize, 1536000);

    final removed = VideoExportDto.fromJson({'id': 4, 'source_url': 'u', 'status': 'done'});
    expect(removed.isDone, isTrue);
    expect(removed.hasFile, isFalse);

    final failed = VideoExportDto.fromJson({
      'id': 5,
      'source_url': 'u',
      'status': 'failed',
      'error': '视频不存在或已失效',
    });
    expect(failed.isActive, isFalse);
    expect(failed.error, '视频不存在或已失效');
  });

  test('VideoToolsDto 解析可选路径/来源/ffprobe 版本字段', () {
    final tools = VideoToolsDto.fromJson({
      'ffmpeg_available': true,
      'ffprobe_available': true,
      'ffmpeg_version': 'ffmpeg version N-129410',
      'ffprobe_version': 'ffprobe version N-129410',
      'ffmpeg_path': 'C:\\tools\\ffmpeg.exe',
      'ffprobe_path': 'C:\\tools\\ffprobe.exe',
      'ffmpeg_source': 'managed',
      'ffprobe_source': 'managed',
    });
    expect(tools.ready, isTrue);
    expect(tools.ffmpegVersion, 'ffmpeg version N-129410');
    expect(tools.ffprobeVersion, 'ffprobe version N-129410');
    expect(tools.ffmpegPath, 'C:\\tools\\ffmpeg.exe');
    expect(tools.ffprobePath, 'C:\\tools\\ffprobe.exe');
    expect(tools.ffmpegSource, 'managed');
    expect(tools.ffprobeSource, 'managed');

    final minimal = VideoToolsDto.fromJson({
      'ffmpeg_available': false,
      'ffprobe_available': false,
    });
    expect(minimal.ready, isFalse);
    expect(minimal.ffprobeVersion, isNull);
    expect(minimal.ffmpegPath, isNull);
    expect(minimal.ffmpegSource, isNull);
  });
}
