/// 本地 sidecar HTTP 客户端：统一附带 token、解析错误体、映射网络异常。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'models.dart';

class ApiException implements Exception {
  ApiException(this.statusCode, this.code, this.message);

  final int statusCode;
  final String code;
  final String message;

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({
    required this.baseUrl,
    required this.token,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 15),
  }) : _http = httpClient ?? http.Client();

  static const String tokenHeader = 'X-Music-Fetch-Token';

  final String baseUrl;
  final String token;
  final Duration timeout;
  final http.Client _http;

  Map<String, String> get _authHeaders => {tokenHeader: token};

  Uri _uri(String path, [Map<String, String>? query]) {
    final uri = Uri.parse('$baseUrl$path');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: {...uri.queryParameters, ...query});
  }

  Future<http.Response> _send(
    Future<http.Response> Function() request, {
    Duration? requestTimeout,
  }) async {
    try {
      return await request().timeout(requestTimeout ?? timeout);
    } on TimeoutException {
      throw ApiException(0, 'TIMEOUT', '请求超时，请稍后重试');
    } on http.ClientException catch (error) {
      throw ApiException(0, 'NETWORK_ERROR', '无法连接本地服务：${error.message}');
    } on SocketException catch (error) {
      throw ApiException(0, 'NETWORK_ERROR', '无法连接本地服务：${error.message}');
    }
  }

  dynamic _decode(http.Response response) {
    final body = response.bodyBytes.isEmpty ? '' : utf8.decode(response.bodyBytes);
    dynamic data;
    if (body.isNotEmpty) {
      try {
        data = jsonDecode(body);
      } on FormatException {
        data = null;
      }
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return data;
    }
    var code = 'HTTP_${response.statusCode}';
    var message = '请求失败（${response.statusCode}）';
    if (data is Map && data['error'] is Map) {
      final error = data['error'] as Map;
      code = (error['code'] ?? code).toString();
      message = (error['message'] ?? message).toString();
    }
    throw ApiException(response.statusCode, code, message);
  }

  Future<Map<String, dynamic>> _getObject(String path, {Map<String, String>? query}) async {
    final response = await _send(() => _http.get(_uri(path, query), headers: _authHeaders));
    final data = _decode(response);
    if (data is Map<String, dynamic>) return data;
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<bool> health() async {
    try {
      final response = await _http
          .get(_uri('/api/health'))
          .timeout(const Duration(seconds: 3));
      return response.statusCode == 200;
    } on Exception {
      return false;
    }
  }

  Future<List<SourceDto>> listSources() async {
    final response = await _send(() => _http.get(_uri('/api/sources'), headers: _authHeaders));
    final data = _decode(response);
    if (data is! List) {
      throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
    }
    return data.map((item) => SourceDto.fromJson(item as Map<String, dynamic>)).toList();
  }

  Future<SourceDto> updateSource(String name, bool enabled) async {
    final response = await _send(
      () => _http.patch(
        _uri('/api/sources/${Uri.encodeComponent(name)}'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({'enabled': enabled}),
      ),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return SourceDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<SearchResultDto> search(String keyword, {int limit = 20, List<String>? sources}) async {
    final query = <String, String>{
      'q': keyword,
      'limit': '$limit',
      if (sources != null && sources.isNotEmpty) 'sources': sources.join(','),
    };
    return SearchResultDto.fromJson(await _getObject('/api/search', query: query));
  }

  Future<LibraryResultDto> library({
    String? query,
    String? source,
    String status = 'all',
    int page = 1,
    int pageSize = 50,
  }) async {
    final params = <String, String>{
      'status': status,
      'page': '$page',
      'page_size': '$pageSize',
      if (query != null && query.isNotEmpty) 'q': query,
      if (source != null && source.isNotEmpty) 'source': source,
    };
    return LibraryResultDto.fromJson(await _getObject('/api/library', query: params));
  }

  /// 通知服务端丢弃本轮未持久化的待定搜索结果（离开搜索页时调用）。
  Future<int> clearSearchSession() async {
    final response = await _send(
      () => _http.delete(_uri('/api/search/session'), headers: _authHeaders),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return ((data['removed'] as num?) ?? 0).toInt();
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  /// 清空在线试听历史并清理未下载且无下载记录的曲目。
  Future<HistoryClearDto> clearHistory() async {
    final response = await _send(
      () => _http.delete(_uri('/api/library/history'), headers: _authHeaders),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return HistoryClearDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<SettingsDto> getSettings() async =>
      SettingsDto.fromJson(await _getObject('/api/settings'));

  Future<SettingsDto> updateSettings(String downloadDir) async {
    final response = await _send(
      () => _http.put(
        _uri('/api/settings'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({'download_dir': downloadDir}),
      ),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return SettingsDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<List<DownloadDto>> createDownloads(List<int> trackIds) async {
    final response = await _send(
      () => _http.post(
        _uri('/api/downloads'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({'track_ids': trackIds}),
      ),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic> && data['tasks'] is List) {
      return (data['tasks'] as List)
          .map((item) => DownloadDto.fromJson(item as Map<String, dynamic>))
          .toList();
    }
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<List<DownloadDto>> listDownloads({bool activeOnly = false}) async {
    final data = await _getObject(
      '/api/downloads',
      query: {'active': activeOnly ? '1' : '0'},
    );
    return ((data['items'] as List?) ?? const [])
        .map((item) => DownloadDto.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<DownloadDto> retryDownload(int downloadId) async {
    final response = await _send(
      () => _http.post(_uri('/api/downloads/$downloadId/retry'), headers: _authHeaders),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return DownloadDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<DownloadDto> cancelDownload(int downloadId) async {
    final response = await _send(
      () => _http.post(_uri('/api/downloads/$downloadId/cancel'), headers: _authHeaders),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return DownloadDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<void> deleteTrackFile(int trackId) async {
    final response = await _send(
      () => _http.delete(_uri('/api/tracks/$trackId/file'), headers: _authHeaders),
    );
    _decode(response);
  }

  Future<VideoToolsDto> getVideoTools() async =>
      VideoToolsDto.fromJson(await _getObject('/api/video/tools'));

  Future<VideoInfoDto> resolveVideo(String url) async {
    final response = await _send(
      () => _http.post(
        _uri('/api/video/resolve'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({'url': url}),
      ),
      requestTimeout: const Duration(seconds: 30),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return VideoInfoDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<VideoExportDto> createVideoExport(String url, {String format = 'm4a'}) async {
    final response = await _send(
      () => _http.post(
        _uri('/api/video/exports'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({'url': url, 'format': format}),
      ),
      requestTimeout: const Duration(seconds: 30),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return VideoExportDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<VideoExportBatchDto> createVideoExportBatch(String url, {String format = 'mp4'}) async {
    final response = await _send(
      () => _http.post(
        _uri('/api/video/exports/batch'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({'url': url, 'format': format}),
      ),
      requestTimeout: const Duration(seconds: 60),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return VideoExportBatchDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<List<VideoExportDto>> cancelVideoExportBatch(String batchId) async {
    final response = await _send(
      () => _http.post(
        _uri('/api/video/exports/batch/${Uri.encodeComponent(batchId)}/cancel'),
        headers: _authHeaders,
      ),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) {
      return ((data['items'] as List?) ?? const [])
          .map((item) => VideoExportDto.fromJson(item as Map<String, dynamic>))
          .toList();
    }
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<List<VideoExportDto>> listVideoExports({bool activeOnly = false}) async {
    final data = await _getObject(
      '/api/video/exports',
      query: {'active': activeOnly ? '1' : '0'},
    );
    return ((data['items'] as List?) ?? const [])
        .map((item) => VideoExportDto.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<VideoExportDto> retryVideoExport(int exportId) async {
    final response = await _send(
      () => _http.post(_uri('/api/video/exports/$exportId/retry'), headers: _authHeaders),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return VideoExportDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<VideoExportDto> cancelVideoExport(int exportId) async {
    final response = await _send(
      () => _http.post(_uri('/api/video/exports/$exportId/cancel'), headers: _authHeaders),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return VideoExportDto.fromJson(data);
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  Future<void> deleteVideoExportFile(int exportId) async {
    final response = await _send(
      () => _http.delete(_uri('/api/video/exports/$exportId/file'), headers: _authHeaders),
    );
    _decode(response);
  }

  Future<void> deleteVideoExport(int exportId, {bool deleteFile = false}) async {
    final response = await _send(
      () => _http.delete(
        _uri('/api/video/exports/$exportId', {'delete_file': deleteFile ? '1' : '0'}),
        headers: _authHeaders,
      ),
    );
    _decode(response);
  }

  Future<int> clearFinishedVideoExports() async {
    final response = await _send(
      () => _http.post(_uri('/api/video/exports/cleanup'), headers: _authHeaders),
    );
    final data = _decode(response);
    if (data is Map<String, dynamic>) return ((data['removed'] as num?) ?? 0).toInt();
    throw ApiException(response.statusCode, 'INVALID_RESPONSE', '服务返回数据格式异常');
  }

  /// 试听代理地址：音频引擎无法加自定义请求头，因此 token 走查询参数。
  String streamUrl(int trackId) =>
      '$baseUrl/api/stream/$trackId?token=${Uri.encodeQueryComponent(token)}';

  void close() => _http.close();
}
