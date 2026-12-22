/// 历史页状态：本地搜索、来源/下载状态筛选、分页加载、删除本地文件。
library;

import 'package:flutter/foundation.dart';

import '../../core/api_client.dart';
import '../../core/app_controller.dart';
import '../../core/models.dart';

class LibraryController extends ChangeNotifier {
  LibraryController(this._app);

  static const int pageSize = 50;

  final AppController _app;

  List<TrackDto> items = const [];
  int total = 0;
  bool loading = false;
  bool loadingMore = false;
  bool hasLoadedOnce = false;
  String query = '';
  String? sourceFilter;
  String statusFilter = 'all';
  String? error;

  int _page = 1;
  bool _disposed = false;
  int _requestSeq = 0;

  bool get hasMore => items.length < total;

  Future<void> reload() async {
    final api = _app.client;
    if (api == null) return;
    final seq = ++_requestSeq;
    loading = true;
    error = null;
    _safeNotify();
    try {
      final result = await api.library(
        query: query.isEmpty ? null : query,
        source: sourceFilter,
        status: statusFilter,
        page: 1,
        pageSize: pageSize,
      );
      if (seq != _requestSeq || _disposed) return;
      items = result.items;
      total = result.total;
      _page = 1;
      hasLoadedOnce = true;
    } on ApiException catch (e) {
      if (seq != _requestSeq || _disposed) return;
      error = e.message;
    }
    loading = false;
    _safeNotify();
  }

  Future<void> loadMore() async {
    if (loading || loadingMore || !hasMore) return;
    final api = _app.client;
    if (api == null) return;
    final seq = _requestSeq;
    loadingMore = true;
    _safeNotify();
    try {
      final result = await api.library(
        query: query.isEmpty ? null : query,
        source: sourceFilter,
        status: statusFilter,
        page: _page + 1,
        pageSize: pageSize,
      );
      if (seq != _requestSeq || _disposed) return;
      final existingIds = items.map((item) => item.id).toSet();
      items = [
        ...items,
        ...result.items.where((item) => !existingIds.contains(item.id)),
      ];
      total = result.total;
      _page += 1;
    } on ApiException catch (e) {
      if (seq != _requestSeq || _disposed) return;
      error = e.message;
    }
    loadingMore = false;
    _safeNotify();
  }

  /// 清空试听历史并清理未下载且无下载记录的曲目；成功返回结果，失败设置 error 并返回 null。
  Future<HistoryClearDto?> clearHistory() async {
    final api = _app.client;
    if (api == null) {
      error = '本地服务未就绪';
      _safeNotify();
      return null;
    }
    try {
      final result = await api.clearHistory();
      _requestSeq++;
      query = '';
      sourceFilter = null;
      statusFilter = 'all';
      items = const [];
      total = 0;
      error = null;
      loading = false;
      loadingMore = false;
      hasLoadedOnce = true;
      _page = 1;
      _safeNotify();
      return result;
    } on ApiException catch (e) {
      error = e.message;
      _safeNotify();
      return null;
    }
  }

  Future<void> setQuery(String value) {
    query = value.trim();
    return reload();
  }

  Future<void> setSourceFilter(String? source) {
    sourceFilter = source;
    return reload();
  }

  Future<void> setStatusFilter(String status) {
    statusFilter = status;
    return reload();
  }

  /// 删除本地文件；成功返回 null，失败返回中文错误信息。
  Future<String?> deleteLocalFile(int trackId) async {
    final api = _app.client;
    if (api == null) return '本地服务未就绪';
    try {
      await api.deleteTrackFile(trackId);
    } on ApiException catch (e) {
      return e.message;
    }
    await reload();
    await _app.onTrackFileRemoved(trackId);
    return null;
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
