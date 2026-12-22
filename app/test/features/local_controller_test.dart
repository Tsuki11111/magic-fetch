import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/app_controller.dart';
import 'package:magic_fetch_app/core/local_music_scanner.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

LocalMusicFile _file(String name) => LocalMusicFile(
      path: 'C:/dl/$name',
      name: name,
      extension: name.split('.').last,
      sizeBytes: 1024,
      modifiedAt: DateTime(2026, 12, 20),
    );

void main() {
  test('reload 读取下载目录并扫描音频文件', () async {
    final scanner = FakeLocalMusicScanner(files: [_file('晴天.mp3')]);
    final app = createTestApp(
      (request) async {
        if (request.url.path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      musicScanner: scanner,
    );
    addTearDown(app.dispose);

    await app.local.reload();
    expect(app.local.directory, 'C:/dl');
    expect(app.local.items, hasLength(1));
    expect(app.local.error, isNull);
    expect(scanner.scannedDirectories, ['C:/dl']);
  });

  test('reload 获取设置失败时返回错误信息', () async {
    final app = createTestApp(
      (request) async => jsonResponse(
        {'error': {'code': 'INTERNAL_ERROR', 'message': '服务内部错误'}},
        statusCode: 500,
      ),
      musicScanner: FakeLocalMusicScanner(),
    );
    addTearDown(app.dispose);
    await app.local.reload();
    expect(app.local.error, '服务内部错误');
  });

  test('扫描目录抛文件系统异常时返回错误信息', () async {
    final app = createTestApp(
      (request) async => jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'}),
      musicScanner: FakeLocalMusicScanner(error: const FileSystemException('拒绝访问')),
    );
    addTearDown(app.dispose);
    await app.local.reload();
    expect(app.local.error, contains('读取下载目录失败'));
  });

  test('未就绪时提示服务未就绪', () async {
    final app = AppController(autoStart: false, audioBackend: FakeAudioBackend());
    addTearDown(app.dispose);
    await app.local.reload();
    expect(app.local.error, contains('未就绪'));
  });
}
