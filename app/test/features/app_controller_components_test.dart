import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:magic_fetch_app/core/api_client.dart';
import 'package:magic_fetch_app/core/app_controller.dart';
import 'package:magic_fetch_app/core/app_version.dart';
import 'package:magic_fetch_app/core/components/component_manager.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';

import '../core/components/component_test_helpers.dart';
import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  late Directory temp;
  late String dataDir;
  late String appDir;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mf-app-components-');
    dataDir = '${temp.path}\\data';
    appDir = '${temp.path}\\app';
    Directory(dataDir).createSync(recursive: true);
    Directory(appDir).createSync(recursive: true);
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ComponentManager makeManager(ComponentManifest manifest) {
    Future<ProcessResult> runner(String exe, List<String> args) async =>
        fakeVersionResult(exe);
    return ComponentManager(
      dataDir: dataDir,
      appDir: appDir,
      manifest: manifest,
      diskProbe: FakeDiskProbe(),
      httpClientFactory: createRealHttpClient,
      smokeRunner: runner,
      retryDelays: const [],
      runInstallerInIsolate: false,
      now: () => DateTime.utc(2026, 12, 27, 12),
    );
  }

  test('repairSidecar：停止旧服务 → 安装 sidecar → 重新启动', () async {
    final zipBytes = buildZipBytes({
      'magic-fetch-server.exe': List<int>.filled(64, 1),
      '_internal/python312.dll': List<int>.filled(32, 2),
    });
    final server = await StubHttpServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.add(zipBytes);
      await request.response.close();
    };
    final spec = testSpec(
      id: ComponentId.sidecar,
      displayName: 'sidecar 本地服务',
      version: appVersion,
      archiveBytes: zipBytes,
      urls: [server.url('/sidecar.zip')],
      requiredFiles: const ['magic-fetch-server.exe'],
      exactMembers: null,
      installedBytes: 4096,
    );
    final manager = makeManager(ComponentManifest([spec]));
    await manager.init();
    final sidecar = FakeSidecarManager(dataDir: dataDir, version: appVersion);
    final app = AppController(
      sidecar: sidecar,
      components: manager,
      audioBackend: FakeAudioBackend(),
      autoStart: false,
    );
    addTearDown(app.dispose);

    final ok = await app.repairSidecar();
    expect(ok, isTrue);
    expect(sidecar.events, ['stop', 'start']);
    expect(
      File('$appDir\\sidecar\\magic-fetch-server.exe').existsSync(),
      isTrue,
    );
    expect(app.status, AppStatus.ready);
  });

  test('repairSidecar 失败：仍尝试重新启动旧服务并返回 false', () async {
    final zipBytes = buildZipBytes({'magic-fetch-server.exe': [1, 2, 3]});
    final server = await StubHttpServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.statusCode = 404;
      await request.response.close();
    };
    final spec = testSpec(
      id: ComponentId.sidecar,
      displayName: 'sidecar 本地服务',
      version: appVersion,
      archiveBytes: zipBytes,
      urls: [server.url('/sidecar.zip')],
      requiredFiles: const ['magic-fetch-server.exe'],
      exactMembers: null,
      installedBytes: 4096,
    );
    final manager = makeManager(ComponentManifest([spec]));
    await manager.init();
    final sidecar = FakeSidecarManager(dataDir: dataDir, version: appVersion);
    final app = AppController(
      sidecar: sidecar,
      components: manager,
      audioBackend: FakeAudioBackend(),
      autoStart: false,
    );
    addTearDown(app.dispose);

    final ok = await app.repairSidecar();
    expect(ok, isFalse);
    expect(sidecar.events, ['stop', 'start']);
    expect(File('$appDir\\sidecar\\magic-fetch-server.exe').existsSync(), isFalse);
    expect(manager.sidecar.error, isNotNull);
    expect(app.status, AppStatus.ready);
  });

  test('安装 ffmpeg 后自动刷新视频工具状态', () async {
    final zipBytes = buildZipBytes({
      'ffmpeg.exe': List<int>.filled(200, 1),
      'ffprobe.exe': List<int>.filled(100, 2),
      'LICENSE.txt': 'GPL-3.0-or-later',
    });
    final server = await StubHttpServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.add(zipBytes);
      await request.response.close();
    };
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = makeManager(ComponentManifest([spec]));
    await manager.init();
    final app = AppController(
      components: manager,
      audioBackend: FakeAudioBackend(),
      autoStart: false,
    );
    addTearDown(app.dispose);
    var toolsReady = false;
    app.attachClientForTest(
      ApiClient(
        baseUrl: testBaseUrl,
        token: testToken,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/video/tools') {
            return jsonResponse(
              videoToolsJson(
                ffmpegAvailable: toolsReady,
                ffprobeAvailable: toolsReady,
                ffmpegVersion: toolsReady ? 'ffmpeg version N-129410' : null,
                ffmpegSource: toolsReady ? 'managed' : null,
              ),
            );
          }
          return jsonResponse(
            {'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}},
            statusCode: 404,
          );
        }),
      ),
    );
    await app.video.loadTools();
    expect(app.video.tools?.ready, isFalse);

    toolsReady = true;
    expect(await manager.install(ComponentId.ffmpeg), isTrue);
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (app.video.tools?.ready != true &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(app.video.tools?.ready, isTrue);
    expect(app.video.tools?.ffmpegSource, 'managed');
  });
}
