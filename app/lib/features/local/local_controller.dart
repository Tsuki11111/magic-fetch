/// 「本地」页状态：读取当前下载目录并扫描其中的音频文件。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/api_client.dart';
import '../../core/app_controller.dart';
import '../../core/local_music_scanner.dart';

class LocalMusicController extends ChangeNotifier {
  LocalMusicController(this._app);

  final AppController _app;

  List<LocalMusicFile> items = const [];
  String? directory;
  bool loading = false;
  bool hasLoadedOnce = false;
  String? error;

  int _requestSeq = 0;
  bool _disposed = false;

  Future<void> reload() async {
    final api = _app.client;    if (api == null) {
      error = '本地服务未就绪';
      loading = false;
      _safeNotify();
      return;
    }
    final seq = ++_requestSeq;
    loading = true;
    error = null;
    _safeNotify();
    try {
      final settings = await api.getSettings();
      final files = await _app.musicScanner.scan(settings.downloadDir);
      if (seq != _requestSeq || _disposed) return;
      directory = settings.downloadDir;
      items = files;
      hasLoadedOnce = true;
    } on ApiException catch (e) {
      if (seq != _requestSeq || _disposed) return;
      error = e.message;
    } on FileSystemException catch (e) {
      if (seq != _requestSeq || _disposed) return;
      error = '读取下载目录失败：${e.message}';
    }
    loading = false;
    _safeNotify();
  }

  Future<void> refreshIfLoaded() async {
    if (hasLoadedOnce) await reload();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
