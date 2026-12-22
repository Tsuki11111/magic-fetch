import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_fetch_app/core/api_client.dart';
import 'package:music_fetch_app/core/app_controller.dart';
import 'package:music_fetch_app/core/folder_opener.dart';
import 'package:music_fetch_app/core/local_music_scanner.dart';
import 'package:music_fetch_app/theme/app_theme.dart';
import 'package:provider/provider.dart';

import 'fakes.dart';

const String testBaseUrl = 'http://127.0.0.1:18080';
const String testToken = 'test-token';

http.Response jsonResponse(Object body, {int statusCode = 200}) => http.Response(
      jsonEncode(body),
      statusCode,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

AppController createTestApp(
  Future<http.Response> Function(http.Request request) handler, {
  FakeAudioBackend? backend,
  FolderOpener? folderOpener,
  LocalMusicScanner? musicScanner,
  Duration pollInterval = const Duration(milliseconds: 20),
}) {
  final app = AppController(
    audioBackend: backend ?? FakeAudioBackend(),
    folderOpener: folderOpener,
    musicScanner: musicScanner,
    autoStart: false,
    downloadPollInterval: pollInterval,
  );
  app.attachClientForTest(
    ApiClient(
      baseUrl: testBaseUrl,
      token: testToken,
      httpClient: MockClient(handler),
    ),
  );
  return app;
}

Map<String, dynamic> trackJson({
  int id = 1,
  String source = 'netease',
  String sourceTrackId = '111',
  String title = '晴天',
  String artist = '周杰伦',
  String? album = '叶惠美',
  int? durationMs = 269000,
  bool playable = true,
  bool downloadable = true,
  String? unavailableReason,
  bool downloaded = false,
  String? downloadStatus,
  String? localPath,
}) {
  return {
    'id': id,
    'source': source,
    'source_track_id': sourceTrackId,
    'title': title,
    'artist': artist,
    'album': album,
    'duration_ms': durationMs,
    'cover_url': null,
    'playable': playable,
    'downloadable': downloadable,
    'unavailable_reason': unavailableReason,
    'license': null,
    'source_url': null,
    'downloaded': downloaded,
    'download_status': downloadStatus,
    'local_path': localPath,
  };
}

Map<String, dynamic> downloadJson({
  int id = 1,
  int trackId = 1,
  String title = '晴天',
  String artist = '周杰伦',
  String status = 'downloading',
  int receivedBytes = 0,
  int? totalBytes,
  String? filePath,
  String? error,
}) {
  return {
    'id': id,
    'track_id': trackId,
    'title': title,
    'artist': artist,
    'status': status,
    'received_bytes': receivedBytes,
    'total_bytes': totalBytes,
    'file_path': filePath,
    'error': error,
  };
}

Map<String, dynamic> videoToolsJson({
  bool ffmpegAvailable = true,
  bool ffprobeAvailable = true,
  String? ffmpegVersion = 'ffmpeg version 9.1-full_build',
  String? message,
}) {
  return {
    'ffmpeg_available': ffmpegAvailable,
    'ffprobe_available': ffprobeAvailable,
    'ffmpeg_version': ffmpegVersion,
    'message': message,
  };
}

Map<String, dynamic> videoInfoJson({
  String bvid = 'BV1h7C1z6E3c',
  int page = 1,
  String url = 'https://www.bilibili.com/video/BV1h7C1z6E3c',
  String title = '测试视频',
  String uploader = '测试UP主',
  int? durationMs = 57887,
  String? coverUrl,
  int? audioBitrateKbps = 211,
  String kind = 'single',
  String? videoCodec,
  int? videoWidth,
  int? videoHeight,
  int? videoBitrateKbps,
  int? videoFilesize,
  int? entryCount,
  List<Map<String, dynamic>> entries = const [],
}) {
  return {
    'bvid': bvid,
    'page': page,
    'url': url,
    'title': title,
    'uploader': uploader,
    'duration_ms': durationMs,
    'cover_url': coverUrl,
    'audio_bitrate_kbps': audioBitrateKbps,
    'kind': kind,
    'video_codec': videoCodec,
    'video_width': videoWidth,
    'video_height': videoHeight,
    'video_bitrate_kbps': videoBitrateKbps,
    'video_filesize': videoFilesize,
    'entry_count': entryCount ?? entries.length,
    'entries': entries,
  };
}

Map<String, dynamic> videoExportJson({
  int id = 1,
  String sourceUrl = 'https://www.bilibili.com/video/BV1h7C1z6E3c',
  String? bvid = 'BV1h7C1z6E3c',
  int page = 1,
  String title = '测试视频',
  String uploader = '测试UP主',
  int? durationMs = 57887,
  String? coverUrl,
  int? audioBitrateKbps = 211,
  String status = 'pending',
  int receivedBytes = 0,
  int? totalBytes,
  String? filePath,
  int? fileSize,
  String? error,
  String format = 'm4a',
  String? batchId,
  int? batchIndex,
  String? videoCodec,
  int? videoWidth,
  int? videoHeight,
  int? videoBitrateKbps,
}) {
  return {
    'id': id,
    'source_url': sourceUrl,
    'bvid': bvid,
    'page': page,
    'title': title,
    'uploader': uploader,
    'duration_ms': durationMs,
    'cover_url': coverUrl,
    'audio_bitrate_kbps': audioBitrateKbps,
    'status': status,
    'received_bytes': receivedBytes,
    'total_bytes': totalBytes,
    'file_path': filePath,
    'file_size': fileSize,
    'error': error,
    'created_at': '2026-12-20T10:00:00',
    'updated_at': '2026-12-20T10:00:00',
    'format': format,
    'batch_id': batchId,
    'batch_index': batchIndex,
    'video_codec': videoCodec,
    'video_width': videoWidth,
    'video_height': videoHeight,
    'video_bitrate_kbps': videoBitrateKbps,
  };
}

Widget wrapWithProviders(AppController app, Widget child) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppController>.value(value: app),
      ChangeNotifierProvider.value(value: app.search),
      ChangeNotifierProvider.value(value: app.library),
      ChangeNotifierProvider.value(value: app.local),
      ChangeNotifierProvider.value(value: app.downloads),
      ChangeNotifierProvider.value(value: app.player),
      ChangeNotifierProvider.value(value: app.video),
    ],
    child: MaterialApp(
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      home: Scaffold(body: child),
    ),
  );
}
