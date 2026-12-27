import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/app_version.dart';
import 'package:magic_fetch_app/core/components/component_manager.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';

import 'component_test_helpers.dart';

Map<String, Object> _ffmpegEntries() => {
  'ffmpeg.exe': List<int>.filled(200, 1),
  'ffprobe.exe': List<int>.filled(100, 2),
  'LICENSE.txt': 'GPL-3.0-or-later',
};

void main() {
  late Directory temp;
  late String dataDir;
  late String appDir;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mf-manager-');
    dataDir = '${temp.path}\\data';
    appDir = '${temp.path}\\app';
    Directory(dataDir).createSync(recursive: true);
    Directory(appDir).createSync(recursive: true);
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ComponentManager makeManager({
    required ComponentManifest manifest,
    FakeDiskProbe? diskProbe,
    bool failSmoke = false,
    SidecarVersionProvider? sidecarVersionProvider,
    List<Duration> retryDelays = const [],
    List<String>? smokeCalls,
  }) {
    Future<ProcessResult> runner(String exe, List<String> args) async {
      smokeCalls?.add('$exe ${args.join(' ')}');
      if (failSmoke) return ProcessResult(0, 1, '', 'boom');
      return fakeVersionResult(exe);
    }
    return ComponentManager(
      dataDir: dataDir,
      appDir: appDir,
      manifest: manifest,
      diskProbe: diskProbe ?? FakeDiskProbe(),
      smokeRunner: runner,
      sidecarVersionProvider: sidecarVersionProvider,
      retryDelays: retryDelays,
      runInstallerInIsolate: false,
      now: () => DateTime.utc(2026, 12, 27, 12),
    );
  }

  Map<String, dynamic> readRuntime() =>
      jsonDecode(File('$dataDir\\runtime.json').readAsStringSync())
          as Map<String, dynamic>;

  Future<StubHttpServer> serveBytes(List<int> bytes, {String path = '/ffmpeg.zip'}) async {
    final server = await StubHttpServer.start();
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.add(bytes);
      await request.response.close();
    };
    return server;
  }

  test('安装 ffmpeg：写入 runtime.json、凭据、归属标记并回调 onChanged', () async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final server = await serveBytes(zipBytes);
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manifest = ComponentManifest([spec]);
    final manager = makeManager(manifest: manifest);
    addTearDown(manager.dispose);
    await manager.init();
    expect(manager.ffmpeg.installed, isFalse);
    expect(manager.missingManifest, isFalse);

    final changed = <String>[];
    manager.onChanged = changed.add;
    final ok = await manager.install(ComponentId.ffmpeg);
    expect(ok, isTrue);
    expect(manager.busy, isFalse);
    expect(manager.ffmpeg.phase, ComponentPhase.idle);
    expect(manager.ffmpeg.installed, isTrue);
    expect(manager.ffmpeg.error, isNull);
    expect(manager.ffmpeg.installedVersion, spec.version);
    final versionDir = '$dataDir\\tools\\ffmpeg\\${spec.version}';
    expect(manager.ffmpeg.executablePath, '$versionDir\\ffmpeg.exe');
    expect(File('$versionDir\\ffmpeg.exe').lengthSync(), 200);
    expect(File('$versionDir\\LICENSE.txt').readAsStringSync(), 'GPL-3.0-or-later');

    final runtime = readRuntime();
    expect(runtime['tools_dir'], isNull);
    expect(runtime['managed_ffmpeg'], '$versionDir\\ffmpeg.exe');
    expect(runtime['managed_ffprobe'], '$versionDir\\ffprobe.exe');

    final credential =
        jsonDecode(
              File('$dataDir\\tools\\ffmpeg\\installed.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    expect(credential['component'], 'ffmpeg');
    expect(credential['version'], spec.version);
    expect(credential['sha256'], spec.sha256);
    expect(credential['sizeBytes'], spec.sizeBytes);
    expect(credential['sourceUrl'], spec.urls.first);
    expect(credential['installRoot'], '$dataDir\\tools');
    expect(credential['installedAt'], '2026-12-27T12:00:00.000Z');

    expect(
      File('$dataDir\\tools\\.magic-fetch-tools.json').existsSync(),
      isTrue,
    );
    expect(changed, [ComponentId.ffmpeg]);
    final staging = Directory('$dataDir\\tools\\.staging');
    if (staging.existsSync()) expect(staging.listSync(), isEmpty);
    final log = File('$dataDir\\logs\\components.log').readAsStringSync();
    expect(log, contains('component=ffmpeg action=install result=成功'));

    // 新实例重新 init 仍检测为已安装
    final manager2 = makeManager(manifest: manifest);
    addTearDown(manager2.dispose);
    await manager2.init();
    expect(manager2.ffmpeg.installed, isTrue);
    expect(manager2.ffmpeg.executablePath, manager.ffmpeg.executablePath);
  });

  test('删除 ffmpeg：删除目录并清空 runtime.json managed_*', () async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final server = await serveBytes(zipBytes);
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = makeManager(manifest: ComponentManifest([spec]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(await manager.install(ComponentId.ffmpeg), isTrue);
    final changed = <String>[];
    manager.onChanged = changed.add;

    final error = await manager.remove(ComponentId.ffmpeg);
    expect(error, isNull);
    expect(manager.ffmpeg.installed, isFalse);
    expect(manager.ffmpeg.executablePath, isNull);
    expect(Directory('$dataDir\\tools\\ffmpeg').existsSync(), isFalse);
    final runtime = readRuntime();
    expect(runtime['managed_ffmpeg'], isNull);
    expect(runtime['managed_ffprobe'], isNull);
    expect(changed, [ComponentId.ffmpeg]);
    expect(await manager.remove(ComponentId.sidecar), '仅支持删除 ffmpeg 套件');
  });

  test('validateRoot：路径、非空无标记、空间、可写、固定磁盘校验', () async {
    final spec = testSpec(
      archiveBytes: const [1, 2, 3],
      urls: const ['https://example.test/a.zip'],
      installedBytes: 1024,
    );
    final probe = FakeDiskProbe();
    final manager = makeManager(
      manifest: ComponentManifest([spec]),
      diskProbe: probe,
    );
    addTearDown(manager.dispose);
    await manager.init();

    expect(await manager.validateRoot('relative\\dir'), contains('绝对路径'));
    expect(await manager.validateRoot('C:\\tmp\\..\\x'), contains('..'));
    expect(await manager.validateRoot('\\\\server\\share'), contains('固定磁盘'));

    final nonEmpty = Directory('${temp.path}\\nonempty')..createSync();
    File('${nonEmpty.path}\\a.txt').writeAsStringSync('x');
    expect(await manager.validateRoot(nonEmpty.path), '请选择空目录或之前的组件目录');

    File('${nonEmpty.path}\\.magic-fetch-tools.json').writeAsStringSync(
      '{"managed":true}',
    );
    expect(await manager.validateRoot(nonEmpty.path), isNull);

    expect(await manager.validateRoot('${temp.path}\\empty-root'), isNull);

    probe.free = 100;
    expect(
      await manager.validateRoot('${temp.path}\\empty-root-2'),
      contains('剩余空间不足'),
    );
    probe.free = 50 * 1024 * 1024 * 1024;

    probe.writable = false;
    expect(
      await manager.validateRoot('${temp.path}\\empty-root-2'),
      '所选目录不可写，请检查权限或选择其他目录',
    );
    probe.writable = true;

    probe.fixed = false;
    expect(
      await manager.validateRoot('${temp.path}\\empty-root-2'),
      contains('固定磁盘'),
    );
  });

  test('changeRoot 同盘迁移：目录移动、runtime.json 与凭据更新', () async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final server = await serveBytes(zipBytes);
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = makeManager(manifest: ComponentManifest([spec]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(await manager.install(ComponentId.ffmpeg), isTrue);
    final changed = <String>[];
    manager.onChanged = changed.add;

    final newRoot = '${temp.path}\\custom-tools';
    expect(await manager.changeRoot(newRoot), isNull);
    expect(manager.toolsRoot, newRoot);
    expect(manager.isCustomRoot, isTrue);
    expect(manager.ffmpeg.installed, isTrue);
    final newExe = '$newRoot\\ffmpeg\\${spec.version}\\ffmpeg.exe';
    expect(manager.ffmpeg.executablePath, newExe);
    expect(File(newExe).existsSync(), isTrue);
    expect(Directory('$dataDir\\tools\\ffmpeg').existsSync(), isFalse);

    final runtime = readRuntime();
    expect(runtime['tools_dir'], newRoot);
    expect(runtime['managed_ffmpeg'], newExe);
    expect(runtime['managed_ffprobe'], '$newRoot\\ffmpeg\\${spec.version}\\ffprobe.exe');
    final credential =
        jsonDecode(File('$newRoot\\ffmpeg\\installed.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(credential['installRoot'], newRoot);
    expect(File('$newRoot\\.magic-fetch-tools.json').existsSync(), isTrue);
    expect(changed, [ComponentId.ffmpeg]);
    final log = File('$dataDir\\logs\\components.log').readAsStringSync();
    expect(log, contains('action=migrate result=成功'));

    // 同一目录再次 changeRoot 为无操作
    expect(await manager.changeRoot(newRoot), isNull);
  });

  test('changeRoot 保存配置失败：回滚目录并保持旧根', () async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final server = await serveBytes(zipBytes);
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = makeManager(manifest: ComponentManifest([spec]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(await manager.install(ComponentId.ffmpeg), isTrue);
    final oldExe = manager.ffmpeg.executablePath!;

    // 让后续 runtime.json 保存失败：把文件替换成同名目录
    File('$dataDir\\runtime.json').deleteSync();
    Directory('$dataDir\\runtime.json').createSync();

    final newRoot = '${temp.path}\\custom-tools-fail';
    final error = await manager.changeRoot(newRoot);
    expect(error, startsWith('迁移失败'));
    expect(manager.toolsRoot, '$dataDir\\tools');
    expect(manager.isCustomRoot, isFalse);
    expect(File(oldExe).existsSync(), isTrue);
    expect(Directory('$newRoot\\ffmpeg').existsSync(), isFalse);
    expect(manager.ffmpeg.installed, isTrue);
    expect(manager.ffmpeg.phase, ComponentPhase.idle);
    expect(manager.busy, isFalse);
    final log = File('$dataDir\\logs\\components.log').readAsStringSync();
    expect(log, contains('action=migrate result=失败'));
  });

  test('verify：通过；文件缺失后标记未安装', () async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final server = await serveBytes(zipBytes);
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = makeManager(manifest: ComponentManifest([spec]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(await manager.install(ComponentId.ffmpeg), isTrue);

    expect(await manager.verify(ComponentId.ffmpeg), isTrue);
    expect(manager.ffmpeg.installed, isTrue);
    expect(manager.ffmpeg.error, isNull);

    File(manager.ffmpeg.executablePath!).deleteSync();
    expect(await manager.verify(ComponentId.ffmpeg), isFalse);
    expect(manager.ffmpeg.installed, isFalse);
    expect(manager.ffmpeg.error, '组件文件缺失或已损坏，请重新安装');
    expect(manager.busy, isFalse);
  });

  test('verify：冒烟失败标记未安装', () async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final server = await serveBytes(zipBytes);
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manifest = ComponentManifest([spec]);
    final good = makeManager(manifest: manifest);
    addTearDown(good.dispose);
    await good.init();
    expect(await good.install(ComponentId.ffmpeg), isTrue);

    final failing = makeManager(manifest: manifest, failSmoke: true);
    addTearDown(failing.dispose);
    await failing.init();
    expect(failing.ffmpeg.installed, isTrue);
    expect(await failing.verify(ComponentId.ffmpeg), isFalse);
    expect(failing.ffmpeg.installed, isFalse);
  });

  test('状态检测：清单 sha 不一致视为未安装（保留旧目录）；sidecar 版本不匹配', () async {
    final oldVersion = 'N-OLD';
    final oldDir = '$dataDir\\tools\\ffmpeg\\$oldVersion';
    Directory(oldDir).createSync(recursive: true);
    File('$oldDir\\ffmpeg.exe').writeAsBytesSync([1]);
    File('$oldDir\\ffprobe.exe').writeAsBytesSync([2]);
    File('$dataDir\\tools\\ffmpeg\\installed.json').writeAsStringSync(
      jsonEncode({
        'component': 'ffmpeg',
        'version': oldVersion,
        'sha256': 'old-sha',
        'sizeBytes': 1,
        'installedAt': '2026-01-01T00:00:00.000Z',
        'sourceUrl': 'https://example.test/old.zip',
        'installRoot': '$dataDir\\tools',
      }),
    );
    Directory('$appDir\\sidecar').createSync(recursive: true);
    File('$appDir\\sidecar\\magic-fetch-server.exe').writeAsBytesSync([1]);

    String? runningVersion = '1.6.0';
    final spec = testSpec(
      archiveBytes: const [1, 2, 3],
      urls: const ['https://example.test/a.zip'],
      installedBytes: 1024,
    );
    final manager = makeManager(
      manifest: ComponentManifest([spec]),
      sidecarVersionProvider: () async => runningVersion,
    );
    addTearDown(manager.dispose);
    await manager.init();

    expect(manager.ffmpeg.installed, isFalse);
    expect(Directory(oldDir).existsSync(), isTrue);
    expect(manager.sidecar.installed, isTrue);
    expect(manager.sidecar.versionMismatch, isTrue);
    expect(manager.sidecar.sidecarVersion, '1.6.0');
    expect(manager.sidecar.executablePath, '$appDir\\sidecar\\magic-fetch-server.exe');

    runningVersion = appVersion;
    await manager.refreshSidecar();
    expect(manager.sidecar.versionMismatch, isFalse);

    File('$appDir\\sidecar\\magic-fetch-server.exe').deleteSync();
    await manager.refreshSidecar();
    expect(manager.sidecar.installed, isFalse);
    expect(manager.sidecar.versionMismatch, isFalse);
  });

  test('安装 sidecar：解压到 <appDir>\\sidecar、写凭据、不写 runtime.json', () async {
    final zipBytes = buildZipBytes({
      'magic-fetch-server.exe': List<int>.filled(64, 1),
      '_internal/python312.dll': List<int>.filled(32, 2),
    });
    final server = await serveBytes(zipBytes, path: '/sidecar.zip');
    final spec = testSpec(
      id: ComponentId.sidecar,
      displayName: 'sidecar 本地服务',
      version: appVersion,
      fileName: 'sidecar.zip',
      archiveBytes: zipBytes,
      urls: [server.url('/sidecar.zip')],
      requiredFiles: const ['magic-fetch-server.exe'],
      exactMembers: null,
      installedBytes: 4096,
      licenseLabel: 'MIT',
    );
    String? runningVersion;
    final manager = makeManager(
      manifest: ComponentManifest([spec]),
      sidecarVersionProvider: () async => runningVersion,
    );
    addTearDown(manager.dispose);
    await manager.init();
    final ok = await manager.install(ComponentId.sidecar);
    expect(ok, isTrue);
    expect(manager.sidecar.installed, isTrue);
    expect(manager.sidecar.executablePath, '$appDir\\sidecar\\magic-fetch-server.exe');
    expect(
      File('$appDir\\sidecar\\_internal\\python312.dll').lengthSync(),
      32,
    );
    final credential =
        jsonDecode(File('$appDir\\sidecar\\installed.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(credential['component'], 'sidecar');
    expect(credential['version'], appVersion);
    expect(credential['installRoot'], '$appDir\\sidecar');
    expect(File('$dataDir\\runtime.json').existsSync(), isFalse);

    runningVersion = appVersion;
    await manager.refreshSidecar();
    expect(manager.sidecar.versionMismatch, isFalse);
    expect(manager.sidecar.sidecarVersion, appVersion);
  });

  test('setMirrorPrefix：校验、规范化保存与清除', () async {
    final manager = makeManager(manifest: const ComponentManifest([]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(
      await manager.setMirrorPrefix('http://example.com/'),
      '镜像地址必须以 https:// 开头',
    );
    expect(manager.mirrorPrefix, '');

    expect(await manager.setMirrorPrefix('https://mirror.example'), isNull);
    expect(manager.mirrorPrefix, 'https://mirror.example/');
    expect(readRuntime()['mirror_prefix'], 'https://mirror.example/');

    expect(await manager.setMirrorPrefix('   '), isNull);
    expect(manager.mirrorPrefix, '');
    expect(readRuntime()['mirror_prefix'], isNull);
  });

  test('取消安装：回到操作前状态、无错误、无 .part 残留，操作中互斥', () async {
    final payload = List<int>.filled(256 * 1024, 5);
    final server = await StubHttpServer.start();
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
    final spec = testSpec(
      archiveBytes: payload,
      urls: [server.url()],
      installedBytes: 4096,
    );
    final manager = makeManager(
      manifest: ComponentManifest([spec]),
      retryDelays: const [],
    );
    addTearDown(manager.dispose);
    await manager.init();

    final future = manager.install(ComponentId.ffmpeg);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (manager.ffmpeg.receivedBytes == 0 &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(manager.busy, isTrue);
    expect(manager.ffmpeg.phase, ComponentPhase.downloading);
    expect(manager.ffmpeg.receivedBytes, greaterThan(0));
    // 同一时刻只允许一个组件操作
    expect(await manager.install(ComponentId.sidecar), isFalse);

    manager.cancel();
    final ok = await future;
    expect(ok, isFalse);
    expect(manager.busy, isFalse);
    expect(manager.ffmpeg.phase, ComponentPhase.idle);
    expect(manager.ffmpeg.error, isNull);
    expect(manager.ffmpeg.installed, isFalse);
    final staging = Directory('$dataDir\\tools\\.staging');
    if (staging.existsSync()) expect(staging.listSync(), isEmpty);
  });

  test('下载校验失败：记录错误、不安装、可重试', () async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final tampered = List<int>.of(zipBytes)..[5] = (zipBytes[5] + 1) % 256;
    final server = await serveBytes(tampered);
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = makeManager(manifest: ComponentManifest([spec]));
    addTearDown(manager.dispose);
    await manager.init();
    final ok = await manager.install(ComponentId.ffmpeg);
    expect(ok, isFalse);
    expect(manager.ffmpeg.installed, isFalse);
    expect(manager.ffmpeg.phase, ComponentPhase.idle);
    expect(manager.ffmpeg.error, '校验失败：文件不完整或已损坏');
    expect(manager.busy, isFalse);
    final log = File('$dataDir\\logs\\components.log').readAsStringSync();
    expect(log, contains('component=ffmpeg action=install result=失败'));
  });

  test('占位空清单：missingManifest 为真，install 提示未内置组件清单', () async {
    final manager = makeManager(manifest: const ComponentManifest([]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(manager.missingManifest, isTrue);
    expect(manager.hasSpec(ComponentId.ffmpeg), isFalse);
    expect(await manager.install(ComponentId.ffmpeg), isFalse);
    expect(manager.ffmpeg.error, '当前版本未内置组件清单');
    expect(manager.busy, isFalse);
  });

  test('init 清理上次中断遗留的临时目录与 .part', () async {
    Directory('$dataDir\\tools\\ffmpeg\\.mf-ffmpeg.extracting-1').createSync(
      recursive: true,
    );
    final oldDir = Directory('$dataDir\\tools\\ffmpeg\\.mf-ffmpeg.old-2')
      ..createSync(recursive: true);
    File('${oldDir.path}\\x.txt').writeAsStringSync('x');
    Directory('$appDir\\.mf-sidecar.extracting-3').createSync(recursive: true);
    Directory('$dataDir\\tools\\.staging').createSync(recursive: true);
    File('$dataDir\\tools\\.staging\\old.part').writeAsStringSync('x');

    final manager = makeManager(manifest: const ComponentManifest([]));
    addTearDown(manager.dispose);
    await manager.init();

    expect(
      Directory('$dataDir\\tools\\ffmpeg\\.mf-ffmpeg.extracting-1').existsSync(),
      isFalse,
    );
    expect(
      Directory('$dataDir\\tools\\ffmpeg\\.mf-ffmpeg.old-2').existsSync(),
      isFalse,
    );
    expect(Directory('$appDir\\.mf-sidecar.extracting-3').existsSync(), isFalse);
    expect(File('$dataDir\\tools\\.staging\\old.part').existsSync(), isFalse);
  });

  test('init 读取 runtime.json 的自定义 tools_dir 与镜像配置', () async {
    final root = '${temp.path}\\custom-root';
    Directory(root).createSync();
    File('$dataDir\\runtime.json').writeAsStringSync(
      jsonEncode({
        'tools_dir': root,
        'mirror_prefix': 'https://mirror.example/',
        'managed_ffmpeg': null,
        'managed_ffprobe': null,
      }),
    );
    final manager = makeManager(manifest: const ComponentManifest([]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(manager.toolsRoot, root);
    expect(manager.isCustomRoot, isTrue);
    expect(manager.mirrorPrefix, 'https://mirror.example/');
  });

  test('init 遇到损坏的 runtime.json 视为空配置', () async {
    File('$dataDir\\runtime.json').writeAsStringSync('{not-json');
    final manager = makeManager(manifest: const ComponentManifest([]));
    addTearDown(manager.dispose);
    await manager.init();
    expect(manager.toolsRoot, '$dataDir\\tools');
    expect(manager.mirrorPrefix, '');
  });
}
