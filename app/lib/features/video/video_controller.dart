/// 视频导出控制器：检测 ffmpeg、解析 B 站链接（单条/多 P/合集）、创建音频/视频/批量导出任务并轮询进度。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/api_client.dart';
import '../../core/app_controller.dart';
import '../../core/models.dart';

class VideoController extends ChangeNotifier {
  VideoController(this._app, {this.pollInterval = const Duration(milliseconds: 600)});

  final AppController _app;
  final Duration pollInterval;

  VideoToolsDto? tools;
  String? toolsError;
  bool resolving = false;
  VideoInfoDto? info;
  String? resolveError;
  List<VideoExportDto> exports = const [];
  String? error;

  Timer? _timer;
  bool _polling = false;
  bool _disposed = false;

  bool get hasActive => exports.any((item) => item.isActive);

  Future<void> loadTools() async {
    final api = _app.client;
    if (api == null) return;
    try {
      tools = await api.getVideoTools();
      toolsError = null;
    } on ApiException catch (e) {
      toolsError = e.message;
    }
    _safeNotify();
  }

  Future<bool> resolveUrl(String rawUrl) async {
    final url = rawUrl.trim();
    if (url.isEmpty) {
      resolveError = '请输入 B 站视频链接或 BV 号';
      _safeNotify();
      return false;
    }
    final api = _app.client;
    if (api == null) {
      resolveError = '本地服务未就绪';
      _safeNotify();
      return false;
    }
    resolving = true;
    resolveError = null;
    _safeNotify();
    try {
      info = await api.resolveVideo(url);
      return true;
    } on ApiException catch (e) {
      info = null;
      resolveError = e.message;
      return false;
    } finally {
      resolving = false;
      _safeNotify();
    }
  }

  Future<bool> export(String rawUrl, {String format = 'm4a'}) async {
    final url = rawUrl.trim();
    if (url.isEmpty) {
      error = '请输入 B 站视频链接或 BV 号';
      _safeNotify();
      return false;
    }
    final api = _app.client;
    if (api == null) {
      error = '本地服务未就绪';
      _safeNotify();
      return false;
    }
    try {
      final task = await api.createVideoExport(url, format: format);
      _upsert(task);
      error = null;
      _safeNotify();
      if (task.isActive) _ensurePolling();
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> exportBatch(String rawUrl) async {
    final url = rawUrl.trim();
    if (url.isEmpty) {
      error = '请输入 B 站视频链接、合集链接或 BV 号';
      _safeNotify();
      return false;
    }
    final api = _app.client;
    if (api == null) {
      error = '本地服务未就绪';
      _safeNotify();
      return false;
    }
    try {
      final batch = await api.createVideoExportBatch(url);
      for (final task in batch.items) {
        _upsert(task);
      }
      error = null;
      _safeNotify();
      if (hasActive) _ensurePolling();
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> cancelBatch(String batchId) async {
    final api = _app.client;
    if (api == null) return false;
    try {
      final items = await api.cancelVideoExportBatch(batchId);
      for (final task in items) {
        _upsert(task);
      }
      error = null;
      _safeNotify();
      if (!hasActive) _stopTimerIfNoActive();
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> retry(int exportId) async {
    final api = _app.client;
    if (api == null) return false;
    try {
      final task = await api.retryVideoExport(exportId);
      _upsert(task);
      error = null;
      _safeNotify();
      if (task.isActive) _ensurePolling();
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> cancel(int exportId) async {
    final api = _app.client;
    if (api == null) return false;
    try {
      final task = await api.cancelVideoExport(exportId);
      _upsert(task);
      error = null;
      _safeNotify();
      if (!task.isActive) _stopTimerIfNoActive();
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  /// 删除导出文件；成功返回 null，失败返回中文错误信息。
  Future<String?> deleteFile(int exportId) async {
    final api = _app.client;
    if (api == null) return '本地服务未就绪';
    try {
      await api.deleteVideoExportFile(exportId);
      await refreshFromServer();
      return null;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return e.message;
    }
  }

  /// 删除导出记录（可同时删除本地文件）；成功返回 null，失败返回中文错误信息。
  Future<String?> deleteExport(int exportId, {bool deleteFile = false}) async {
    final api = _app.client;
    if (api == null) return '本地服务未就绪';
    try {
      await api.deleteVideoExport(exportId, deleteFile: deleteFile);
      exports = List.unmodifiable(exports.where((item) => item.id != exportId));
      error = null;
      _stopTimerIfNoActive();
      _safeNotify();
      return null;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return e.message;
    }
  }

  /// 清理失败、已取消及本地文件已不存在的导出记录；成功返回清理条数，失败返回 null。
  Future<int?> clearFinishedExports() async {
    final api = _app.client;
    if (api == null) {
      error = '本地服务未就绪';
      _safeNotify();
      return null;
    }
    try {
      final removed = await api.clearFinishedVideoExports();
      await refreshFromServer();
      return removed;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return null;
    }
  }

  Future<void> refreshFromServer() async {
    final api = _app.client;
    if (api == null) return;
    try {
      final items = await api.listVideoExports();
      exports = List.unmodifiable(items..sort((a, b) => b.id.compareTo(a.id)));
      error = null;
      _safeNotify();
      if (hasActive) _ensurePolling();
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
    }
  }

  void clearInfo() {
    info = null;
    resolveError = null;
    _safeNotify();
  }

  void _upsert(VideoExportDto task) {
    final map = <int, VideoExportDto>{for (final item in exports) item.id: item};
    map[task.id] = task;
    final list = map.values.toList()..sort((a, b) => b.id.compareTo(a.id));
    exports = List.unmodifiable(list);
  }

  void _ensurePolling() {
    if (_timer != null || _disposed) return;
    _timer = Timer.periodic(pollInterval, (_) => _poll());
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _stopTimerIfNoActive() {
    if (!hasActive) _stopTimer();
  }

  Future<void> _poll() async {
    if (_polling || _disposed) return;
    _polling = true;
    try {
      final api = _app.client;
      if (api == null) {
        _stopTimer();
        return;
      }
      final active = await api.listVideoExports(activeOnly: true);
      final activeIds = active.map((item) => item.id).toSet();
      final finishedIds =
          exports.where((item) => item.isActive && !activeIds.contains(item.id)).map((item) => item.id).toSet();
      for (final task in active) {
        _upsert(task);
      }
      error = null;
      if (finishedIds.isNotEmpty || active.isEmpty) {
        final all = await api.listVideoExports();
        exports = List.unmodifiable(all..sort((a, b) => b.id.compareTo(a.id)));
        _safeNotify();
        if (!hasActive) _stopTimer();
      } else {
        _safeNotify();
      }
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
    } finally {
      _polling = false;
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTimer();
    super.dispose();
  }
}
