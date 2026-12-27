/// 与 Python 端 REST API 对应的数据模型（字段名与 service/schemas.py 保持一致）。
library;

class SourceDto {
  const SourceDto({
    required this.name,
    required this.displayName,
    required this.isPublicLicensed,
    required this.enabled,
  });

  final String name;
  final String displayName;
  final bool isPublicLicensed;
  final bool enabled;

  factory SourceDto.fromJson(Map<String, dynamic> json) => SourceDto(
        name: json['name'] as String,
        displayName: (json['display_name'] as String?) ?? json['name'] as String,
        isPublicLicensed: (json['is_public_licensed'] as bool?) ?? false,
        enabled: (json['enabled'] as bool?) ?? true,
      );
}

class TrackDto {
  const TrackDto({
    required this.id,
    required this.source,
    required this.sourceTrackId,
    required this.title,
    required this.artist,
    this.album,
    this.durationMs,
    this.coverUrl,
    required this.playable,
    required this.downloadable,
    this.unavailableReason,
    this.license,
    this.sourceUrl,
    this.downloaded = false,
    this.downloadStatus,
    this.localPath,
  });

  final int id;
  final String source;
  final String sourceTrackId;
  final String title;
  final String artist;
  final String? album;
  final int? durationMs;
  final String? coverUrl;
  final bool playable;
  final bool downloadable;
  final String? unavailableReason;
  final String? license;
  final String? sourceUrl;
  final bool downloaded;
  final String? downloadStatus;
  final String? localPath;

  factory TrackDto.fromJson(Map<String, dynamic> json) => TrackDto(
        id: (json['id'] as num).toInt(),
        source: json['source'] as String,
        sourceTrackId: json['source_track_id'] as String,
        title: json['title'] as String,
        artist: (json['artist'] as String?) ?? '',
        album: json['album'] as String?,
        durationMs: (json['duration_ms'] as num?)?.toInt(),
        coverUrl: json['cover_url'] as String?,
        playable: (json['playable'] as bool?) ?? false,
        downloadable: (json['downloadable'] as bool?) ?? false,
        unavailableReason: json['unavailable_reason'] as String?,
        license: json['license'] as String?,
        sourceUrl: json['source_url'] as String?,
        downloaded: (json['downloaded'] as bool?) ?? false,
        downloadStatus: json['download_status'] as String?,
        localPath: json['local_path'] as String?,
      );

  TrackDto copyWithDownloadState({required bool downloaded, String? downloadStatus}) =>
      TrackDto(
        id: id,
        source: source,
        sourceTrackId: sourceTrackId,
        title: title,
        artist: artist,
        album: album,
        durationMs: durationMs,
        coverUrl: coverUrl,
        playable: playable,
        downloadable: downloadable,
        unavailableReason: unavailableReason,
        license: license,
        sourceUrl: sourceUrl,
        downloaded: downloaded,
        downloadStatus: downloadStatus,
        localPath: localPath,
      );
}

class SourceFailureDto {
  const SourceFailureDto({required this.source, required this.message});

  final String source;
  final String message;

  factory SourceFailureDto.fromJson(Map<String, dynamic> json) => SourceFailureDto(
        source: json['source'] as String,
        message: (json['message'] as String?) ?? '搜索失败',
      );
}

class SearchResultDto {
  const SearchResultDto({required this.items, required this.failures});

  final List<TrackDto> items;
  final List<SourceFailureDto> failures;

  factory SearchResultDto.fromJson(Map<String, dynamic> json) => SearchResultDto(
        items: ((json['items'] as List?) ?? const [])
            .map((item) => TrackDto.fromJson(item as Map<String, dynamic>))
            .toList(),
        failures: ((json['failures'] as List?) ?? const [])
            .map((item) => SourceFailureDto.fromJson(item as Map<String, dynamic>))
            .toList(),
      );
}

class LibraryResultDto {
  const LibraryResultDto({required this.items, required this.total});

  final List<TrackDto> items;
  final int total;

  factory LibraryResultDto.fromJson(Map<String, dynamic> json) => LibraryResultDto(
        items: ((json['items'] as List?) ?? const [])
            .map((item) => TrackDto.fromJson(item as Map<String, dynamic>))
            .toList(),
        total: ((json['total'] as num?) ?? 0).toInt(),
      );
}

class SettingsDto {
  const SettingsDto({required this.downloadDir, required this.dataDir});

  final String downloadDir;
  final String dataDir;

  factory SettingsDto.fromJson(Map<String, dynamic> json) => SettingsDto(
        downloadDir: json['download_dir'] as String,
        dataDir: json['data_dir'] as String,
      );
}

class DownloadDto {
  const DownloadDto({
    required this.id,
    required this.trackId,
    required this.title,
    required this.artist,
    required this.status,
    this.receivedBytes = 0,
    this.totalBytes,
    this.filePath,
    this.error,
  });

  final int id;
  final int trackId;
  final String title;
  final String artist;
  final String status;
  final int receivedBytes;
  final int? totalBytes;
  final String? filePath;
  final String? error;

  bool get isActive => status == 'pending' || status == 'downloading';
  bool get isDone => status == 'done';

  double? get progress {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0.0, 1.0);
  }

  factory DownloadDto.fromJson(Map<String, dynamic> json) => DownloadDto(
        id: (json['id'] as num).toInt(),
        trackId: (json['track_id'] as num).toInt(),
        title: (json['title'] as String?) ?? '未知曲目',
        artist: (json['artist'] as String?) ?? '',
        status: (json['status'] as String?) ?? 'pending',
        receivedBytes: ((json['received_bytes'] as num?) ?? 0).toInt(),
        totalBytes: (json['total_bytes'] as num?)?.toInt(),
        filePath: json['file_path'] as String?,
        error: json['error'] as String?,
      );
}

class VideoToolsDto {
  const VideoToolsDto({
    required this.ffmpegAvailable,
    required this.ffprobeAvailable,
    this.ffmpegVersion,
    this.ffprobeVersion,
    this.ffmpegPath,
    this.ffprobePath,
    this.ffmpegSource,
    this.ffprobeSource,
    this.message,
  });

  final bool ffmpegAvailable;
  final bool ffprobeAvailable;
  final String? ffmpegVersion;
  final String? ffprobeVersion;
  final String? ffmpegPath;
  final String? ffprobePath;

  /// 工具来源：`managed`（托管下载）/ `env`（环境变量）/ `path`（系统 PATH）。
  final String? ffmpegSource;
  final String? ffprobeSource;
  final String? message;

  bool get ready => ffmpegAvailable && ffprobeAvailable;

  factory VideoToolsDto.fromJson(Map<String, dynamic> json) => VideoToolsDto(
        ffmpegAvailable: (json['ffmpeg_available'] as bool?) ?? false,
        ffprobeAvailable: (json['ffprobe_available'] as bool?) ?? false,
        ffmpegVersion: json['ffmpeg_version'] as String?,
        ffprobeVersion: json['ffprobe_version'] as String?,
        ffmpegPath: json['ffmpeg_path'] as String?,
        ffprobePath: json['ffprobe_path'] as String?,
        ffmpegSource: json['ffmpeg_source'] as String?,
        ffprobeSource: json['ffprobe_source'] as String?,
        message: json['message'] as String?,
      );
}

class VideoEntryDto {
  const VideoEntryDto({this.bvid, this.page = 1, required this.url});

  final String? bvid;
  final int page;
  final String url;

  factory VideoEntryDto.fromJson(Map<String, dynamic> json) => VideoEntryDto(
        bvid: json['bvid'] as String?,
        page: ((json['page'] as num?) ?? 1).toInt(),
        url: (json['url'] as String?) ?? '',
      );
}

String? videoResolutionText(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) return null;
  final shortSide = width < height ? width : height;
  return '${shortSide}P';
}

String? videoCodecText(String? codec) {
  switch (codec) {
    case 'avc':
      return 'H.264';
    case 'hevc':
      return 'HEVC';
    default:
      return null;
  }
}

String? videoSizeText(int? bytes) {
  if (bytes == null || bytes <= 0) return null;
  final mb = bytes / 1024 / 1024;
  final text = mb >= 10 ? '${mb.round()}' : mb.toStringAsFixed(1);
  return '约 $text MB';
}

class VideoInfoDto {
  const VideoInfoDto({
    required this.bvid,
    required this.page,
    required this.url,
    required this.title,
    required this.uploader,
    this.durationMs,
    this.coverUrl,
    this.audioBitrateKbps,
    this.kind = 'single',
    this.videoCodec,
    this.videoWidth,
    this.videoHeight,
    this.videoBitrateKbps,
    this.videoFilesize,
    this.entryCount = 0,
    this.entries = const [],
  });

  final String bvid;
  final int page;
  final String url;
  final String title;
  final String uploader;
  final int? durationMs;
  final String? coverUrl;
  final int? audioBitrateKbps;
  final String kind;
  final String? videoCodec;
  final int? videoWidth;
  final int? videoHeight;
  final int? videoBitrateKbps;
  final int? videoFilesize;
  final int entryCount;
  final List<VideoEntryDto> entries;

  bool get isPlaylist => kind != 'single';
  bool get isCollection => kind == 'collection';
  bool get isParts => kind == 'parts';
  String? get resolutionLabel => videoResolutionText(videoWidth, videoHeight);
  String? get codecLabel => videoCodecText(videoCodec);
  String? get videoSizeLabel => videoSizeText(videoFilesize);

  String? get videoSummaryLabel {
    final parts = [resolutionLabel, codecLabel, videoSizeLabel].whereType<String>().toList();
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  factory VideoInfoDto.fromJson(Map<String, dynamic> json) => VideoInfoDto(
        bvid: (json['bvid'] as String?) ?? '',
        page: ((json['page'] as num?) ?? 1).toInt(),
        url: (json['url'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        uploader: (json['uploader'] as String?) ?? '',
        durationMs: (json['duration_ms'] as num?)?.toInt(),
        coverUrl: json['cover_url'] as String?,
        audioBitrateKbps: (json['audio_bitrate_kbps'] as num?)?.toInt(),
        kind: (json['kind'] as String?) ?? 'single',
        videoCodec: json['video_codec'] as String?,
        videoWidth: (json['video_width'] as num?)?.toInt(),
        videoHeight: (json['video_height'] as num?)?.toInt(),
        videoBitrateKbps: (json['video_bitrate_kbps'] as num?)?.toInt(),
        videoFilesize: (json['video_filesize'] as num?)?.toInt(),
        entryCount: ((json['entry_count'] as num?) ?? 0).toInt(),
        entries: ((json['entries'] as List?) ?? const [])
            .map((item) => VideoEntryDto.fromJson(item as Map<String, dynamic>))
            .toList(),
      );
}

class VideoExportDto {
  const VideoExportDto({
    required this.id,
    required this.sourceUrl,
    this.bvid,
    this.page = 1,
    this.title = '',
    this.uploader = '',
    this.durationMs,
    this.coverUrl,
    this.audioBitrateKbps,
    required this.status,
    this.receivedBytes = 0,
    this.totalBytes,
    this.filePath,
    this.fileSize,
    this.error,
    this.createdAt = '',
    this.updatedAt = '',
    this.format = 'm4a',
    this.batchId,
    this.batchIndex,
    this.videoCodec,
    this.videoWidth,
    this.videoHeight,
    this.videoBitrateKbps,
  });

  static const Set<String> _activeStatuses = {
    'pending',
    'resolving',
    'downloading',
    'transcoding',
  };

  final int id;
  final String sourceUrl;
  final String? bvid;
  final int page;
  final String title;
  final String uploader;
  final int? durationMs;
  final String? coverUrl;
  final int? audioBitrateKbps;
  final String status;
  final int receivedBytes;
  final int? totalBytes;
  final String? filePath;
  final int? fileSize;
  final String? error;
  final String createdAt;
  final String updatedAt;
  final String format;
  final String? batchId;
  final int? batchIndex;
  final String? videoCodec;
  final int? videoWidth;
  final int? videoHeight;
  final int? videoBitrateKbps;

  bool get isActive => _activeStatuses.contains(status);
  bool get isDone => status == 'done';
  bool get hasFile => filePath != null && filePath!.isNotEmpty;
  bool get isMp4 => format == 'mp4';
  bool get inBatch => batchId != null && batchId!.isNotEmpty;

  String get formatLabel {
    if (!isMp4) return 'm4a';
    final parts = [
      'mp4',
      videoResolutionText(videoWidth, videoHeight),
      videoCodecText(videoCodec),
    ].whereType<String>();
    return parts.join(' · ');
  }

  double? get progress {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0.0, 1.0);
  }

  factory VideoExportDto.fromJson(Map<String, dynamic> json) => VideoExportDto(
        id: (json['id'] as num).toInt(),
        sourceUrl: (json['source_url'] as String?) ?? '',
        bvid: json['bvid'] as String?,
        page: ((json['page'] as num?) ?? 1).toInt(),
        title: (json['title'] as String?) ?? '',
        uploader: (json['uploader'] as String?) ?? '',
        durationMs: (json['duration_ms'] as num?)?.toInt(),
        coverUrl: json['cover_url'] as String?,
        audioBitrateKbps: (json['audio_bitrate_kbps'] as num?)?.toInt(),
        status: (json['status'] as String?) ?? 'pending',
        receivedBytes: ((json['received_bytes'] as num?) ?? 0).toInt(),
        totalBytes: (json['total_bytes'] as num?)?.toInt(),
        filePath: json['file_path'] as String?,
        fileSize: (json['file_size'] as num?)?.toInt(),
        error: json['error'] as String?,
        createdAt: (json['created_at'] as String?) ?? '',
        updatedAt: (json['updated_at'] as String?) ?? '',
        format: (json['format'] as String?) ?? 'm4a',
        batchId: json['batch_id'] as String?,
        batchIndex: (json['batch_index'] as num?)?.toInt(),
        videoCodec: json['video_codec'] as String?,
        videoWidth: (json['video_width'] as num?)?.toInt(),
        videoHeight: (json['video_height'] as num?)?.toInt(),
        videoBitrateKbps: (json['video_bitrate_kbps'] as num?)?.toInt(),
      );
}

class VideoExportBatchDto {
  const VideoExportBatchDto({this.batchId, required this.items});

  final String? batchId;
  final List<VideoExportDto> items;

  factory VideoExportBatchDto.fromJson(Map<String, dynamic> json) => VideoExportBatchDto(
        batchId: json['batch_id'] as String?,
        items: ((json['items'] as List?) ?? const [])
            .map((item) => VideoExportDto.fromJson(item as Map<String, dynamic>))
            .toList(),
      );
}


class HistoryClearDto {
  const HistoryClearDto({required this.cleared, required this.removedTracks});

  final int cleared;
  final int removedTracks;

  factory HistoryClearDto.fromJson(Map<String, dynamic> json) => HistoryClearDto(
        cleared: ((json['cleared'] as num?) ?? 0).toInt(),
        removedTracks: ((json['removed_tracks'] as num?) ?? 0).toInt(),
      );
}
