import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_fetch_app/features/library/library_page.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('空曲库展示引导文案', (tester) async {
    final app = createTestApp((request) async {
      if (request.url.path == '/api/library') {
        return jsonResponse({'items': [], 'total': 0});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.library.reload();

    await tester.pumpWidget(wrapWithProviders(app, const LibraryPage()));
    await tester.pumpAndSettle();
    expect(find.text('曲库还是空的，去「搜索」页搜首歌吧'), findsOneWidget);
    expect(find.text('共 0 首'), findsOneWidget);
  });

  testWidgets('已下载曲目删除本地文件需要二次确认', (tester) async {
    var deleted = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (request.method == 'DELETE' && path == '/api/tracks/1/file') {
        deleted = true;
        return jsonResponse({'removed': true});
      }
      if (path == '/api/library') {
        return jsonResponse({
          'items': deleted
              ? []
              : [
                  trackJson(
                    id: 1,
                    title: '晴天',
                    downloaded: true,
                    downloadStatus: 'done',
                    localPath: 'C:/dl/晴天.mp3',
                  )
                ],
          'total': deleted ? 0 : 1,
        });
      }
      if (path == '/api/downloads') {
        return jsonResponse({'items': []});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.library.reload();

    await tester.pumpWidget(wrapWithProviders(app, const LibraryPage()));
    await tester.pumpAndSettle();
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('已下载'), findsOneWidget);

    await tester.tap(find.byTooltip('删除本地文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('曲目记录会保留'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
    expect(find.text('已删除本地文件'), findsOneWidget);
    expect(find.text('曲库还是空的，去「搜索」页搜首歌吧'), findsOneWidget);
  });

  testWidgets('已下载曲目可在本地目录打开', (tester) async {
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/library') {
          return jsonResponse({
            'items': [
              trackJson(
                id: 1,
                title: '晴天',
                downloaded: true,
                downloadStatus: 'done',
                localPath: 'C:/dl/晴天.mp3',
              )
            ],
            'total': 1,
          });
        }
        if (path == '/api/downloads') return jsonResponse({'items': []});
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);
    await app.library.reload();

    await tester.pumpWidget(wrapWithProviders(app, const LibraryPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('在本地目录打开'));
    await tester.pumpAndSettle();
    expect(opener.revealedFiles, ['C:/dl/晴天.mp3']);
  });

  testWidgets('本地文件不存在时提示无法打开本地目录', (tester) async {
    final opener = FakeFolderOpener(revealResult: false);
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/library') {
          return jsonResponse({
            'items': [
              trackJson(
                id: 1,
                title: '晴天',
                downloaded: true,
                downloadStatus: 'done',
                localPath: 'C:/dl/晴天.mp3',
              )
            ],
            'total': 1,
          });
        }
        if (path == '/api/downloads') return jsonResponse({'items': []});
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);
    await app.library.reload();

    await tester.pumpWidget(wrapWithProviders(app, const LibraryPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('在本地目录打开'));
    await tester.pumpAndSettle();
    expect(find.text('无法打开本地目录，请确认文件仍存在'), findsOneWidget);
  });
}
