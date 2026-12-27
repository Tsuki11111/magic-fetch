import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magic_fetch_app/core/api_client.dart';
import 'package:magic_fetch_app/core/app_controller.dart';
import 'package:magic_fetch_app/core/models.dart';
import 'package:magic_fetch_app/features/search/search_controller.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  test('search 成功更新结果并透传来源筛选', () async {
    final requests = <http.Request>[];
    final app = createTestApp((request) async {
      requests.add(request);
      return jsonResponse({
        'items': [
          trackJson(id: 1, title: '晴天'),
          trackJson(
            id: 2,
            source: 'qqmusic',
            title: 'VIP 曲目',
            playable: false,
            downloadable: false,
            unavailableReason: 'VIP/付费内容暂不支持试听与下载',
          ),
        ],
        'failures': [],
      });
    });
    addTearDown(app.dispose);

    app.search.toggleSource('netease');
    await app.search.search(' 晴天 ');

    expect(requests.single.url.queryParameters['q'], '晴天');
    expect(requests.single.url.queryParameters['sources'], 'netease');
    expect(app.search.items, hasLength(2));
    expect(app.search.loading, isFalse);
    expect(app.search.hasSearched, isTrue);
    expect(app.search.keyword, '晴天');
    expect(app.search.failures, isEmpty);
  });

  test('search 失败时记录错误并清空旧结果', () async {
    final app = createTestApp((request) async => jsonResponse(
          {
            'error': {'code': 'INTERNAL_ERROR', 'message': '服务内部错误'}
          },
          statusCode: 500,
        ));
    addTearDown(app.dispose);

    await app.search.search('晴天');
    expect(app.search.error, '服务内部错误');
    expect(app.search.items, isEmpty);
    expect(app.search.loading, isFalse);
    expect(app.search.hasSearched, isTrue);
  });

  test('服务未就绪时搜索等待超时后给出提示', () async {
    final app = AppController(
      autoStart: false,
      audioBackend: FakeAudioBackend(),
      searchClientWaitTimeout: const Duration(milliseconds: 10),
    );
    addTearDown(app.dispose);
    await app.search.search('晴天');
    expect(app.search.error, contains('未就绪'));
    expect(app.search.loading, isFalse);
  });

  test('启动期搜索会等待本地服务就绪后再执行', () async {
    final app = AppController(autoStart: false, audioBackend: FakeAudioBackend());
    addTearDown(app.dispose);

    final pending = app.search.search('晴天');
    expect(app.search.loading, isTrue);
    expect(app.search.error, isNull);

    app.attachClientForTest(
      ApiClient(
        baseUrl: testBaseUrl,
        token: testToken,
        httpClient: MockClient((request) async => jsonResponse({
              'items': [trackJson(id: 1, title: '晴天')],
              'failures': [],
            })),
      ),
    );
    await pending;
    expect(app.search.error, isNull);
    expect(app.search.loading, isFalse);
    expect(app.search.items.single.title, '晴天');
  });

  test('applyLatestDownloads 更新结果行的下载状态', () async {
    final app = createTestApp((request) async => jsonResponse({
          'items': [trackJson(id: 1), trackJson(id: 2)],
          'failures': [],
        }));
    addTearDown(app.dispose);
    await app.search.search('晴天');

    app.search.applyLatestDownloads({
      1: DownloadDto.fromJson(
        downloadJson(id: 10, trackId: 1, status: 'done', filePath: 'C:/dl/晴天.mp3'),
      ),
      2: DownloadDto.fromJson(
        downloadJson(id: 11, trackId: 2, status: 'failed', error: '网络中断'),
      ),
    });

    final first = app.search.items.firstWhere((item) => item.id == 1);
    final second = app.search.items.firstWhere((item) => item.id == 2);
    expect(first.downloaded, isTrue);
    expect(first.downloadStatus, 'done');
    expect(second.downloaded, isFalse);
    expect(second.downloadStatus, 'failed');

    app.search.applyLatestDownloads({});
    expect(app.search.items.firstWhere((item) => item.id == 1).downloaded, isFalse);
    expect(app.search.items.firstWhere((item) => item.id == 1).downloadStatus, isNull);
  });

  test('toggleSource 去重与清空', () {
    final app = AppController(autoStart: false, audioBackend: FakeAudioBackend());
    addTearDown(app.dispose);
    final SearchController search = app.search;
    expect(search.hasSourceFilter, isFalse);
    search.toggleSource('netease');
    search.toggleSource('kuwo');
    expect(search.selectedSources, {'netease', 'kuwo'});
    search.toggleSource('netease');
    expect(search.selectedSources, {'kuwo'});
    search.clearSourceFilter();
    expect(search.hasSourceFilter, isFalse);
  });

  test('endSession 调用清空会话接口，失败静默', () async {
    final requests = <http.Request>[];
    final app = createTestApp((request) async {
      requests.add(request);
      if (request.url.path == '/api/search/session') {
        return jsonResponse({'removed': 1});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.search.endSession();
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '/api/search/session');

    final failing = createTestApp((request) async => jsonResponse(
          {'error': {'code': 'UNAUTHORIZED', 'message': '缺少或错误的访问 token'}},
          statusCode: 401,
        ));
    addTearDown(failing.dispose);
    await failing.search.endSession();
  });

}
