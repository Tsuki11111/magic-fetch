/// 组件包单文件流式下载：.part 暂存、大小上限、流式 SHA-256、重试/换源、取消、进度回调。
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../app_version.dart';
import 'component_manifest.dart';

class DownloadException implements Exception {
  DownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 用户取消：不视作错误，调用方清理 .part 后回到操作前状态。
class DownloadCancelled implements Exception {
  @override
  String toString() => '已取消';
}

class DownloadProgress {
  const DownloadProgress({
    required this.receivedBytes,
    required this.totalBytes,
    required this.speedBytesPerSec,
  });

  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSec;

  double get fraction {
    if (totalBytes <= 0) return 0;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }
}

class DownloadResult {
  const DownloadResult({required this.partPath, required this.sourceUrl});

  final String partPath;

  /// 实际成功的下载地址（写入安装凭据的 sourceUrl）。
  final String sourceUrl;
}

/// 取消令牌：可被界面取消按钮或管理器取消操作触发。
class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) => _listeners.remove(listener);
}

class _RetryableFailure implements Exception {
  _RetryableFailure(this.reason);
  final String reason;
}

class _FatalUrlFailure implements Exception {
  _FatalUrlFailure(this.reason);
  final String reason;
}

class _VerificationFailure implements Exception {}

class _StallTimeout implements Exception {
  const _StallTimeout();
}

/// 让 [future] 可被 [token] 立即中止：取消时不等底层连接超时，直接以 [DownloadCancelled] 结束。
/// 底层 future 之后的结果/错误会被吞掉，避免未处理异常。
Future<T> _cancelable<T>(Future<T> future, CancelToken token) {
  if (token.isCancelled) {
    future.ignore();
    return Future.error(DownloadCancelled());
  }
  final completer = Completer<T>();
  void onCancel() {
    if (!completer.isCompleted) completer.completeError(DownloadCancelled());
  }

  token.addListener(onCancel);
  future.then(
    (value) {
      if (!completer.isCompleted) completer.complete(value);
    },
    onError: (Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    },
  );
  return completer.future.whenComplete(() => token.removeListener(onCancel));
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class ComponentDownloader {
  ComponentDownloader({
    HttpClient Function()? clientFactory,
    this.connectTimeout = const Duration(seconds: 15),
    this.responseTimeout = const Duration(seconds: 20),
    this.stallTimeout = const Duration(seconds: 30),
    this.retryDelays = const [Duration(seconds: 1), Duration(seconds: 2)],
    DateTime Function()? now,
    this.speedSampleInterval = const Duration(milliseconds: 200),
  }) : _clientFactory = clientFactory ?? HttpClient.new,
       _now = now ?? DateTime.now;

  final HttpClient Function() _clientFactory;
  final Duration connectTimeout;

  /// 发出请求后等待响应头的上限；超时按可重试的网络失败处理。
  final Duration responseTimeout;

  /// 下载过程中连续未收到任何数据的上限；超时按可重试的网络失败处理。
  final Duration stallTimeout;

  /// 同一 URL 失败后的退避间隔；长度即同一 URL 的最大重试次数（默认 2 次：1s、2s）。
  final List<Duration> retryDelays;
  final DateTime Function() _now;
  final Duration speedSampleInterval;

  /// 下载 [spec] 到 [stagingDir] 下的 `.part`；成功返回其路径，失败抛 [DownloadException]，
  /// 取消抛 [DownloadCancelled]（两种情况都会清理 `.part`）。
  Future<DownloadResult> download({
    required ComponentSpec spec,
    required String stagingDir,
    String? mirrorPrefix,
    required void Function(DownloadProgress progress) onProgress,
    required CancelToken cancelToken,
  }) async {
    final candidates = spec.candidateUrls(mirrorPrefix);
    if (candidates.isEmpty) {
      throw DownloadException('当前版本未内置组件清单');
    }
    await Directory(stagingDir).create(recursive: true);
    final partPath =
        '$stagingDir${Platform.pathSeparator}${spec.id}-${spec.version}-${_now().millisecondsSinceEpoch}.part';
    var sawVerificationFailure = false;
    String? lastNetworkReason;
    try {
      for (final url in candidates) {
        final maxAttempts = 1 + retryDelays.length;
        for (var attempt = 0; attempt < maxAttempts; attempt++) {
          if (cancelToken.isCancelled) throw DownloadCancelled();
          var retryable = true;
          try {
            await _downloadOnce(
              spec: spec,
              url: url,
              partPath: partPath,
              onProgress: onProgress,
              cancelToken: cancelToken,
            );
            return DownloadResult(partPath: partPath, sourceUrl: url);
          } on DownloadCancelled {
            rethrow;
          } on _VerificationFailure {
            sawVerificationFailure = true;
            lastNetworkReason = null;
          } on _RetryableFailure catch (e) {
            lastNetworkReason = e.reason;
          } on _FatalUrlFailure catch (e) {
            lastNetworkReason = e.reason;
            retryable = false;
          }
          await _deleteQuietly(partPath);
          if (!retryable) break;
          if (attempt < maxAttempts - 1) {
            await _delay(retryDelays[attempt], cancelToken);
          }
        }
      }
      if (sawVerificationFailure) {
        throw DownloadException('校验失败：文件不完整或已损坏');
      }
      final reason = lastNetworkReason;
      throw DownloadException(
        reason == null ? '下载失败：网络不可用或下载源不可达' : '下载失败：网络不可用或下载源不可达（$reason）',
      );
    } on DownloadCancelled {
      await _deleteQuietly(partPath);
      rethrow;
    } on DownloadException {
      await _deleteQuietly(partPath);
      rethrow;
    }
  }

  Future<void> _downloadOnce({
    required ComponentSpec spec,
    required String url,
    required String partPath,
    required void Function(DownloadProgress progress) onProgress,
    required CancelToken cancelToken,
  }) async {
    if (cancelToken.isCancelled) throw DownloadCancelled();
    final client = _clientFactory();
    client.connectionTimeout = connectTimeout;
    IOSink? sink;
    var forceClosed = false;
    void onCancel() {
      forceClosed = true;
      client.close(force: true);
    }

    cancelToken.addListener(onCancel);
    try {
      final request = await _cancelable(
        client.getUrl(Uri.parse(url)),
        cancelToken,
      );
      request.headers.set(HttpHeaders.userAgentHeader, 'magic-fetch/$appVersion');
      request.followRedirects = true;
      final HttpClientResponse response;
      try {
        response = await _cancelable(
          request.close(),
          cancelToken,
        ).timeout(responseTimeout);
      } on TimeoutException {
        if (cancelToken.isCancelled) throw DownloadCancelled();
        throw _RetryableFailure('等待服务器响应超时');
      }
      if (cancelToken.isCancelled) {
        await response.drain<void>().catchError((_) {});
        throw DownloadCancelled();
      }
      final status = response.statusCode;
      if (status < 200 || status >= 300) {
        await response.drain<void>().catchError((_) {});
        if (status == 408 || status == 429 || status >= 500) {
          throw _RetryableFailure('HTTP $status');
        }
        throw _FatalUrlFailure('HTTP $status');
      }
      sink = File(partPath).openWrite();
      final digestSink = _DigestSink();
      final hashInput = sha256.startChunkedConversion(digestSink);
      var received = 0;
      var lastSampleTime = _now();
      var lastSampleBytes = 0;
      var speed = 0.0;
      onProgress(
        DownloadProgress(
          receivedBytes: 0,
          totalBytes: spec.sizeBytes,
          speedBytesPerSec: 0,
        ),
      );
      await for (final chunk in response.timeout(
        stallTimeout,
        onTimeout: (sink) => sink.addError(const _StallTimeout()),
      )) {
        if (cancelToken.isCancelled || forceClosed) throw DownloadCancelled();
        received += chunk.length;
        if (received > spec.sizeBytes) throw _VerificationFailure();
        hashInput.add(chunk);
        sink.add(chunk);
        final sampleTime = _now();
        final elapsedUs = sampleTime.difference(lastSampleTime).inMicroseconds;
        if (elapsedUs >= speedSampleInterval.inMicroseconds && elapsedUs > 0) {
          final instant = (received - lastSampleBytes) * 1000000 / elapsedUs;
          speed = speed == 0 ? instant : speed * 0.6 + instant * 0.4;
          lastSampleTime = sampleTime;
          lastSampleBytes = received;
        }
        onProgress(
          DownloadProgress(
            receivedBytes: received,
            totalBytes: spec.sizeBytes,
            speedBytesPerSec: speed,
          ),
        );
      }
      if (cancelToken.isCancelled) throw DownloadCancelled();
      await sink.flush();
      await sink.close();
      sink = null;
      hashInput.close();
      final digest = digestSink.value;
      if (received != spec.sizeBytes ||
          digest == null ||
          digest.toString() != spec.sha256) {
        throw _VerificationFailure();
      }
    } on DownloadCancelled {
      rethrow;
    } on _VerificationFailure {
      rethrow;
    } on _RetryableFailure {
      rethrow;
    } on _FatalUrlFailure {
      rethrow;
    } on _StallTimeout {
      if (cancelToken.isCancelled) throw DownloadCancelled();
      throw _RetryableFailure('下载超时：长时间未收到数据');
    } on TimeoutException {
      if (cancelToken.isCancelled) throw DownloadCancelled();
      throw _RetryableFailure('连接超时');
    } on SocketException catch (e) {
      if (cancelToken.isCancelled) throw DownloadCancelled();
      throw _RetryableFailure(e.message.isEmpty ? '网络错误' : e.message);
    } on HandshakeException catch (e) {
      if (cancelToken.isCancelled) throw DownloadCancelled();
      throw _RetryableFailure('TLS 握手失败：${e.message}');
    } on HttpException catch (e) {
      if (cancelToken.isCancelled) throw DownloadCancelled();
      throw _RetryableFailure(e.message.isEmpty ? '网络异常' : e.message);
    } on FileSystemException catch (e) {
      throw DownloadException('下载失败：无法写入暂存文件（${e.osError?.message ?? e.message}）');
    } finally {
      cancelToken.removeListener(onCancel);
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          // 中止时关闭失败的半成品文件会在调用方统一删除
        }
      }
      client.close(force: forceClosed || cancelToken.isCancelled);
    }
  }

  Future<void> _delay(Duration delay, CancelToken token) {
    if (token.isCancelled) return Future.error(DownloadCancelled());
    if (delay <= Duration.zero) return Future.value();
    final completer = Completer<void>();
    late void Function() listener;
    Timer? timer;
    listener = () {
      timer?.cancel();
      if (!completer.isCompleted) completer.completeError(DownloadCancelled());
    };
    token.addListener(listener);
    timer = Timer(delay, () {
      token.removeListener(listener);
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // 清理失败不覆盖主错误
    }
  }
}
