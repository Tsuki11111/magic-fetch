import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_fetch_app/features/settings/settings_page.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('下载目录可打开本地目录', (tester) async {
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        if (path == '/api/sources') return jsonResponse([]);
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('C:/dl'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '打开本地目录'), findsNWidgets(2));

    // 第一行是下载目录的「打开本地目录」
    await tester.tap(find.widgetWithText(OutlinedButton, '打开本地目录').first);
    await tester.pumpAndSettle();
    expect(opener.openedDirectories, ['C:/dl']);
  });

  testWidgets('数据目录可打开本地目录', (tester) async {
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        if (path == '/api/sources') return jsonResponse([]);
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('C:/data'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '打开本地目录').last);
    await tester.pumpAndSettle();
    expect(opener.openedDirectories, ['C:/data']);
  });

  testWidgets('数据目录不存在时提示无法打开', (tester) async {
    final opener = FakeFolderOpener(openResult: false);
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        if (path == '/api/sources') return jsonResponse([]);
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SettingsPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, '打开本地目录').last);
    await tester.pumpAndSettle();
    expect(find.text('无法打开数据目录，请检查目录是否存在'), findsOneWidget);
  });

  testWidgets('下载目录不存在时提示无法打开', (tester) async {
    final opener = FakeFolderOpener(openResult: false);
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        if (path == '/api/sources') return jsonResponse([]);
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(wrapWithProviders(app, const SettingsPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, '打开本地目录').first);
    await tester.pumpAndSettle();
    expect(find.text('无法打开本地目录，请检查下载目录是否存在'), findsOneWidget);
  });
}
