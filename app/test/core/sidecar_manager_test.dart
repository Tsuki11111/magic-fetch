import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/sidecar_manager.dart';

void main() {
  test('splitCommandLine 支持带引号的路径', () {
    expect(
      splitCommandLine('"C:/Program Files/Python/python.exe" -m magic_fetch serve'),
      ['C:/Program Files/Python/python.exe', '-m', 'magic_fetch', 'serve'],
    );
    expect(
      splitCommandLine('python -m magic_fetch serve'),
      ['python', '-m', 'magic_fetch', 'serve'],
    );
    expect(splitCommandLine('   '), isEmpty);
  });

  test('找不到内置 sidecar 可执行文件时给出可读错误', () async {
    final devCommand = Platform.environment['MAGIC_FETCH_SIDECAR_CMD'] ??
        Platform.environment['MUSIC_FETCH_SIDECAR_CMD'];
    if (devCommand != null && devCommand.isNotEmpty) {
      return;
    }
    final manager = SidecarManager(
      dataDir: Directory.systemTemp.path,
      readyTimeout: const Duration(milliseconds: 300),
    );
    addTearDown(manager.dispose);
    await manager.start();
    expect(manager.status, SidecarStatus.failed);
    expect(manager.error, contains('未找到内置服务程序'));
  });

  test('migrateLegacyDataDir 在目标不存在时迁移旧数据目录', () {
    final root = Directory.systemTemp.createTempSync('mf_migrate_');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final legacy = Directory('${root.path}${Platform.pathSeparator}music-fetch')
      ..createSync(recursive: true);
    File('${legacy.path}${Platform.pathSeparator}music.db').writeAsStringSync('db-data');
    Directory('${legacy.path}${Platform.pathSeparator}logs').createSync();
    File('${legacy.path}${Platform.pathSeparator}logs${Platform.pathSeparator}a.log')
        .writeAsStringSync('log');

    final target = '${root.path}${Platform.pathSeparator}magic-fetch';
    expect(migrateLegacyDataDir(target, legacy.path), isTrue);
    expect(Directory(legacy.path).existsSync(), isFalse);
    expect(File('$target${Platform.pathSeparator}music.db').readAsStringSync(), 'db-data');
    expect(
      File('$target${Platform.pathSeparator}logs${Platform.pathSeparator}a.log').readAsStringSync(),
      'log',
    );

    // 目标已存在时不覆盖、不动旧目录
    legacy.createSync();
    File('${legacy.path}${Platform.pathSeparator}other').writeAsStringSync('old');
    expect(migrateLegacyDataDir(target, legacy.path), isFalse);
    expect(File('$target${Platform.pathSeparator}music.db').readAsStringSync(), 'db-data');
    expect(Directory(legacy.path).existsSync(), isTrue);
  });

  test('migrateLegacyDataDir 无旧目录时不做任何事', () {
    final root = Directory.systemTemp.createTempSync('mf_migrate_');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final target = '${root.path}${Platform.pathSeparator}magic-fetch';
    final legacy = '${root.path}${Platform.pathSeparator}music-fetch';
    expect(migrateLegacyDataDir(target, legacy), isFalse);
    expect(Directory(target).existsSync(), isFalse);
  });

}
