import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:music_fetch_app/core/app_controller.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  test('reload 透传本地搜索与筛选参数', () async {
    final requests = <http.Request>[];
    final app = createTestApp((request) async {
      requests.add(request);
      return jsonResponse({
        'items': [trackJson(id: 1, title: '晴天', downloaded: true, localPath: 'C:/dl/晴天.mp3')],
        'total': 1,
      });
    });
    addTearDown(app.dispose);

    await app.library.setQuery('晴天');
    await app.library.setSourceFilter('netease');
    await app.library.setStatusFilter('downloaded');

    final last = requests.last.url.queryParameters;
    expect(last['q'], '晴天');
    expect(last['source'], 'netease');
    expect(last['status'], 'downloaded');
    expect(last['page'], '1');
    expect(last['page_size'], '50');
    expect(app.library.items, hasLength(1));
    expect(app.library.total, 1);
    expect(app.library.hasMore, isFalse);
  });

  test('loadMore 追加下一页并去重', () async {
    final app = createTestApp((request) async {
      final page = request.url.queryParameters['page'];
      if (page == '1') {
        return jsonResponse({
          'items': [trackJson(id: 1), trackJson(id: 2)],
          'total': 3,
        });
      }
      return jsonResponse({
        'items': [trackJson(id: 2), trackJson(id: 3)],
        'total': 3,
      });
    });
    addTearDown(app.dispose);

    await app.library.reload();
    expect(app.library.hasMore, isTrue);
    await app.library.loadMore();
    expect(app.library.items.map((item) => item.id), [1, 2, 3]);
    expect(app.library.hasMore, isFalse);
  });

  test('deleteLocalFile 成功调用 DELETE、刷新历史并同步下载状态', () async {
    var deleted = false;
    final requests = <http.Request>[];
    final app = createTestApp((request) async {
      requests.add(request);
      final path = request.url.path;
      if (request.method == 'DELETE' && path == '/api/tracks/1/file') {
        deleted = true;
        return jsonResponse({'removed': true});
      }
      if (path == '/api/library') {
        return jsonResponse({
          'items': deleted
              ? []
              : [trackJson(id: 1, downloaded: true, localPath: 'C:/dl/晴天.mp3', downloadStatus: 'done')],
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
    await app.search.search('晴天'); // 无结果也可以
    final error = await app.library.deleteLocalFile(1);
    expect(error, isNull);
    expect(deleted, isTrue);
    expect(app.library.items, isEmpty);
    expect(requests.any((r) => r.method == 'DELETE' && r.url.path == '/api/tracks/1/file'), isTrue);
  });

  test('deleteLocalFile 失败返回服务端错误信息', () async {
    final app = createTestApp((request) async {
      if (request.method == 'DELETE') {
        return jsonResponse(
          {
            'error': {'code': 'FILE_NOT_FOUND', 'message': '本地文件不存在'}
          },
          statusCode: 404,
        );
      }
      return jsonResponse({'items': [], 'total': 0});
    });
    addTearDown(app.dispose);
    final error = await app.library.deleteLocalFile(1);
    expect(error, '本地文件不存在');
  });

  test('未就绪时删除提示', () async {
    final app = AppController(autoStart: false, audioBackend: FakeAudioBackend());
    addTearDown(app.dispose);
    expect(await app.library.deleteLocalFile(1), contains('未就绪'));
  });

  test('clearHistory 调用 DELETE 并重置筛选、列表与加载状态', () async {
    var cleared = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/library/history' && request.method == 'DELETE') {
        cleared = true;
        return jsonResponse({'cleared': 2, 'removed_tracks': 1});
      }
      if (path == '/api/library') {
        return jsonResponse({
          'items': cleared ? [] : [trackJson(id: 1, title: '晴天')],
          'total': cleared ? 0 : 1,
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.library.setQuery('晴天');
    await app.library.setSourceFilter('netease');
    await app.library.setStatusFilter('downloaded');
    expect(app.library.items, hasLength(1));

    final result = await app.library.clearHistory();
    expect(cleared, isTrue);
    expect(result, isNotNull);
    expect(result!.cleared, 2);
    expect(result.removedTracks, 1);
    expect(app.library.items, isEmpty);
    expect(app.library.total, 0);
    expect(app.library.query, '');
    expect(app.library.sourceFilter, isNull);
    expect(app.library.statusFilter, 'all');
    expect(app.library.error, isNull);
  });

  test('clearHistory 失败设置错误并返回 null', () async {
    final app = createTestApp((request) async => jsonResponse(
          {'error': {'code': 'INTERNAL_ERROR', 'message': '清空失败'}},
          statusCode: 500,
        ));
    addTearDown(app.dispose);
    final result = await app.library.clearHistory();
    expect(result, isNull);
    expect(app.library.error, '清空失败');
  });

}
