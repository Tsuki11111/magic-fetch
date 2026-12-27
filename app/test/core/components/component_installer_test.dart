import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/components/component_installer.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';

import 'component_test_helpers.dart';

void main() {
  late Directory work;
  setUp(() {
    work = Directory.systemTemp.createTempSync('mf-installer-');
  });
  tearDown(() {
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  ComponentInstaller makeInstaller({
    bool failSmoke = false,
    List<String>? calls,
  }) {
    return ComponentInstaller(
      runInIsolate: false,
      smokeTimeout: const Duration(seconds: 2),
      smokeRunner: (exe, args) async {
        calls?.add('$exe ${args.join(' ')}');
        if (failSmoke) return ProcessResult(0, 1, '', 'boom');
        return fakeVersionResult(exe);
      },
    );
  }

  Map<String, Object> ffmpegEntries() => {
    'ffmpeg.exe': List<int>.filled(100, 1),
    'ffprobe.exe': List<int>.filled(80, 2),
    'LICENSE.txt': 'GPL-3.0-or-later',
  };

  test('白名单通过、冒烟通过并原子切换到目标目录', () async {
    final bytes = buildZipBytes(ffmpegEntries());
    final archivePath = '${work.path}\\ffmpeg.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final root = '${work.path}\\tools';
    final workDir = '$root\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    final target = '$workDir\\${spec.version}';
    final calls = <String>[];
    await makeInstaller(calls: calls).install(
      spec: spec,
      archivePath: archivePath,
      targetDir: target,
      workDir: workDir,
    );
    expect(File('$target\\ffmpeg.exe').lengthSync(), 100);
    expect(File('$target\\ffprobe.exe').lengthSync(), 80);
    expect(File('$target\\LICENSE.txt').readAsStringSync(), 'GPL-3.0-or-later');
    expect(calls, hasLength(2));
    expect(calls[0], contains('ffmpeg.exe -version'));
    expect(calls[1], contains('ffprobe.exe -version'));
    final names = Directory(workDir)
        .listSync()
        .map((e) => e.path.split(RegExp(r'[\\/]')).last)
        .toList();
    expect(names, [spec.version]);
  });

  test('多出成员被拒绝且不落地', () async {
    final entries = ffmpegEntries()..['extra.txt'] = 'extra';
    final bytes = buildZipBytes(entries);
    final archivePath = '${work.path}\\extra.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    await expectLater(
      makeInstaller().install(
        spec: spec,
        archivePath: archivePath,
        targetDir: '$workDir\\${spec.version}',
        workDir: workDir,
      ),
      throwsA(
        isA<ComponentInstallException>().having(
          (e) => e.message,
          'message',
          '组件包内容与清单不一致',
        ),
      ),
    );
    expect(Directory('$workDir\\${spec.version}').existsSync(), isFalse);
    expect(Directory(workDir).listSync(), isEmpty);
  });

  test('缺少成员被拒绝', () async {
    final entries = ffmpegEntries()..remove('LICENSE.txt');
    final bytes = buildZipBytes(entries);
    final archivePath = '${work.path}\\missing.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    await expectLater(
      makeInstaller().install(
        spec: spec,
        archivePath: archivePath,
        targetDir: '$workDir\\${spec.version}',
        workDir: workDir,
      ),
      throwsA(isA<ComponentInstallException>()),
    );
  });

  test('路径穿越、绝对路径、盘符路径被拒绝', () async {
    final cases = <String, String>{
      '../evil.exe': '组件包包含非法路径：../evil.exe',
      '/abs.exe': '组件包包含绝对路径：/abs.exe',
      'C:\\evil.exe': '组件包包含非法路径：C:/evil.exe',
      'sub/../../evil.exe': '组件包包含非法路径：sub/../../evil.exe',
    };
    var index = 0;
    for (final entry in cases.entries) {
      final bytes = buildZipBytes({
        entry.key: List<int>.filled(10, 1),
        'ffmpeg.exe': List<int>.filled(10, 1),
        'ffprobe.exe': List<int>.filled(10, 1),
        'LICENSE.txt': 'x',
      });
      final archivePath = '${work.path}\\bad-$index.zip';
      File(archivePath).writeAsBytesSync(bytes);
      final workDir = '${work.path}\\tools-$index\\ffmpeg';
      final spec = testSpec(
        archiveBytes: bytes,
        urls: const ['https://example.test/ffmpeg.zip'],
        installedBytes: 1024,
      );
      await expectLater(
        makeInstaller().install(
          spec: spec,
          archivePath: archivePath,
          targetDir: '$workDir\\${spec.version}',
          workDir: workDir,
        ),
        throwsA(
          isA<ComponentInstallException>().having(
            (e) => e.message,
            'message',
            entry.value,
          ),
        ),
        reason: entry.key,
      );
      expect(File('${work.path}\\evil.exe').existsSync(), isFalse);
      expect(Directory(workDir).listSync(), isEmpty);
      index++;
    }
  });

  test('目录项同样拒绝路径穿越', () async {
    final bytes = buildZipBytes({
      '../': '',
      'ffmpeg.exe': List<int>.filled(10, 1),
    });
    final archivePath = '${work.path}\\dir-evil.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    await expectLater(
      makeInstaller().install(
        spec: spec,
        archivePath: archivePath,
        targetDir: '$workDir\\${spec.version}',
        workDir: workDir,
      ),
      throwsA(
        isA<ComponentInstallException>().having(
          (e) => e.message,
          'message',
          '组件包包含非法路径：..',
        ),
      ),
    );
  });

  test('解压总字节超过 installedBytes 时中止', () async {
    final bytes = buildZipBytes(ffmpegEntries());
    final archivePath = '${work.path}\\big.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 100,
    );
    await expectLater(
      makeInstaller().install(
        spec: spec,
        archivePath: archivePath,
        targetDir: '$workDir\\${spec.version}',
        workDir: workDir,
      ),
      throwsA(
        isA<ComponentInstallException>().having(
          (e) => e.message,
          'message',
          '组件包解压后超出预期大小，已中止安装',
        ),
      ),
    );
    expect(Directory('$workDir\\${spec.version}').existsSync(), isFalse);
    expect(Directory(workDir).listSync(), isEmpty);
  });

  test('旧版本目录存在时替换为新版本并删除旧目录', () async {
    final bytes = buildZipBytes(ffmpegEntries());
    final archivePath = '${work.path}\\ffmpeg.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    final target = '$workDir\\${spec.version}';
    Directory(target).createSync(recursive: true);
    File('$target\\old.txt').writeAsStringSync('old');
    await makeInstaller().install(
      spec: spec,
      archivePath: archivePath,
      targetDir: target,
      workDir: workDir,
    );
    expect(File('$target\\old.txt').existsSync(), isFalse);
    expect(File('$target\\ffmpeg.exe').existsSync(), isTrue);
    final names = Directory(workDir)
        .listSync()
        .map((e) => e.path.split(RegExp(r'[\\/]')).last)
        .toList();
    expect(names, [spec.version]);
  });

  test('冒烟失败：清理临时目录并保留旧版本目录', () async {
    final bytes = buildZipBytes(ffmpegEntries());
    final archivePath = '${work.path}\\ffmpeg.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    final target = '$workDir\\${spec.version}';
    Directory(target).createSync(recursive: true);
    File('$target\\old.txt').writeAsStringSync('old');
    await expectLater(
      makeInstaller(failSmoke: true).install(
        spec: spec,
        archivePath: archivePath,
        targetDir: target,
        workDir: workDir,
      ),
      throwsA(
        isA<ComponentInstallException>().having(
          (e) => e.message,
          'message',
          '组件安装校验未通过',
        ),
      ),
    );
    expect(File('$target\\old.txt').readAsStringSync(), 'old');
    expect(File('$target\\ffmpeg.exe').existsSync(), isFalse);
    final names = Directory(workDir)
        .listSync()
        .map((e) => e.path.split(RegExp(r'[\\/]')).last)
        .toList();
    expect(names, [spec.version]);
  });

  test('sidecar 包：不做精确成员限制、不冒烟、支持嵌套目录', () async {
    final bytes = buildZipBytes({
      'magic-fetch-server.exe': List<int>.filled(120, 9),
      '_internal/python312.dll': List<int>.filled(50, 8),
      '_internal/data/foo.txt': 'bar',
    });
    final archivePath = '${work.path}\\sidecar.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final appDir = '${work.path}\\app';
    final spec = testSpec(
      id: ComponentId.sidecar,
      displayName: 'sidecar 本地服务',
      version: '1.7.0',
      fileName: 'sidecar.zip',
      archiveBytes: bytes,
      urls: const ['https://example.test/sidecar.zip'],
      requiredFiles: const ['magic-fetch-server.exe'],
      exactMembers: null,
      installedBytes: 1024,
      licenseLabel: 'MIT',
    );
    final calls = <String>[];
    await makeInstaller(calls: calls).install(
      spec: spec,
      archivePath: archivePath,
      targetDir: '$appDir\\sidecar',
      workDir: appDir,
    );
    expect(File('$appDir\\sidecar\\magic-fetch-server.exe').lengthSync(), 120);
    expect(
      File('$appDir\\sidecar\\_internal\\python312.dll').lengthSync(),
      50,
    );
    expect(File('$appDir\\sidecar\\_internal\\data\\foo.txt').readAsStringSync(), 'bar');
    expect(calls, isEmpty);
    final names = Directory(appDir)
        .listSync()
        .map((e) => e.path.split(RegExp(r'[\\/]')).last)
        .toList();
    expect(names, ['sidecar']);
  });

  test('sidecar 包缺少必要文件被拒绝', () async {
    final bytes = buildZipBytes({
      '_internal/python312.dll': List<int>.filled(50, 8),
    });
    final archivePath = '${work.path}\\sidecar-bad.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final appDir = '${work.path}\\app';
    final spec = testSpec(
      id: ComponentId.sidecar,
      version: '1.7.0',
      archiveBytes: bytes,
      urls: const ['https://example.test/sidecar.zip'],
      requiredFiles: const ['magic-fetch-server.exe'],
      exactMembers: null,
      installedBytes: 1024,
    );
    await expectLater(
      makeInstaller().install(
        spec: spec,
        archivePath: archivePath,
        targetDir: '$appDir\\sidecar',
        workDir: appDir,
      ),
      throwsA(
        isA<ComponentInstallException>().having(
          (e) => e.message,
          'message',
          '组件包缺少必要文件：magic-fetch-server.exe',
        ),
      ),
    );
    expect(Directory('$appDir\\sidecar').existsSync(), isFalse);
  });

  test('符号链接成员被拒绝', () async {
    final archive = Archive();
    archive.add(ArchiveFile.string('ffmpeg.exe', 'x'));
    archive.add(ArchiveFile.string('ffprobe.exe', 'y'));
    archive.add(ArchiveFile.string('LICENSE.txt', 'g'));
    archive.add(ArchiveFile.symlink('link', 'ffmpeg.exe'));
    final bytes = ZipEncoder().encodeBytes(archive);
    final archivePath = '${work.path}\\link.zip';
    File(archivePath).writeAsBytesSync(bytes);
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: bytes,
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    await expectLater(
      makeInstaller().install(
        spec: spec,
        archivePath: archivePath,
        targetDir: '$workDir\\${spec.version}',
        workDir: workDir,
      ),
      throwsA(
        isA<ComponentInstallException>().having(
          (e) => e.message,
          'message',
          '组件包包含不支持的文件类型',
        ),
      ),
    );
  });

  test('损坏的 zip 报格式无效', () async {
    final archivePath = '${work.path}\\broken.zip';
    File(archivePath).writeAsBytesSync(List<int>.filled(64, 0x41));
    final workDir = '${work.path}\\tools\\ffmpeg';
    final spec = testSpec(
      archiveBytes: const [1, 2, 3],
      urls: const ['https://example.test/ffmpeg.zip'],
      installedBytes: 1024,
    );
    await expectLater(
      makeInstaller().install(
        spec: spec,
        archivePath: archivePath,
        targetDir: '$workDir\\${spec.version}',
        workDir: workDir,
      ),
      throwsA(
        isA<ComponentInstallException>().having(
          (e) => e.message,
          'message',
          startsWith('组件包格式无效'),
        ),
      ),
    );
  });
}
