import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_fetch_app/core/sidecar_manager.dart';

void main() {
  test('splitCommandLine 支持带引号的路径', () {
    expect(
      splitCommandLine('"C:/Program Files/Python/python.exe" -m music_fetch serve'),
      ['C:/Program Files/Python/python.exe', '-m', 'music_fetch', 'serve'],
    );
    expect(
      splitCommandLine('python -m music_fetch serve'),
      ['python', '-m', 'music_fetch', 'serve'],
    );
    expect(splitCommandLine('   '), isEmpty);
  });

  test('找不到内置 sidecar 可执行文件时给出可读错误', () async {
    final devCommand = Platform.environment['MUSIC_FETCH_SIDECAR_CMD'];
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
}
