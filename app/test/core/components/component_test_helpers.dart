import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:magic_fetch_app/core/components/component_config.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';

class FakeDiskProbe implements DiskProbe {
  FakeDiskProbe({
    this.fixed = true,
    this.free = 50 * 1024 * 1024 * 1024,
    this.writable = true,
  });

  bool fixed;
  int free;
  bool writable;
  final List<String> writableProbes = [];

  @override
  bool isFixedDrive(String path) => fixed;

  @override
  int freeBytes(String path) => free;

  @override
  bool probeWritable(String directory) {
    writableProbes.add(directory);
    if (!writable) return false;
    Directory(directory).createSync(recursive: true);
    return true;
  }
}

Uint8List buildZipBytes(Map<String, Object> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    if (content is String) {
      archive.add(ArchiveFile.string(name, content));
    } else if (content is List<int>) {
      archive.add(ArchiveFile.bytes(name, content));
    } else {
      throw ArgumentError('unsupported entry content for $name');
    }
  });
  return ZipEncoder().encodeBytes(archive);
}

ComponentSpec testSpec({
  String id = ComponentId.ffmpeg,
  String displayName = 'ffmpeg 套件',
  String version = 'N-129410-g7deb6639f9',
  String fileName = 'ffmpeg.zip',
  required List<int> archiveBytes,
  required List<String> urls,
  int? sizeBytes,
  int? installedBytes,
  String? sha256,
  List<String> requiredFiles = const ['ffmpeg.exe', 'ffprobe.exe'],
  List<String>? exactMembers = const ['ffmpeg.exe', 'ffprobe.exe', 'LICENSE.txt'],
  String licenseLabel = 'GPL-3.0-or-later',
}) {
  return ComponentSpec(
    id: id,
    displayName: displayName,
    version: version,
    fileName: fileName,
    sizeBytes: sizeBytes ?? archiveBytes.length,
    installedBytes: installedBytes ?? 4096,
    sha256: sha256 ?? crypto.sha256.convert(archiveBytes).toString(),
    urls: urls,
    requiredFiles: requiredFiles,
    exactMembers: exactMembers,
    sourceLabel: 'BtbN/FFmpeg-Builds autobuild-2026-11-30-12-45',
    sourceUrl:
        'https://github.com/BtbN/FFmpeg-Builds/releases/tag/autobuild-2026-11-30-12-45',
    licenseLabel: licenseLabel,
  );
}

ProcessResult fakeVersionResult(String executable) {
  if (executable.endsWith('ffprobe.exe')) {
    return ProcessResult(0, 0, 'ffprobe version N-129410-g7deb6639f9', '');
  }
  return ProcessResult(0, 0, 'ffmpeg version N-129410-g7deb6639f9', '');
}


class StubHttpServer {
  StubHttpServer._(this._server);

  final HttpServer _server;
  final List<String> paths = [];
  final List<String?> userAgents = [];
  Future<void> Function(HttpRequest request) handler = (request) async {
    request.response.statusCode = 404;
    await request.response.close();
  };

  static Future<StubHttpServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final stub = StubHttpServer._(server);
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


class _RealHttpOverrides extends HttpOverrides {}

/// widget 测试中 flutter_test 会把全局 HttpOverrides 换成返回 400 的假客户端；
/// 组件下载器需要真实回环 HTTP 服务，这里绕过测试 mock 创建真实客户端。
HttpClient createRealHttpClient() =>
    HttpOverrides.runWithHttpOverrides(() => HttpClient(), _RealHttpOverrides());
