import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/app_version.dart';
import 'package:magic_fetch_app/core/components/component_downloader.dart';

import 'component_test_helpers.dart';

class _StubServer {
  _StubServer._(this._server);

  final HttpServer _server;
  final List<String> paths = [];
  final List<String?> userAgents = [];
  Future<void> Function(HttpRequest request) handler = (request) async {
    request.response.statusCode = 404;
    await request.response.close();
  };

  static Future<_StubServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final stub = _StubServer._(server);
    server.listen((request) async {
      stub.paths.add(request.uri.path);
      stub.userAgents.add(request.headers.value(HttpHeaders.userAgentHeader));
      try {
        await stub.handler(request);
      } catch (_) {
        // 客户端取消连接后服务端写入会失败，忽略
      }
    });
    return stub;
  }

  int get port => _server.port;

  String url([String path = '/a.zip']) => 'http://127.0.0.1:$port$path';

  Future<void> close() => _server.close(force: true);
}

Future<Directory> _tempDir() async {
  final dir = await Directory.systemTemp.createTemp('mf-downloader-');
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

void main() {
  test('流式下载成功：进度回调、UA、哈希校验并返回 .part', () async {
    final payload = List<int>.generate(300 * 1024 + 123, (i) => (i * 7) % 251);
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      final response = request.response;
      response.contentLength = payload.length;
      response.bufferOutput = false;
      const chunk = 64 * 1024;
      for (var i = 0; i < payload.length; i += chunk) {
        final end = i + chunk > payload.length ? payload.length : i + chunk;
        response.add(payload.sublist(i, end));
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await response.close();
    };
    final spec = testSpec(
      archiveBytes: payload,
      urls: [server.url('/ffmpeg.zip')],
    );
    final events = <DownloadProgress>[];
    final result = await ComponentDownloader(retryDelays: const []).download(
      spec: spec,
      stagingDir: staging.path,
      mirrorPrefix: null,
      onProgress: events.add,
      cancelToken: CancelToken(),
    );
    expect(File(result.partPath).readAsBytesSync(), payload);
    expect(result.sourceUrl, spec.urls.first);
    expect(events.first.receivedBytes, 0);
    expect(events.last.receivedBytes, payload.length);
    expect(events.last.fraction, 1.0);
    for (var i = 1; i < events.length; i++) {
      expect(
        events[i].receivedBytes,
        greaterThanOrEqualTo(events[i - 1].receivedBytes),
      );
    }
    expect(server.userAgents, ['magic-fetch/$appVersion']);
    expect(server.paths, ['/ffmpeg.zip']);
  });

  test('截断：报校验失败且不残留 .part', () async {
    final payload = List<int>.generate(1000, (i) => i % 256);
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.contentLength = payload.length - 10;
      request.response.add(payload.sublist(0, payload.length - 10));
      await request.response.close();
    };
    final spec = testSpec(archiveBytes: payload, urls: [server.url()]);
    await expectLater(
      ComponentDownloader(retryDelays: const []).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (_) {},
        cancelToken: CancelToken(),
      ),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          'message',
          '校验失败：文件不完整或已损坏',
        ),
      ),
    );
    expect(staging.listSync(), isEmpty);
  });

  test('同长度但哈希不符：报校验失败且不残留 .part', () async {
    final payload = List<int>.generate(512, (i) => i % 251);
    final tampered = List<int>.of(payload)..[10] = (payload[10] + 1) % 256;
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.add(tampered);
      await request.response.close();
    };
    final spec = testSpec(archiveBytes: payload, urls: [server.url()]);
    await expectLater(
      ComponentDownloader(retryDelays: const []).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (_) {},
        cancelToken: CancelToken(),
      ),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          'message',
          '校验失败：文件不完整或已损坏',
        ),
      ),
    );
    expect(staging.listSync(), isEmpty);
  });

  test('超长流立即中止并删除 .part', () async {
    final full = List<int>.filled(4096, 7);
    final expected = List<int>.filled(2048, 7);
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.bufferOutput = false;
      for (var i = 0; i < full.length; i += 512) {
        request.response.add(full.sublist(i, i + 512));
        await request.response.flush();
      }
      await request.response.close();
    };
    final spec = testSpec(
      archiveBytes: expected,
      urls: [server.url()],
      sizeBytes: expected.length,
    );
    final events = <DownloadProgress>[];
    await expectLater(
      ComponentDownloader(retryDelays: const []).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: events.add,
        cancelToken: CancelToken(),
      ),
      throwsA(isA<DownloadException>()),
    );
    for (final event in events) {
      expect(event.receivedBytes, lessThanOrEqualTo(expected.length));
    }
    expect(staging.listSync(), isEmpty);
  });

  test('404 不重试直接切换下一地址', () async {
    final payload = List<int>.generate(2048, (i) => i % 199);
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      if (request.uri.path == '/missing.zip') {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      request.response.add(payload);
      await request.response.close();
    };
    final spec = testSpec(
      archiveBytes: payload,
      urls: [server.url('/missing.zip'), server.url('/ok.zip')],
    );
    final stopwatch = Stopwatch()..start();
    final result = await ComponentDownloader(
      retryDelays: const [Duration(seconds: 5), Duration(seconds: 5)],
    ).download(
      spec: spec,
      stagingDir: staging.path,
      mirrorPrefix: null,
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );
    expect(stopwatch.elapsedMilliseconds, lessThan(4000));
    expect(server.paths, ['/missing.zip', '/ok.zip']);
    expect(result.sourceUrl, spec.urls[1]);
    expect(File(result.partPath).readAsBytesSync(), payload);
  });

  test('全部地址 404：报下载失败并带原因', () async {
    final payload = List<int>.filled(64, 1);
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    final spec = testSpec(
      archiveBytes: payload,
      urls: [server.url('/missing.zip')],
    );
    await expectLater(
      ComponentDownloader(retryDelays: const []).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (_) {},
        cancelToken: CancelToken(),
      ),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          'message',
          allOf(startsWith('下载失败：网络不可用或下载源不可达'), contains('HTTP 404')),
        ),
      ),
    );
    expect(server.paths, ['/missing.zip']);
    expect(staging.listSync(), isEmpty);
  });

  test('5xx 同一地址重试 2 次后切换镜像地址', () async {
    final payload = List<int>.generate(3000, (i) => i % 241);
    final staging = await _tempDir();
    final primary = await _StubServer.start();
    addTearDown(primary.close);
    primary.handler = (request) async {
      request.response.statusCode = 500;
      await request.response.close();
    };
    final mirror = await _StubServer.start();
    addTearDown(mirror.close);
    mirror.handler = (request) async {
      request.response.add(payload);
      await request.response.close();
    };
    final spec = testSpec(archiveBytes: payload, urls: [primary.url('/p.zip')]);
    final result = await ComponentDownloader(
      retryDelays: const [Duration.zero, Duration.zero],
    ).download(
      spec: spec,
      stagingDir: staging.path,
      mirrorPrefix: 'http://127.0.0.1:${mirror.port}/mirror/',
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );
    expect(primary.paths, ['/p.zip', '/p.zip', '/p.zip']);
    expect(mirror.paths, ['/mirror/${primary.url('/p.zip')}']);
    expect(result.sourceUrl, 'http://127.0.0.1:${mirror.port}/mirror/${primary.url('/p.zip')}');
    expect(File(result.partPath).readAsBytesSync(), payload);
  });

  test('连接失败：报网络不可用', () async {
    final payload = List<int>.filled(64, 1);
    final staging = await _tempDir();
    final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close(force: true);
    final spec = testSpec(
      archiveBytes: payload,
      urls: ['http://127.0.0.1:$port/a.zip'],
    );
    await expectLater(
      ComponentDownloader(retryDelays: const []).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (_) {},
        cancelToken: CancelToken(),
      ),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          'message',
          startsWith('下载失败：网络不可用或下载源不可达'),
        ),
      ),
    );
    expect(staging.listSync(), isEmpty);
  });

  test('取消下载：中断连接、删除 .part、抛 DownloadCancelled', () async {
    final payload = List<int>.filled(256 * 1024, 3);
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      final response = request.response;
      response.bufferOutput = false;
      response.contentLength = payload.length;
      for (var i = 0; i < payload.length; i += 4096) {
        response.add(payload.sublist(i, i + 4096));
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      await response.close();
    };
    final spec = testSpec(archiveBytes: payload, urls: [server.url()]);
    final token = CancelToken();
    final stopwatch = Stopwatch()..start();
    await expectLater(
      ComponentDownloader(retryDelays: const []).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (progress) {
          if (progress.receivedBytes > 0) token.cancel();
        },
        cancelToken: token,
      ),
      throwsA(isA<DownloadCancelled>()),
    );
    expect(stopwatch.elapsedMilliseconds, lessThan(3000));
    expect(token.isCancelled, isTrue);
    expect(staging.listSync(), isEmpty);
  });

  test('连接阶段取消：立即抛 DownloadCancelled，不等待连接超时', () async {
    final staging = await _tempDir();
    final client = _HangingHttpClient();
    final token = CancelToken();
    final spec = testSpec(
      archiveBytes: const [1, 2, 3],
      urls: ['http://127.0.0.1:9/a.zip'],
    );
    final stopwatch = Stopwatch()..start();
    Future<void>.delayed(const Duration(milliseconds: 80), token.cancel);
    await expectLater(
      ComponentDownloader(
        clientFactory: () => client,
        connectTimeout: const Duration(seconds: 10),
        retryDelays: const [],
      ).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (_) {},
        cancelToken: token,
      ),
      throwsA(isA<DownloadCancelled>()),
    );
    expect(stopwatch.elapsedMilliseconds, lessThan(1500));
    expect(client.closedForce, isTrue);
    expect(staging.listSync(), isEmpty);
  });

  test('等待响应头超时：按重试策略重试，第二次成功', () async {
    final payload = List<int>.generate(48 * 1024, (i) => i % 251);
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    server.handler = (request) async {
      if (server.paths.length == 1) {
        await release.future;
        return;
      }
      request.response.contentLength = payload.length;
      request.response.add(payload);
      await request.response.close();
    };
    final spec = testSpec(archiveBytes: payload, urls: [server.url()]);
    final result = await ComponentDownloader(
      responseTimeout: const Duration(milliseconds: 300),
      retryDelays: const [Duration(milliseconds: 20)],
    ).download(
      spec: spec,
      stagingDir: staging.path,
      mirrorPrefix: null,
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );
    expect(server.paths.length, 2);
    expect(File(result.partPath).readAsBytesSync(), payload);
  });

  test('等待响应头超时且无重试：报等待响应超时并清理 .part', () async {
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    server.handler = (request) async {
      await release.future;
    };
    final spec = testSpec(archiveBytes: const [1, 2, 3], urls: [server.url()]);
    await expectLater(
      ComponentDownloader(
        responseTimeout: const Duration(milliseconds: 250),
        retryDelays: const [],
      ).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (_) {},
        cancelToken: CancelToken(),
      ),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          'message',
          allOf(
            startsWith('下载失败：网络不可用或下载源不可达'),
            contains('等待服务器响应超时'),
          ),
        ),
      ),
    );
    expect(staging.listSync(), isEmpty);
  });

  test('下载中途长时间无数据：中断并报下载超时', () async {
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    server.handler = (request) async {
      final response = request.response;
      response.contentLength = 1024 * 1024;
      response.bufferOutput = false;
      response.add(List<int>.filled(1024, 7));
      await response.flush();
      await release.future;
    };
    final spec = testSpec(
      archiveBytes: List<int>.filled(1024 * 1024, 7),
      urls: [server.url()],
    );
    await expectLater(
      ComponentDownloader(
        stallTimeout: const Duration(milliseconds: 250),
        retryDelays: const [],
      ).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (_) {},
        cancelToken: CancelToken(),
      ),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          'message',
          allOf(
            startsWith('下载失败：网络不可用或下载源不可达'),
            contains('长时间未收到数据'),
          ),
        ),
      ),
    );
    expect(staging.listSync(), isEmpty);
  });

  test('下载中途无数据时取消：立即生效', () async {
    final staging = await _tempDir();
    final server = await _StubServer.start();
    addTearDown(server.close);
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    server.handler = (request) async {
      final response = request.response;
      response.contentLength = 1024 * 1024;
      response.bufferOutput = false;
      response.add(List<int>.filled(1024, 7));
      await response.flush();
      await release.future;
    };
    final spec = testSpec(
      archiveBytes: List<int>.filled(1024 * 1024, 7),
      urls: [server.url()],
    );
    final token = CancelToken();
    final stopwatch = Stopwatch()..start();
    await expectLater(
      ComponentDownloader(retryDelays: const []).download(
        spec: spec,
        stagingDir: staging.path,
        mirrorPrefix: null,
        onProgress: (progress) {
          if (progress.receivedBytes > 0) token.cancel();
        },
        cancelToken: token,
      ),
      throwsA(isA<DownloadCancelled>()),
    );
    expect(stopwatch.elapsedMilliseconds, lessThan(2000));
    expect(staging.listSync(), isEmpty);
  });
}

/// 模拟连接阶段一直挂起的 HttpClient（getUrl 永不返回）。
class _HangingHttpClient implements HttpClient {
  bool closedForce = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) =>
      Completer<HttpClientRequest>().future;

  @override
  set connectionTimeout(Duration? value) {}

  @override
  void close({bool force = false}) {
    closedForce = force;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
