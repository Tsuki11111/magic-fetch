/// 应用根控制器：协调 Sidecar 生命周期、ApiClient 与各功能控制器。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../features/downloads/download_controller.dart';
import '../features/library/library_controller.dart';
import '../features/local/local_controller.dart';
import '../features/player/player_controller.dart';
import '../features/search/search_controller.dart';
import '../features/video/video_controller.dart';
import 'api_client.dart';
import 'audio_backend.dart';
import 'components/component_manager.dart';
import 'components/component_manifest.dart';
import 'folder_opener.dart';
import 'local_music_scanner.dart';
import 'models.dart';
import 'sidecar_manager.dart';

enum AppStatus { starting, ready, disconnected, failed }

class AppController extends ChangeNotifier {
  AppController({
    SidecarManager? sidecar,
    AudioBackend? audioBackend,
    FolderOpener? folderOpener,
    LocalMusicScanner? musicScanner,
    ComponentManager? components,
    this.autoStart = true,
    Duration downloadPollInterval = const Duration(milliseconds: 600),
    Duration searchClientWaitTimeout = const Duration(seconds: 8),
  })  : sidecar = sidecar ?? SidecarManager(),
        folderOpener = folderOpener ?? const WindowsFolderOpener(),
        musicScanner = musicScanner ?? const IoLocalMusicScanner() {
    player = PlayerController(backend: audioBackend);
    player.streamUrlProvider = (trackId) => _client?.streamUrl(trackId);
    downloads = DownloadController(this, pollInterval: downloadPollInterval);
    search = SearchController(this, clientWaitTimeout: searchClientWaitTimeout);
    library = LibraryController(this);
    local = LocalMusicController(this);
    video = VideoController(this, pollInterval: downloadPollInterval);
    this.components =
        components ??
        ComponentManager(
          dataDir: this.sidecar.dataDir,
          appDir: File(Platform.resolvedExecutable).parent.path,
          folderOpener: this.folderOpener,
          sidecarVersionProvider: () => this.sidecar.fetchVersion(),
        );
    this.components.onChanged = _onComponentChanged;
    downloads.onSettled = _handleDownloadsSettled;
    this.sidecar.addListener(_onSidecarChanged);
  }

  final SidecarManager sidecar;
  final FolderOpener folderOpener;
  final LocalMusicScanner musicScanner;
  final bool autoStart;
  late final ComponentManager components;
  late final PlayerController player;
  late final DownloadController downloads;
  late final SearchController search;
  late final LibraryController library;
  late final LocalMusicController local;
  late final VideoController video;

  ApiClient? _client;
  bool _injectedClient = false;
  bool _disposed = false;

  List<SourceDto> sources = const [];
  String? sourcesError;

  ApiClient? get client => _client;

  AppStatus get status {
    if (_injectedClient && _client != null) return AppStatus.ready;
    switch (sidecar.status) {
      case SidecarStatus.starting:
        return AppStatus.starting;
      case SidecarStatus.ready:
        return _client != null ? AppStatus.ready : AppStatus.starting;
      case SidecarStatus.disconnected:
        return AppStatus.disconnected;
      case SidecarStatus.failed:
        return AppStatus.failed;
    }
  }

  String? get error => sidecar.error;
  List<String> get logTail => sidecar.logTail;

  Future<void> start() async {
    try {
      await components.init();
    } on Exception {
      // 组件状态检测失败不影响应用启动
    }
    if (autoStart) {
      await sidecar.start();
    }
  }

  void _onComponentChanged(String id) {
    if (id == ComponentId.ffmpeg && _client != null) {
      unawaited(video.loadTools());
    }
  }

  void _onSidecarChanged() {
    if (sidecar.status == SidecarStatus.ready &&
        sidecar.baseUrl != null &&
        sidecar.token != null) {
      final needsClient = _client == null ||
          _injectedClient ||
          _client!.baseUrl != sidecar.baseUrl ||
          _client!.token != sidecar.token;
      if (needsClient) {
        _client?.close();
        _client = ApiClient(baseUrl: sidecar.baseUrl!, token: sidecar.token!);
        _injectedClient = false;
      }
      if (!_disposed) unawaited(components.refreshSidecar());
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> restartSidecar() async {
    await sidecar.restart();
  }

  /// 修复 sidecar：停止当前进程 → 下载安装修复包 → 重新启动本地服务。
  ///
  /// 安装失败时仍会尝试重新启动旧 sidecar；返回是否安装成功。
  Future<bool> repairSidecar() async {
    await sidecar.stop();
    var ok = false;
    try {
      ok = await components.install(ComponentId.sidecar);
    } on Exception {
      ok = false;
    }
    await sidecar.start();
    return ok;
  }

  Future<void> loadSources() async {
    final api = _client;
    if (api == null) return;
    try {
      sources = await api.listSources();
      sourcesError = null;
    } on ApiException catch (e) {
      sourcesError = e.message;
    }
    if (!_disposed) notifyListeners();
  }

  Future<bool> setSourceEnabled(String name, bool enabled) async {
    final api = _client;
    if (api == null) return false;
    try {
      await api.updateSource(name, enabled);
      await loadSources();
      return true;
    } on ApiException catch (e) {
      sourcesError = e.message;
      if (!_disposed) notifyListeners();
      return false;
    }
  }

  String displayNameFor(String source) {
    for (final item in sources) {
      if (item.name == source) return item.displayName;
    }
    return source;
  }

  void _handleDownloadsSettled(Map<int, DownloadDto> latestByTrack) {
    search.applyLatestDownloads(latestByTrack);
    if (library.hasLoadedOnce) {
      unawaited(library.reload());
    }
    unawaited(local.refreshIfLoaded());
  }

  Future<void> onTrackFileRemoved(int trackId) async {
    await player.stopIfTrack(trackId);
    await downloads.refreshFromServer(notifySettled: false);
    search.applyLatestDownloads(downloads.latestByTrack);
  }

  @visibleForTesting
  void attachClientForTest(ApiClient client) {
    _client?.close();
    _client = client;
    _injectedClient = true;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    sidecar.removeListener(_onSidecarChanged);
    components.onChanged = null;
    components.dispose();
    downloads.onSettled = null;
    downloads.dispose();
    player.dispose();
    search.dispose();
    library.dispose();
    local.dispose();
    video.dispose();
    _client?.close();
    sidecar.dispose();
    super.dispose();
  }
}
