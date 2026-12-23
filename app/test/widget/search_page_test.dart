import 'dart:convert';

import 'package:material_ui/material_ui.dart' hide SearchController;
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/features/search/search_page.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('搜索展示结果与不可用原因，勾选下载并轮询到完成', (tester) async {
    var completed = false;
    List<int>? postedTrackIds;
    final opener = FakeFolderOpener();
    final app = createTestApp(folderOpener: opener, (request) async {
      final path = request.url.path;
      if (path == '/api/search') {
        return jsonResponse({
          'items': [
            trackJson(id: 1, title: '晴天', playable: true, downloadable: true),
            trackJson(
              id: 2,
              title: 'VIP 曲目',
              playable: false,
              downloadable: false,
              unavailableReason: 'VIP/付费内容暂不支持试听与下载',
            ),
          ],
          'failures': [
            {'source': 'kugou', 'message': '酷狗不可用'}
          ],
        });
      }
      if (path == '/api/downloads' && request.method == 'POST') {
        postedTrackIds = (jsonDecode(request.body)['track_ids'] as List).cast<int>();
        return jsonResponse({
          'tasks': [
            downloadJson(id: 5, trackId: 1, status: 'downloading', receivedBytes: 0, totalBytes: 1000)
          ],
        });
      }
      if (path == '/api/downloads' && request.method == 'GET') {
        final active = request.url.queryParameters['active'] == '1';
        return jsonResponse({
          'items': [
            downloadJson(
              id: 5,
              trackId: 1,
              status: completed ? 'done' : 'downloading',
              receivedBytes: completed ? 1000 : 500,
              totalBytes: 1000,
              filePath: completed ? 'C:/dl/晴天.mp3' : null,
            )
          ].where((item) => !active || !completed).toList(),
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SearchPage()));
    expect(find.text('输入关键词开始搜索'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '周杰伦');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('VIP 曲目'), findsNothing);
    expect(find.text('VIP/付费内容暂不支持试听与下载'), findsNothing);
    expect(find.textContaining('酷狗不可用'), findsOneWidget);

    // v1.6：默认不显示复选框，每行最右为「下载」按钮
    expect(find.byType(Checkbox), findsNothing);
    expect(find.widgetWithText(FilledButton, '下载'), findsOneWidget);

    // 进入多选模式后才出现复选框与选中条
    await tester.tap(find.widgetWithText(TextButton, '多选'));
    await tester.pump();
    final checkboxes = tester.widgetList<Checkbox>(find.byType(Checkbox)).toList();
    expect(checkboxes, hasLength(1));
    expect(checkboxes[0].onChanged, isNotNull);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    expect(find.text('已选 1 首'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '下载所选'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(postedTrackIds, [1]);
    expect(find.text('已加入下载队列'), findsOneWidget);
    // 批量入队成功后自动退出多选模式
    expect(find.byType(Checkbox), findsNothing);
    expect(find.widgetWithText(TextButton, '多选'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 40));
    expect(find.textContaining('下载中'), findsWidgets);
    expect(find.byTooltip('在本地目录打开'), findsNothing);

    completed = true;
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('已下载'), findsOneWidget);

    // 下载完成后「已下载」旁出现在本地目录打开按钮
    final openButton = find.byTooltip('在本地目录打开');
    expect(openButton, findsOneWidget);
    await tester.tap(openButton);
    await tester.pump();
    expect(opener.revealedFiles, ['C:/dl/晴天.mp3']);
  });

  testWidgets('默认模式单曲下载按钮可直接入队', (tester) async {
    var completed = false;
    List<int>? postedTrackIds;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/search') {
        return jsonResponse({
          'items': [
            trackJson(id: 1, title: '晴天', downloadable: true),
            trackJson(id: 2, title: '稻香', downloadable: true),
          ],
          'failures': [],
        });
      }
      if (path == '/api/downloads' && request.method == 'POST') {
        postedTrackIds = (jsonDecode(request.body)['track_ids'] as List).cast<int>();
        return jsonResponse({
          'tasks': [
            downloadJson(id: 7, trackId: 2, status: 'downloading', receivedBytes: 0, totalBytes: 1000)
          ],
        });
      }
      if (path == '/api/downloads' && request.method == 'GET') {
        final active = request.url.queryParameters['active'] == '1';
        return jsonResponse({
          'items': [
            downloadJson(
              id: 7,
              trackId: 2,
              status: completed ? 'done' : 'downloading',
              receivedBytes: completed ? 1000 : 500,
              totalBytes: 1000,
              filePath: completed ? 'C:/dl/稻香.mp3' : null,
            )
          ].where((item) => !active || !completed).toList(),
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SearchPage()));
    await tester.enterText(find.byType(TextField), '周杰伦');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    final downloadButtons = find.widgetWithText(FilledButton, '下载');
    expect(downloadButtons, findsNWidgets(2));
    await tester.tap(downloadButtons.at(1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(postedTrackIds, [2]);
    expect(find.text('已加入下载队列'), findsOneWidget);

    completed = true;
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('已下载'), findsOneWidget);
  });

  testWidgets('多选可手动完成退出，新搜索会退出多选并清空勾选', (tester) async {
    final app = createTestApp((request) async {
      if (request.url.path == '/api/search') {
        return jsonResponse({
          'items': [trackJson(id: 1, title: '晴天', downloadable: true)],
          'failures': [],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SearchPage()));
    await tester.enterText(find.byType(TextField), '周杰伦');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, '多选'));
    await tester.pump();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    expect(find.text('已选 1 首'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '完成'));
    await tester.pump();
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('已选 1 首'), findsNothing);

    await tester.tap(find.widgetWithText(TextButton, '多选'));
    await tester.pump();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    expect(find.text('已选 1 首'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '稻香');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('已选 1 首'), findsNothing);
    expect(find.widgetWithText(TextButton, '多选'), findsOneWidget);
  });

  testWidgets('搜索结果中已下载曲目可打开本地目录，失败时给出提示', (tester) async {
    final opener = FakeFolderOpener(revealResult: false);
    final app = createTestApp(folderOpener: opener, (request) async {
      if (request.url.path == '/api/search') {
        return jsonResponse({
          'items': [
            trackJson(
              id: 3,
              title: '稻香',
              downloaded: true,
              downloadStatus: 'done',
              localPath: 'C:/dl/稻香.mp3',
            ),
          ],
          'failures': [],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SearchPage()));
    await tester.enterText(find.byType(TextField), '周杰伦');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    expect(find.text('已下载'), findsOneWidget);
    final openButton = find.byTooltip('在本地目录打开');
    expect(openButton, findsOneWidget);
    await tester.tap(openButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(opener.revealedFiles, ['C:/dl/稻香.mp3']);
    expect(find.text('无法打开本地目录，请确认文件仍存在'), findsOneWidget);
  });

  testWidgets('搜索无结果时展示空态', (tester) async {
    final app = createTestApp((request) async {
      if (request.url.path == '/api/search') {
        return jsonResponse({'items': [], 'failures': []});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SearchPage()));
    await tester.enterText(find.byType(TextField), '不存在的歌');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('未找到相关曲目，换个关键词或音源试试'), findsOneWidget);
  });

  testWidgets('搜索只返回不可下载曲目时隐藏并提示未找到可下载曲目', (tester) async {
    final app = createTestApp((request) async {
      if (request.url.path == '/api/search') {
        return jsonResponse({
          'items': [
            trackJson(
              id: 2,
              title: 'VIP 曲目',
              playable: false,
              downloadable: false,
              unavailableReason: 'VIP/付费内容暂不支持试听与下载',
            ),
          ],
          'failures': [],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SearchPage()));
    await tester.enterText(find.byType(TextField), 'VIP');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('VIP 曲目'), findsNothing);
    expect(find.text('未找到可下载的曲目，换个关键词或音源试试'), findsOneWidget);
  });
}
