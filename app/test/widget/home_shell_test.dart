import 'dart:io';

import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/app.dart';
import 'package:magic_fetch_app/core/api_client.dart';
import 'package:magic_fetch_app/core/app_controller.dart';
import 'package:provider/provider.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('就绪后展示导航栏、五个页面与底部播放条', (tester) async {
    var sessionClears = 0;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/search/session' && request.method == 'DELETE') {
        sessionClears += 1;
        return jsonResponse({'removed': 0});
      }
      if (path == '/api/sources') {
        return jsonResponse([
          {
            'name': 'netease',
            'display_name': '网易云音乐',
            'is_public_licensed': false,
            'enabled': true,
          },
          {
            'name': 'audius',
            'display_name': 'Audius',
            'is_public_licensed': true,
            'enabled': true,
          },
        ]);
      }
      if (path == '/api/library') return jsonResponse({'items': [], 'total': 0});
      if (path == '/api/downloads') return jsonResponse({'items': []});
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (path == '/api/video/exports') return jsonResponse({'items': []});
      if (path == '/api/settings') {
        return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    }, musicScanner: FakeLocalMusicScanner());
    addTearDown(app.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppController>.value(
        value: app,
        child: const MagicFetchApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AppSidebar), findsOneWidget);
    expect(find.text('magic·fetch'), findsOneWidget);
    expect(find.text('本地服务已连接'), findsOneWidget);
    expect(find.text('v1.6'), findsOneWidget);
    expect(find.text('搜索'), findsWidgets);
    expect(find.text('历史'), findsWidgets);
    expect(find.text('本地'), findsWidgets);
    expect(find.text('视频'), findsWidgets);
    expect(find.text('设置'), findsWidgets);
    expect(find.textContaining('未在播放'), findsOneWidget);
    // 搜索页来源筛选已加载
    expect(find.widgetWithText(FilterChip, '网易云音乐'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, 'Audius'), findsOneWidget);

    await tester.tap(find.text('历史').first);
    await tester.pumpAndSettle();
    expect(find.text('还没有历史记录，去「搜索」页搜首歌吧'), findsOneWidget);
    // 离开搜索页时通知服务端丢弃本轮未持久化的待定搜索结果
    expect(sessionClears, 1);

    await tester.tap(find.text('本地').first);
    await tester.pumpAndSettle();
    expect(find.text('本地音乐'), findsOneWidget);
    expect(find.text('下载目录里还没有音乐文件'), findsOneWidget);

    await tester.tap(find.text('视频').first);
    await tester.pumpAndSettle();
    expect(find.text('还没有导出记录，粘贴一个 B 站视频链接或合集链接开始导出吧'), findsOneWidget);
    expect(find.text('粘贴 B 站视频链接、BV 号、b23.tv 短链或合集链接'), findsOneWidget);

    await tester.tap(find.text('设置').first);
    await tester.pumpAndSettle();
    expect(find.text('下载目录'), findsOneWidget);
    expect(find.text('C:/dl'), findsOneWidget);
    expect(find.widgetWithText(SwitchListTile, '网易云音乐'), findsOneWidget);
  });

  testWidgets('本地服务启动中直接进入主界面，就绪后自动加载数据', (tester) async {
    final app = AppController(
      autoStart: false,
      audioBackend: FakeAudioBackend(),
      musicScanner: FakeLocalMusicScanner(),
    );
    addTearDown(app.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppController>.value(
        value: app,
        child: const MagicFetchApp(),
      ),
    );
    await tester.pump();

    // 启动期不再整屏转圈：侧栏、搜索页立即可见可输入
    expect(find.byType(AppSidebar), findsOneWidget);
    expect(find.text('本地服务启动中…'), findsOneWidget);
    expect(find.text('搜索音乐'), findsOneWidget);
    expect(find.text('正在启动本地服务…'), findsNothing);

    app.attachClientForTest(ApiClient(
      baseUrl: testBaseUrl,
      token: testToken,
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/sources') {
          return jsonResponse([
            {
              'name': 'netease',
              'display_name': '网易云音乐',
              'is_public_licensed': false,
              'enabled': true,
            },
          ]);
        }
        if (path == '/api/library') return jsonResponse({'items': [], 'total': 0});
        if (path == '/api/downloads') return jsonResponse({'items': []});
        if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
        if (path == '/api/video/exports') return jsonResponse({'items': []});
        if (path == '/api/settings') {
          return jsonResponse({'download_dir': 'C:/dl', 'data_dir': 'C:/data'});
        }
        return jsonResponse(
          {'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}},
          statusCode: 404,
        );
      }),
    ));
    await tester.pumpAndSettle();

    expect(find.text('本地服务已连接'), findsOneWidget);
    expect(find.text('本地服务启动中…'), findsNothing);
    expect(find.widgetWithText(FilterChip, '网易云音乐'), findsOneWidget);

    // 设置页在启动期曾加载失败，就绪后自动重新加载
    await tester.tap(find.text('设置').first);
    await tester.pumpAndSettle();
    expect(find.text('C:/dl'), findsOneWidget);
  });

  testWidgets('服务启动失败时展示错误与重试按钮', (tester) async {
    final devCommand = Platform.environment['MAGIC_FETCH_SIDECAR_CMD'] ??
        Platform.environment['MUSIC_FETCH_SIDECAR_CMD'];
    if (devCommand != null && devCommand.isNotEmpty) {
      return;
    }
    final app = AppController(audioBackend: FakeAudioBackend(), autoStart: true);
    addTearDown(app.dispose);
    await tester.runAsync(() async {
      await app.start();
    });
    expect(app.status, AppStatus.failed);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppController>.value(
        value: app,
        child: const MagicFetchApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('本地服务启动失败'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重试'), findsOneWidget);
  });
}
