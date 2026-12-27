import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magic_fetch_app/core/api_client.dart';
import 'package:magic_fetch_app/core/app_controller.dart';
import 'package:magic_fetch_app/core/components/component_manager.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';
import 'package:magic_fetch_app/core/folder_opener.dart';
import 'package:magic_fetch_app/core/local_music_scanner.dart';
import 'package:magic_fetch_app/theme/app_theme.dart';
import 'package:provider/provider.dart';

import '../core/components/component_test_helpers.dart';
import 'fakes.dart';

const String testBaseUrl = 'http://127.0.0.1:18080';
const String testToken = 'test-token';

http.Response jsonResponse(Object body, {int statusCode = 200}) => http.Response(
      jsonEncode(body),
      statusCode,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// 创建使用临时目录与假磁盘探测的组件管理器（不触碰真实数据目录）。
ComponentManager createTempComponentManager({
  ComponentManifest manifest = const ComponentManifest([]),
  FakeDiskProbe? diskProbe,
  SidecarVersionProvider? sidecarVersionProvider,
  List<Duration> retryDelays = const [],
  bool failSmoke = false,
}) {
  final dir = Directory.systemTemp.createTempSync('mf-test-components-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  Future<ProcessResult> runner(String exe, List<String> args) async {
    if (failSmoke) return ProcessResult(0, 1, '', 'boom');
    return fakeVersionResult(exe);
  }

  return ComponentManager(
    dataDir: '${dir.path}\\data',
    appDir: '${dir.path}\\app',
    manifest: manifest,
    diskProbe: diskProbe ?? FakeDiskProbe(),
    httpClientFactory: createRealHttpClient,
    smokeRunner: runner,
    sidecarVersionProvider: sidecarVersionProvider,
    retryDelays: retryDelays,
    runInstallerInIsolate: false,
    now: () => DateTime.utc(2026, 12, 27, 12),
  );
}

AppController createTestApp(
  Future<http.Response> Function(http.Request request) handler, {
  FakeAudioBackend? backend,
  FolderOpener? folderOpener,
  LocalMusicScanner? musicScanner,
  ComponentManager? components,
  Duration pollInterval = const Duration(milliseconds: 20),
}) {
  final app = AppController(
    audioBackend: backend ?? FakeAudioBackend(),
    folderOpener: folderOpener,
    musicScanner: musicScanner,
    components: components ?? createTempComponentManager(),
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
  String? ffprobeVersion,
  String? ffmpegPath,
  String? ffprobePath,
  String? ffmpegSource,
  String? ffprobeSource,
  String? message,
}) {
  return {
    'ffmpeg_available': ffmpegAvailable,
    'ffprobe_available': ffprobeAvailable,
    'ffmpeg_version': ffmpegVersion,
    'ffprobe_version': ffprobeVersion,
    'ffmpeg_path': ffmpegPath,
    'ffprobe_path': ffprobePath,
    'ffmpeg_source': ffmpegSource,
    'ffprobe_source': ffprobeSource,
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

/// 等待真实异步操作（本地 HTTP / 文件 IO）完成并驱动界面重建；
/// 用于组件下载弹窗等涉及真实 IO 的 widget 测试。
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  if (!condition()) {
    fail('pumpUntil 等待超时');
  }
}

Widget wrapWithProviders(AppController app, Widget child) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppController>.value(value: app),
      ChangeNotifierProvider<ComponentManager>.value(value: app.components),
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
