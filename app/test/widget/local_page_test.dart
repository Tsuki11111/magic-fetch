import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_fetch_app/core/local_music_scanner.dart';
import 'package:music_fetch_app/features/local/local_page.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('展示下载目录中的音乐并可播放与定位文件', (tester) async {
    final backend = FakeAudioBackend();
    final opener = FakeFolderOpener();
    final scanner = FakeLocalMusicScanner(files: [
      LocalMusicFile(
        path: 'C:/dl/周杰伦 - 晴天 [网易云音乐].mp3',
        name: '周杰伦 - 晴天 [网易云音乐].mp3',
        extension: 'mp3',
        sizeBytes: 4096,
        modifiedAt: DateTime(2026, 12, 20, 10, 30),
      ),
      LocalMusicFile(
        path: 'C:/dl/UP主 - 视频 [B站].m4a',
        name: 'UP主 - 视频 [B站].m4a',
        extension: 'm4a',
        sizeBytes: 2048,
        modifiedAt: DateTime(2026, 12, 19, 8, 5),
      ),
    ]);
    final app = createTestApp(
      (request) async {
        if (request.url.path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      backend: backend,
      folderOpener: opener,
      musicScanner: scanner,
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const LocalPage()));
    await tester.pumpAndSettle();

    expect(find.text('本地音乐'), findsOneWidget);
    expect(find.text('下载目录：C:/dl'), findsOneWidget);
    expect(find.text('共 2 首'), findsOneWidget);
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('视频'), findsOneWidget);
    expect(find.textContaining('周杰伦'), findsOneWidget);

    await tester.tap(find.byTooltip('播放').first);
    await tester.pumpAndSettle();
    expect(backend.playedFiles, ['C:/dl/周杰伦 - 晴天 [网易云音乐].mp3']);
    expect(app.player.current?.title, '晴天');

    await tester.tap(find.byTooltip('在本地目录打开').first);
    await tester.pumpAndSettle();
    expect(opener.revealedFiles, ['C:/dl/周杰伦 - 晴天 [网易云音乐].mp3']);
  });

  testWidgets('空下载目录展示引导并可打开本地目录', (tester) async {
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async {
        if (request.url.path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
      musicScanner: FakeLocalMusicScanner(),
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const LocalPage()));
    await tester.pumpAndSettle();

    expect(find.text('共 0 首'), findsOneWidget);
    expect(find.text('下载目录里还没有音乐文件'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '打开本地目录'));
    await tester.pumpAndSettle();
    expect(opener.openedDirectories, ['C:/dl']);
  });

  testWidgets('播放状态变化更新行按钮，纯进度事件不重建列表页', (tester) async {
    final backend = FakeAudioBackend();
    final app = createTestApp(
      (request) async {
        if (request.url.path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      backend: backend,
      musicScanner: FakeLocalMusicScanner(files: [
        LocalMusicFile(
          path: 'C:/dl/周杰伦 - 晴天 [网易云音乐].mp3',
          name: '周杰伦 - 晴天 [网易云音乐].mp3',
          extension: 'mp3',
          sizeBytes: 4096,
          modifiedAt: DateTime(2026, 12, 20, 10, 30),
        ),
      ]),
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const LocalPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    expect(backend.playedFiles, ['C:/dl/周杰伦 - 晴天 [网易云音乐].mp3']);

    backend.emitPlaying(true);
    await tester.pumpAndSettle();
    expect(find.byTooltip('暂停'), findsOneWidget);

    // 只有进度变化时页面不依赖该值：列表行不应重建
    final rowBefore = tester.widget(find.byTooltip('暂停'));
    backend.emitPosition(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump();
    expect(identical(tester.widget(find.byTooltip('暂停')), rowBefore), isTrue);
    expect(find.byTooltip('暂停'), findsOneWidget);

    backend.emitPlaying(false);
    await tester.pumpAndSettle();
    expect(find.byTooltip('播放'), findsOneWidget);
  });
}
