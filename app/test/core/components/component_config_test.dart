import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/components/component_config.dart';

import 'component_test_helpers.dart';

void main() {
  test('安装根目录格式校验与规范化', () {
    expect(validateRootSyntax(''), '请选择安装目录');
    expect(validateRootSyntax('tools'), contains('绝对路径'));
    expect(validateRootSyntax('\\\\server\\share'), contains('固定磁盘'));
    expect(validateRootSyntax('D:\\tools\\..\\x'), contains('..'));
    expect(validateRootSyntax('D:\\tools'), isNull);
    expect(validateRootSyntax('d:/tools/ffmpeg/'), isNull);

    expect(normalizeRootPath('d:/tools//ffmpeg/'), 'D:\\tools\\ffmpeg');
    expect(normalizeRootPath('D:\\'), 'D:\\');
    expect(normalizeRootPath('C:/'), 'C:\\');

    expect(isSameDrive('C:\\a', 'c:/b'), isTrue);
    expect(isSameDrive('C:\\a', 'D:\\b'), isFalse);
    expect(isSameDrive('relative', 'C:\\b'), isFalse);
    expect(isPathWithin('C:\\tools', 'C:\\tools\\ffmpeg\\x.exe'), isTrue);
    expect(isPathWithin('C:\\tools', 'C:\\tools2\\x.exe'), isFalse);
    expect(formatMegabytes(205975192), '196 MB');
    expect(formatMegabytes(1024 * 1024), '1.0 MB');
  });

  test('RuntimeConfigStore 读写、损坏容错与清除', () async {
    final dir = Directory.systemTemp.createTempSync('mf-runtime-cfg-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = RuntimeConfigStore(dir.path);
    expect((await store.load()).toolsDir, isNull);

    await store.save(
      const RuntimeConfig(
        toolsDir: 'D:\\tools',
        mirrorPrefix: 'https://mirror.example/',
        managedFfmpeg: 'D:\\tools\\ffmpeg\\v\\ffmpeg.exe',
        managedFfprobe: 'D:\\tools\\ffmpeg\\v\\ffprobe.exe',
      ),
    );
    final loaded = await store.load();
    expect(loaded.toolsDir, 'D:\\tools');
    expect(loaded.mirrorPrefix, 'https://mirror.example/');
    expect(loaded.managedFfmpeg, 'D:\\tools\\ffmpeg\\v\\ffmpeg.exe');
    expect(loaded.managedFfprobe, 'D:\\tools\\ffmpeg\\v\\ffprobe.exe');

    await store.save(const RuntimeConfig(toolsDir: 'D:\\tools'));
    final cleared = await store.load();
    expect(cleared.toolsDir, 'D:\\tools');
    expect(cleared.mirrorPrefix, isNull);
    expect(cleared.managedFfmpeg, isNull);
    expect(cleared.managedFfprobe, isNull);

    File(store.filePath).writeAsStringSync('{broken');
    expect((await store.load()).toolsDir, isNull);

    File(store.filePath).writeAsStringSync(jsonEncode(['not', 'a', 'map']));
    expect((await store.load()).toolsDir, isNull);
  });

  test('安装凭据解析容错', () {
    final valid = InstalledCredential.tryParse({
      'component': 'ffmpeg',
      'version': 'N-129410-g7deb6639f9',
      'sha256': 'abc',
      'sizeBytes': 123,
      'installedAt': '2026-12-27T12:00:00.000Z',
      'sourceUrl': 'https://example.test/a.zip',
      'installRoot': 'C:\\tools',
    });
    expect(valid, isNotNull);
    expect(valid!.sizeBytes, 123);
    expect(valid.withInstallRoot('D:\\tools').installRoot, 'D:\\tools');
    expect(valid.toJson()['sha256'], 'abc');

    expect(InstalledCredential.tryParse(null), isNull);
    expect(InstalledCredential.tryParse('x'), isNull);
    expect(InstalledCredential.tryParse({'component': 'ffmpeg'}), isNull);
    final badSize = valid.toJson()..['sizeBytes'] = '123';
    expect(InstalledCredential.tryParse(badSize), isNull);
  });

  test(
    'WindowsDiskProbe：系统盘识别为固定磁盘、可读空间、可写探测',
    () {
      if (!Platform.isWindows) return;
      final probe = WindowsDiskProbe();
      final temp = Directory.systemTemp;
      expect(probe.isFixedDrive(temp.path), isTrue);
      expect(probe.isFixedDrive('relative'), isFalse);
      expect(probe.isFixedDrive('\\\\server\\share'), isFalse);
      expect(probe.freeBytes(temp.path), greaterThan(0));
      final root = '${temp.path}\\mf-disk-probe-${DateTime.now().microsecondsSinceEpoch}';
      addTearDown(() {
        final dir = Directory(root);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      expect(probe.probeWritable(root), isTrue);
      expect(Directory(root).existsSync(), isTrue);
      // 写入探测文件已删除
      expect(Directory(root).listSync(), isEmpty);
    },
    skip: !Platform.isWindows,
  );

  test('validateToolsRoot：可写探测失败与标记文件', () async {
    final dir = Directory.systemTemp.createTempSync('mf-tools-root-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final root = '${dir.path}\\root';
    final probe = FakeDiskProbe();
    expect(
      await validateToolsRoot(
        root,
        requiredBytes: 10,
        diskProbe: probe,
      ),
      isNull,
    );

    Directory(root).createSync();
    File('$root\\random.txt').writeAsStringSync('x');
    expect(
      await validateToolsRoot(root, requiredBytes: 10, diskProbe: probe),
      '请选择空目录或之前的组件目录',
    );

    await ensureToolsMarker(root);
    expect(File('$root\\$toolsMarkerFileName').readAsStringSync(), contains('managed'));
    expect(
      await validateToolsRoot(root, requiredBytes: 10, diskProbe: probe),
      isNull,
    );

    probe.fixed = false;
    expect(
      await validateToolsRoot(root, requiredBytes: 10, diskProbe: probe),
      contains('固定磁盘'),
    );
  });
}
