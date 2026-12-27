import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/app_version.dart';
import 'package:magic_fetch_app/core/components/component_config.dart';
import 'package:magic_fetch_app/core/components/component_manager.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';
import 'package:magic_fetch_app/features/components/runtime_section.dart';

import '../../core/components/component_test_helpers.dart';
import '../../helpers/fakes.dart';
import '../../helpers/test_app.dart';

Map<String, Object> _ffmpegEntries() => {
  'ffmpeg.exe': List<int>.filled(200, 1),
  'ffprobe.exe': List<int>.filled(100, 2),
  'LICENSE.txt': 'GPL-3.0-or-later',
};

/// 直接写入已安装的 ffmpeg 文件与凭据（等价于一次成功安装的结果）。
void _writeInstalledFfmpeg(ComponentManager manager, ComponentSpec spec) {
  final versionDir = '${manager.ffmpegRoot}\\${spec.version}';
  Directory(versionDir).createSync(recursive: true);
  File('$versionDir\\ffmpeg.exe').writeAsBytesSync([1]);
  File('$versionDir\\ffprobe.exe').writeAsBytesSync([2]);
  File('$versionDir\\LICENSE.txt').writeAsStringSync('GPL-3.0-or-later');
  File('${manager.ffmpegRoot}\\installed.json').writeAsStringSync(
    jsonEncode({
      'component': 'ffmpeg',
      'version': spec.version,
      'sha256': spec.sha256,
      'sizeBytes': spec.sizeBytes,
      'installedAt': '2026-12-27T12:00:00.000Z',
      'sourceUrl': spec.urls.first,
      'installRoot': manager.toolsRoot,
    }),
  );
}

void main() {
  testWidgets('占位空清单：显示默认目录与未安装状态，下载按钮禁用并给出提示', (tester) async {
    final manager = createTempComponentManager();
    await tester.runAsync(() => manager.init());
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
      folderOpener: FakeFolderOpener(),
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        const SingleChildScrollView(child: RuntimeSection()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('运行环境'), findsOneWidget);
    expect(find.text('组件安装目录'), findsOneWidget);
    expect(find.text(manager.toolsRoot), findsOneWidget);
    expect(find.text('默认目录'), findsOneWidget);
    expect(find.text('ffmpeg 套件'), findsOneWidget);
    expect(find.text('未安装'), findsOneWidget);
    expect(find.text('sidecar 本地服务'), findsOneWidget);
    expect(find.text('未找到内置服务程序'), findsOneWidget);
    expect(find.text(manager.sidecarExePath), findsOneWidget);

    final downloadButtons = tester
        .widgetList<FilledButton>(find.widgetWithText(FilledButton, '下载'))
        .toList();
    expect(downloadButtons, hasLength(2));
    expect(downloadButtons.every((button) => button.onPressed == null), isTrue);
    expect(find.byTooltip('当前版本未内置组件清单'), findsNWidgets(2));

    expect(find.textContaining('BtbN/FFmpeg-Builds'), findsOneWidget);
    expect(find.textContaining('GPL-3.0-or-later'), findsOneWidget);
    expect(find.text('下载源：GitHub Release（默认）'), findsOneWidget);
    expect(find.text('下载镜像'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '更改…'), findsOneWidget);
  });

  testWidgets('已安装 ffmpeg：显示已下载状态，可在本地打开、校验并删除', (tester) async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 4096,
    );
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
    );
    _writeInstalledFfmpeg(manager, spec);
    await tester.runAsync(() => manager.init());
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
      folderOpener: opener,
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        const SingleChildScrollView(child: RuntimeSection()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已下载 · ${spec.version}'), findsOneWidget);
    final exePath = manager.ffmpeg.executablePath!;
    expect(find.text(exePath), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '在本地目录打开'));
    await tester.pumpAndSettle();
    expect(opener.revealedFiles, [exePath]);

    // 溢出菜单：重新校验
    await tester.tap(find.byTooltip('更多操作').first);
    await tester.pumpAndSettle();
    expect(find.text('重新校验'), findsOneWidget);
    expect(find.text('打开安装目录'), findsOneWidget);
    expect(find.text('重新安装'), findsOneWidget);
    expect(find.text('删除组件'), findsOneWidget);
    await tester.tap(find.text('重新校验'));
    await tester.pump();
    await pumpUntil(
      tester,
      () =>
          !manager.busy &&
          manager.ffmpeg.error == null &&
          find.text('ffmpeg 套件校验通过').evaluate().isNotEmpty,
    );
    expect(manager.ffmpeg.installed, isTrue);

    // 溢出菜单：打开安装目录
    await tester.tap(find.byTooltip('更多操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开安装目录'));
    await tester.pumpAndSettle();
    expect(opener.openedDirectories, [manager.ffmpegRoot]);

    // 溢出菜单：删除组件（需确认）
    await tester.tap(find.byTooltip('更多操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除组件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('将删除已下载的 ffmpeg 套件（${spec.version}）'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => !manager.busy && !manager.ffmpeg.installed,
    );
    // 前一条「校验通过」提示仍在展示时，新提示会排队；推进时间让它出现。
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('已删除 ffmpeg 套件'), findsOneWidget);
    expect(find.text('未安装'), findsOneWidget);
    expect(find.text('已下载 · ${spec.version}'), findsNothing);
  });

  testWidgets('ffmpeg 使用环境变量或系统 PATH 时显示对应来源', (tester) async {
    final manager = createTempComponentManager();
    await tester.runAsync(() => manager.init());
    var toolsJson = videoToolsJson(
      ffmpegVersion: 'ffmpeg version 9.1',
      ffmpegPath: 'C:/env/ffmpeg.exe',
      ffmpegSource: 'env',
    );
    final app = createTestApp(
      (request) async {
        if (request.url.path == '/api/video/tools') return jsonResponse(toolsJson);
        return jsonResponse({'error': 'not used'}, statusCode: 404);
      },
      components: manager,
    );
    addTearDown(app.dispose);
    await app.video.loadTools();

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        const SingleChildScrollView(child: RuntimeSection()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('使用环境变量 · ffmpeg version 9.1'), findsOneWidget);
    expect(find.text('C:/env/ffmpeg.exe'), findsOneWidget);

    toolsJson = videoToolsJson(
      ffmpegVersion: 'ffmpeg version 9.1',
      ffmpegPath: 'C:/bin/ffmpeg.exe',
      ffmpegSource: 'path',
    );
    await app.video.loadTools();
    await tester.pumpAndSettle();
    expect(find.text('使用系统 PATH · ffmpeg version 9.1'), findsOneWidget);
    expect(find.text('C:/bin/ffmpeg.exe'), findsOneWidget);

    toolsJson = videoToolsJson(
      ffmpegAvailable: false,
      ffprobeAvailable: false,
      ffmpegVersion: null,
      message: '未检测到 ffmpeg 与 ffprobe',
    );
    await app.video.loadTools();
    await tester.pumpAndSettle();
    expect(find.text('未安装'), findsOneWidget);
  });

  testWidgets('sidecar：版本不匹配提示、本地打开与缺失状态', (tester) async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final spec = testSpec(
      id: ComponentId.sidecar,
      displayName: 'sidecar 本地服务',
      version: appVersion,
      archiveBytes: zipBytes,
      urls: const ['https://example.test/sidecar.zip'],
      requiredFiles: const ['magic-fetch-server.exe'],
      exactMembers: null,
      installedBytes: 4096,
    );
    String? runningVersion = '1.6.0';
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
      sidecarVersionProvider: () async => runningVersion,
    );
    Directory('${manager.appDir}\\sidecar').createSync(recursive: true);
    File(manager.sidecarExePath).writeAsBytesSync([1]);
    await tester.runAsync(() => manager.init());
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
      folderOpener: opener,
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        const SingleChildScrollView(child: RuntimeSection()),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('版本不匹配 · 运行中 1.6.0，应为 $appVersion'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '在本地目录打开'));
    await tester.pumpAndSettle();
    expect(opener.revealedFiles, [manager.sidecarExePath]);

    // sidecar 溢出菜单
    await tester.tap(find.byTooltip('更多操作').last);
    await tester.pumpAndSettle();
    expect(find.text('重新下载 sidecar'), findsOneWidget);
    expect(find.text('打开安装目录'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    runningVersion = appVersion;
    await tester.runAsync(() => manager.refreshSidecar());
    await tester.pumpAndSettle();
    expect(find.text('版本 $appVersion'), findsOneWidget);

    File(manager.sidecarExePath).deleteSync();
    await tester.runAsync(() => manager.refreshSidecar());
    await tester.pumpAndSettle();
    expect(find.text('未找到内置服务程序'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '下载'), findsNWidgets(2));
  });

  testWidgets('更改安装目录：校验失败提示错误，成功后更新并写入 runtime.json', (tester) async {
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
      folderOpener: FakeFolderOpener(),
    );
    addTearDown(app.dispose);
    final holder = Directory.systemTemp.createTempSync('mf-root-test-');
    addTearDown(() {
      if (holder.existsSync()) holder.deleteSync(recursive: true);
    });
    final nonEmpty = Directory('${holder.path}\\nonempty')..createSync();
    File('${nonEmpty.path}\\a.txt').writeAsStringSync('x');
    final newRoot = '${holder.path}\\new-root';
    String? picked = nonEmpty.path;

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        SingleChildScrollView(
          child: RuntimeSection(pickDirectory: () async => picked),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, '更改…'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => find.text('无法使用该目录').evaluate().isNotEmpty,
    );
    await tester.pump();
    expect(find.text('请选择空目录或之前的组件目录'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(manager.toolsRoot, '${manager.dataDir}\\tools');

    picked = newRoot;
    await tester.tap(find.widgetWithText(OutlinedButton, '更改…'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => manager.toolsRoot == normalizeRootPath(newRoot) && !manager.busy,
    );
    await tester.pumpAndSettle();
    expect(find.text('组件安装目录已更新'), findsOneWidget);
    expect(find.text('自定义目录'), findsOneWidget);
    final runtime =
        jsonDecode(File('${manager.dataDir}\\runtime.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(runtime['tools_dir'], normalizeRootPath(newRoot));
  });

  testWidgets('更改安装目录：已安装 ffmpeg 时确认后迁移', (tester) async {
    final zipBytes = buildZipBytes(_ffmpegEntries());
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 4096,
    );
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
    );
    _writeInstalledFfmpeg(manager, spec);
    await tester.runAsync(() => manager.init());
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
      folderOpener: FakeFolderOpener(),
    );
    addTearDown(app.dispose);
    final holder = Directory.systemTemp.createTempSync('mf-root-move-');
    addTearDown(() {
      if (holder.existsSync()) holder.deleteSync(recursive: true);
    });
    final newRoot = '${holder.path}\\moved-tools';

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        SingleChildScrollView(
          child: RuntimeSection(pickDirectory: () async => newRoot),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, '更改…'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => find.text('迁移组件目录').evaluate().isNotEmpty,
    );
    await tester.pump();
    expect(find.textContaining(normalizeRootPath(newRoot)), findsOneWidget);
    await tester.tap(find.text('开始迁移'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => manager.toolsRoot == normalizeRootPath(newRoot) && !manager.busy,
    );
    await tester.pumpAndSettle();
    expect(manager.ffmpeg.installed, isTrue);
    expect(
      File('${normalizeRootPath(newRoot)}\\ffmpeg\\${spec.version}\\ffmpeg.exe')
          .existsSync(),
      isTrue,
    );
    expect(find.textContaining('已下载 · ${spec.version}'), findsOneWidget);
  });

  testWidgets('下载镜像：非法地址提示错误，合法地址保存并展示', (tester) async {
    final manager = createTempComponentManager();
    await tester.runAsync(() => manager.init());
    final app = createTestApp(
      (request) async => jsonResponse({'error': 'not used'}, statusCode: 404),
      components: manager,
      folderOpener: FakeFolderOpener(),
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(
      wrapWithProviders(
        app,
        const SingleChildScrollView(child: RuntimeSection()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('下载镜像'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'http://example.com/');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('镜像地址必须以 https:// 开头'), findsOneWidget);
    expect(manager.mirrorPrefix, '');

    await tester.enterText(find.byType(TextField), 'https://mirror.example');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await pumpUntil(
      tester,
      () =>
          manager.mirrorPrefix == 'https://mirror.example/' &&
          find.text('下载镜像设置已保存').evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('下载源：镜像 https://mirror.example/'), findsOneWidget);
    final runtime =
        jsonDecode(File('${manager.dataDir}\\runtime.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(runtime['mirror_prefix'], 'https://mirror.example/');
  });
}
