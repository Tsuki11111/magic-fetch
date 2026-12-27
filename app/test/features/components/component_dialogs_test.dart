import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/components/component_config.dart';
import 'package:magic_fetch_app/core/components/component_manager.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';
import 'package:magic_fetch_app/features/components/component_dialogs.dart';

import '../../core/components/component_test_helpers.dart';
import '../../helpers/fakes.dart';
import '../../helpers/test_app.dart';

Map<String, Object> _ffmpegEntries() => {
  'ffmpeg.exe': List<int>.filled(200, 1),
  'ffprobe.exe': List<int>.filled(100, 2),
  'LICENSE.txt': 'GPL-3.0-or-later',
};

void main() {
  testWidgets('确认页展示组件信息，下载完成后可打开本地目录与安装目录', (tester) async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    late StubHttpServer server;
    await tester.runAsync(() async {
      server = await StubHttpServer.start();
    });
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
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
    );
    await tester.runAsync(() => manager.init());
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
    );
    addTearDown(app.dispose);
    bool? result;

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                result = await showComponentInstallDialog(
                  context,
                  manager: manager,
                  componentId: ComponentId.ffmpeg,
                  folderOpener: opener,
                );
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开弹窗'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 确认页
    expect(find.text('下载 ffmpeg 套件'), findsOneWidget);
    expect(find.text(spec.version), findsOneWidget);
    expect(find.text(formatMegabytes(spec.sizeBytes)), findsOneWidget);
    expect(find.text(spec.urls.first), findsOneWidget);
    expect(
      find.text('${manager.ffmpegRoot}\\${spec.version}'),
      findsOneWidget,
    );
    expect(find.text('更改目录'), findsOneWidget);
    expect(find.text('开始下载'), findsOneWidget);

    await tester.tap(find.text('开始下载'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => manager.ffmpeg.installed && !manager.busy && result == null,
    );
    await tester.pump();

    // 成功页
    expect(find.text('下载安装完成'), findsOneWidget);
    expect(find.textContaining('已安装'), findsOneWidget);
    final exePath = manager.ffmpeg.executablePath!;
    await tester.tap(find.text('在本地目录打开'));
    await tester.pump();
    expect(opener.revealedFiles, [exePath]);
    await tester.tap(find.text('打开安装目录'));
    await tester.pump();
    expect(opener.openedDirectories, [File(exePath).parent.path]);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
    expect(find.text('下载安装完成'), findsNothing);
    expect(File(exePath).existsSync(), isTrue);
  });

  testWidgets('取消下载：关闭弹窗、回到操作前且不报错', (tester) async {
    final payload = List<int>.filled(256 * 1024, 3);
    late StubHttpServer server;
    await tester.runAsync(() async {
      server = await StubHttpServer.start();
    });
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
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
    );
    await tester.runAsync(() => manager.init());
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
    );
    addTearDown(app.dispose);
    bool? result;

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                result = await showComponentInstallDialog(
                  context,
                  manager: manager,
                  componentId: ComponentId.ffmpeg,
                );
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开弹窗'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('开始下载'));
    await tester.pump();
    await pumpUntil(tester, () => manager.ffmpeg.receivedBytes > 0);
    await tester.pump();

    expect(find.text('正在下载 ffmpeg 套件'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pump();
    await pumpUntil(tester, () => result != null);
    await tester.pumpAndSettle();
    expect(result, isFalse);
    expect(find.text('正在下载 ffmpeg 套件'), findsNothing);
    expect(find.text('下载安装失败'), findsNothing);
    expect(manager.ffmpeg.phase, ComponentPhase.idle);
    expect(manager.ffmpeg.error, isNull);
    expect(manager.ffmpeg.installed, isFalse);
    expect(manager.busy, isFalse);
  });

  testWidgets('失败页展示中文错误，重试成功后进入完成页', (tester) async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    late StubHttpServer server;
    await tester.runAsync(() async {
      server = await StubHttpServer.start();
    });
    addTearDown(server.close);
    var fail = true;
    server.handler = (request) async {
      if (fail) {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      request.response.add(zipBytes);
      await request.response.close();
    };
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
    );
    await tester.runAsync(() => manager.init());
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
    );
    addTearDown(app.dispose);
    bool? result;

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                result = await showComponentInstallDialog(
                  context,
                  manager: manager,
                  componentId: ComponentId.ffmpeg,
                );
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开弹窗'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('开始下载'));
    await tester.pump();
    await pumpUntil(tester, () => !manager.busy && manager.ffmpeg.error != null);
    await tester.pump();

    expect(find.text('下载安装失败'), findsOneWidget);
    expect(find.textContaining('下载失败：网络不可用或下载源不可达'), findsOneWidget);
    expect(manager.ffmpeg.installed, isFalse);

    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => manager.ffmpeg.installed && !manager.busy && result == null,
    );
    await tester.pump();
    expect(find.text('下载安装完成'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('占位空清单：确认页提示未内置组件清单且无法开始下载', (tester) async {
    final manager = createTempComponentManager();
    await tester.runAsync(() => manager.init());
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
    );
    addTearDown(app.dispose);
    bool? result;
    await tester.pumpWidget(
      wrapWithProviders(
        app,
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                result = await showComponentInstallDialog(
                  context,
                  manager: manager,
                  componentId: ComponentId.ffmpeg,
                );
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开弹窗'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('当前版本未内置组件清单'), findsOneWidget);
    expect(find.text('开始下载'), findsNothing);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  testWidgets('确认页更改目录：校验失败给出中文错误，成功后更新目标目录', (tester) async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 4096,
    );
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
    );
    await tester.runAsync(() => manager.init());
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
    );
    addTearDown(app.dispose);

    final holder = Directory.systemTemp.createTempSync('mf-pick-dir-');
    addTearDown(() {
      if (holder.existsSync()) holder.deleteSync(recursive: true);
    });
    final nonEmpty = Directory('${holder.path}\\nonempty')..createSync();
    File('${nonEmpty.path}\\a.txt').writeAsStringSync('x');
    final goodRoot = '${holder.path}\\good-root';
    String? picked;

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () {
                unawaited(
                  showComponentInstallDialog(
                    context,
                    manager: manager,
                    componentId: ComponentId.ffmpeg,
                    pickDirectory: () async => picked,
                  ),
                );
              },
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开弹窗'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    picked = nonEmpty.path;
    await tester.tap(find.text('更改目录'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => find.text('无法使用该目录').evaluate().isNotEmpty,
    );
    await tester.pump();
    expect(find.text('请选择空目录或之前的组件目录'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('下载 ffmpeg 套件'), findsOneWidget);
    expect(
      find.text('${manager.ffmpegRoot}\\${spec.version}'),
      findsOneWidget,
    );

    picked = goodRoot;
    await tester.tap(find.text('更改目录'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => manager.toolsRoot == normalizeRootPath(goodRoot) && !manager.busy,
    );
    await tester.pump();
    expect(
      find.text('${normalizeRootPath(goodRoot)}\\ffmpeg\\${spec.version}'),
      findsOneWidget,
    );
    final runtime =
        jsonDecode(File('${manager.dataDir}\\runtime.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(runtime['tools_dir'], normalizeRootPath(goodRoot));
  });
}
