/// 搜索页状态：关键词、来源筛选、结果与失败源。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/api_client.dart';
import '../../core/app_controller.dart';
import '../../core/models.dart';

class SearchController extends ChangeNotifier {
  SearchController(this._app, {this.clientWaitTimeout = const Duration(seconds: 8)});

  final AppController _app;

  /// 启动期点击搜索时等待本地服务就绪的最长时间。
  final Duration clientWaitTimeout;

  Completer<ApiClient?>? _clientWaiter;

  bool loading = false;
  bool hasSearched = false;
  String keyword = '';
  String? error;
  List<TrackDto> items = const [];
  List<SourceFailureDto> failures = const [];

  /// 为空表示使用全部已启用源（由服务端决定）。
  final Set<String> selectedSources = <String>{};

  bool _disposed = false;
  int _requestSeq = 0;

  bool get hasSourceFilter => selectedSources.isNotEmpty;

  Future<void> search(String rawKeyword) async {
    final trimmed = rawKeyword.trim();
    if (trimmed.isEmpty) return;
    final seq = ++_requestSeq;
    keyword = trimmed;
    loading = true;
    error = null;
    _safeNotify();
    final api = await _waitForClient();
    if (seq != _requestSeq || _disposed) return;
    if (api == null) {
      loading = false;
      error = '本地服务未就绪，请稍候重试';
      _safeNotify();
      return;
    }
    try {
      final result = await api.search(
        trimmed,
        sources: selectedSources.isEmpty ? null : selectedSources.toList(),
      );
      if (seq != _requestSeq || _disposed) return;
      items = result.items;
      failures = result.failures;
    } on ApiException catch (e) {
      if (seq != _requestSeq || _disposed) return;
      error = e.message;
      items = const [];
      failures = const [];
    }
    loading = false;
    hasSearched = true;
    _safeNotify();
  }

  /// 本地服务启动期先等它就绪再发请求，避免用户刚打开就点搜索直接报错。
  Future<ApiClient?> _waitForClient() {
    final existing = _app.client;
    if (existing != null) return Future.value(existing);
    final completer = Completer<ApiClient?>();
    void onChanged() {
      if (completer.isCompleted) return;
      final client = _app.client;
      if (client != null) {
        completer.complete(client);
      } else if (_disposed ||
          _app.status == AppStatus.failed ||
          _app.status == AppStatus.disconnected) {
        completer.complete(null);
      }
    }

    _clientWaiter = completer;
    _app.addListener(onChanged);
    final timer = Timer(clientWaitTimeout, () {
      if (!completer.isCompleted) completer.complete(null);
    });
    return completer.future.whenComplete(() {
      timer.cancel();
      _app.removeListener(onChanged);
      if (identical(_clientWaiter, completer)) _clientWaiter = null;
    });
  }

  /// 离开搜索页时通知服务端丢弃本轮未持久化的待定搜索结果；失败静默。
  Future<void> endSession() async {
    final api = _app.client;
    if (api == null) return;
    try {
      await api.clearSearchSession();
    } on ApiException {
      // 清理待定会话是辅助操作，失败不影响页面切换。
    }
  }

  void toggleSource(String name) {
    if (!selectedSources.remove(name)) {
      selectedSources.add(name);
    }
    _safeNotify();
  }

  void clearSourceFilter() {
    if (selectedSources.isEmpty) return;
    selectedSources.clear();
    _safeNotify();
  }

  /// 用按曲目汇总的最新下载记录刷新结果行的已下载/下载状态。
  void applyLatestDownloads(Map<int, DownloadDto> latestByTrack) {
    if (items.isEmpty) return;
    var changed = false;
    final updated = items.map((item) {
      final latest = latestByTrack[item.id];
      final bool downloaded;
      final String? status;
      if (latest == null) {
        downloaded = false;
        status = null;
      } else if (latest.isDone && latest.filePath != null) {
        downloaded = true;
        status = 'done';
      } else {
        downloaded = false;
        status = latest.status;
      }
      if (item.downloaded == downloaded && item.downloadStatus == status) {
        return item;
      }
      changed = true;
      return item.copyWithDownloadState(downloaded: downloaded, downloadStatus: status);
    }).toList();
    if (changed) {
      items = updated;
      _safeNotify();
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final waiter = _clientWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete(null);
    super.dispose();
  }
}
