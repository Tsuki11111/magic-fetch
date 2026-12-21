/// 下载队列控制器：创建/重试/取消任务，有活跃任务时每 600ms 轮询进度，结束后通知刷新。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/app_controller.dart';

class DownloadController extends ChangeNotifier {
  DownloadController(this._app, {this.pollInterval = const Duration(milliseconds: 600)});

  final AppController _app;
  final Duration pollInterval;

  /// 任务结束或状态刷新后回调（参数：按 trackId 汇总的最新下载记录）。
  void Function(Map<int, DownloadDto> latestByTrack)? onSettled;

  final Map<int, DownloadDto> _activeById = {};
  final Map<int, DownloadDto> _latestByTrack = {};
  Timer? _timer;
  bool _polling = false;
  bool _disposed = false;
  String? error;

  List<DownloadDto> get activeTasks => List.unmodifiable(_activeById.values);
  bool get hasActive => _activeById.isNotEmpty;
  Map<int, DownloadDto> get latestByTrack => Map.unmodifiable(_latestByTrack);

  DownloadDto? activeTaskForTrack(int trackId) {
    for (final task in _activeById.values) {
      if (task.trackId == trackId) return task;
    }
    return null;
  }

  DownloadDto? taskForTrack(int trackId) {
    return activeTaskForTrack(trackId) ?? _latestByTrack[trackId];
  }

  void _upsertLatestOnly(DownloadDto task) {
    final existing = _latestByTrack[task.trackId];
    if (existing == null || task.id >= existing.id) {
      _latestByTrack[task.trackId] = task;
    }
  }

  void _upsert(DownloadDto task) {
    _upsertLatestOnly(task);
    if (task.isActive) {
      _activeById[task.id] = task;
    } else {
      _activeById.remove(task.id);
    }
  }

  void _ensurePolling() {
    if (_timer != null || _disposed) return;
    _timer = Timer.periodic(pollInterval, (_) => _poll());
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<bool> enqueue(List<int> trackIds) async {
    if (trackIds.isEmpty) return false;
    final api = _app.client;
    if (api == null) {
      error = '本地服务未就绪';
      _safeNotify();
      return false;
    }
    try {
      final tasks = await api.createDownloads(trackIds);
      var anyActive = false;
      for (final task in tasks) {
        _upsert(task);
        if (task.isActive) anyActive = true;
      }
      error = null;
      _safeNotify();
      onSettled?.call(Map.unmodifiable(_latestByTrack));
      if (anyActive) _ensurePolling();
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> retry(int downloadId) async {
    final api = _app.client;
    if (api == null) return false;
    try {
      final task = await api.retryDownload(downloadId);
      _upsert(task);
      error = null;
      _safeNotify();
      onSettled?.call(Map.unmodifiable(_latestByTrack));
      if (task.isActive) _ensurePolling();
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> cancel(int downloadId) async {
    final api = _app.client;
    if (api == null) return false;
    try {
      final task = await api.cancelDownload(downloadId);
      _upsert(task);
      error = null;
      _safeNotify();
      if (task.isActive) {
        _ensurePolling();
      } else {
        onSettled?.call(Map.unmodifiable(_latestByTrack));
      }
      return true;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return false;
    }
  }

  /// 从服务端全量同步下载记录（启动、删除本地文件后调用）。
  Future<void> refreshFromServer({bool notifySettled = true}) async {
    final api = _app.client;
    if (api == null) return;
    try {
      final all = await api.listDownloads();
      _latestByTrack.clear();
      _activeById.clear();
      for (final task in all) {
        _upsert(task);
      }
      error = null;
      _safeNotify();
      if (notifySettled) {
        onSettled?.call(Map.unmodifiable(_latestByTrack));
      }
      if (_activeById.isNotEmpty) _ensurePolling();
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
    }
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
      final active = await api.listDownloads(activeOnly: true);
      final activeIds = active.map((task) => task.id).toSet();
      final finishedIds =
          _activeById.keys.where((id) => !activeIds.contains(id)).toSet();
      _activeById.clear();
      for (final task in active) {
        _activeById[task.id] = task;
        _upsertLatestOnly(task);
      }
      error = null;
      if (finishedIds.isNotEmpty) {
        final all = await api.listDownloads();
        for (final task in all) {
          _upsertLatestOnly(task);
          if (finishedIds.contains(task.id)) {
            _upsert(task);
          }
        }
        _safeNotify();
        onSettled?.call(Map.unmodifiable(_latestByTrack));
      } else {
        _safeNotify();
      }
      if (_activeById.isEmpty) _stopTimer();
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
