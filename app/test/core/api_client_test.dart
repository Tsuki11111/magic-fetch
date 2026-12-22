import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magic_fetch_app/core/api_client.dart';

import '../helpers/test_app.dart';

void main() {
  test('search 携带 token 头、查询参数并解析结果', () async {
    late http.Request captured;
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        captured = request;
        return jsonResponse({
          'items': [trackJson(id: 1)],
          'failures': [
            {'source': 'kugou', 'message': '不可用'}
          ],
        });
      }),
    );
    final result = await client.search('晴天', limit: 5, sources: ['netease', 'qqmusic']);
    expect(captured.headers[ApiClient.tokenHeader], 'tok');
    expect(captured.url.path, '/api/search');
    expect(captured.url.queryParameters['q'], '晴天');
    expect(captured.url.queryParameters['limit'], '5');
    expect(captured.url.queryParameters['sources'], 'netease,qqmusic');
    expect(result.items.single.title, '晴天');
    expect(result.failures.single.source, 'kugou');
    client.close();
  });

  test('错误体映射为 ApiException', () async {
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async => jsonResponse(
            {
              'error': {'code': 'TRACK_NOT_DOWNLOADABLE', 'message': 'VIP/付费内容暂不支持试听与下载'}
            },
            statusCode: 409,
          )),
    );
    await expectLater(
      client.createDownloads([1]),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 409)
            .having((e) => e.code, 'code', 'TRACK_NOT_DOWNLOADABLE')
            .having((e) => e.message, 'message', contains('VIP')),
      ),
    );
    client.close();
  });

  test('网络异常映射为 NETWORK_ERROR', () async {
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        throw http.ClientException('Connection refused');
      }),
    );
    await expectLater(
      client.listSources(),
      throwsA(isA<ApiException>()
          .having((e) => e.code, 'code', 'NETWORK_ERROR')
          .having((e) => e.message, 'message', contains('无法连接本地服务'))),
    );
    client.close();
  });

  test('updateSource 发送 PATCH JSON', () async {
    late http.Request captured;
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        captured = request;
        return jsonResponse({
          'name': 'netease',
          'display_name': '网易云音乐',
          'is_public_licensed': false,
          'enabled': false,
        });
      }),
    );
    final updated = await client.updateSource('netease', false);
    expect(captured.method, 'PATCH');
    expect(captured.url.path, '/api/sources/netease');
    expect(jsonDecode(captured.body), {'enabled': false});
    expect(updated.enabled, isFalse);
    client.close();
  });

  test('library 透传筛选与分页参数', () async {
    late http.Request captured;
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        captured = request;
        return jsonResponse({'items': [], 'total': 0});
      }),
    );
    await client.library(query: '晴天', source: 'kuwo', status: 'downloaded', page: 2, pageSize: 20);
    expect(captured.url.path, '/api/library');
    expect(captured.url.queryParameters['q'], '晴天');
    expect(captured.url.queryParameters['source'], 'kuwo');
    expect(captured.url.queryParameters['status'], 'downloaded');
    expect(captured.url.queryParameters['page'], '2');
    expect(captured.url.queryParameters['page_size'], '20');
    client.close();
  });

  test('updateSettings 发送 PUT JSON', () async {
    late http.Request captured;
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        captured = request;
        return jsonResponse({'download_dir': 'D:/music', 'data_dir': 'C:/data'});
      }),
    );
    final settings = await client.updateSettings('D:/music');
    expect(captured.method, 'PUT');
    expect(captured.url.path, '/api/settings');
    expect(jsonDecode(captured.body), {'download_dir': 'D:/music'});
    expect(settings.downloadDir, 'D:/music');
    client.close();
  });

  test('下载相关接口的路径与请求体', () async {
    final requests = <http.Request>[];
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/api/downloads' && request.method == 'POST') {
          return jsonResponse({'tasks': [downloadJson(id: 9, trackId: 1)]});
        }
        if (request.url.path == '/api/downloads' && request.method == 'GET') {
          return jsonResponse({'items': [downloadJson(id: 9, trackId: 1)]});
        }
        if (request.url.path == '/api/downloads/9/retry') {
          return jsonResponse(downloadJson(id: 9, trackId: 1, status: 'pending'));
        }
        if (request.url.path == '/api/downloads/9/cancel') {
          return jsonResponse(downloadJson(id: 9, trackId: 1, status: 'cancelled'));
        }
        if (request.url.path == '/api/tracks/1/file') {
          return jsonResponse({'removed': true});
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      }),
    );
    final tasks = await client.createDownloads([1, 2]);
    expect(jsonDecode(requests[0].body), {'track_ids': [1, 2]});
    expect(tasks.single.id, 9);

    final active = await client.listDownloads(activeOnly: true);
    expect(requests[1].url.queryParameters['active'], '1');
    expect(active.single.trackId, 1);

    final retried = await client.retryDownload(9);
    expect(requests[2].method, 'POST');
    expect(retried.status, 'pending');

    final cancelled = await client.cancelDownload(9);
    expect(cancelled.status, 'cancelled');

    await client.deleteTrackFile(1);
    expect(requests[4].method, 'DELETE');
    expect(requests[4].url.path, '/api/tracks/1/file');
    client.close();
  });

  test('streamUrl 携带 token 查询参数', () {
    final client = ApiClient(baseUrl: testBaseUrl, token: 'a b', httpClient: MockClient((_) async => jsonResponse({})));
    expect(client.streamUrl(12), '$testBaseUrl/api/stream/12?token=a+b');
    client.close();
  });

  test('视频导出相关接口的路径、请求体与解析', () async {
    final requests = <http.Request>[];
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        requests.add(request);
        final path = request.url.path;
        if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
        if (path == '/api/video/resolve' && request.method == 'POST') {
          return jsonResponse(videoInfoJson());
        }
        if (path == '/api/video/exports' && request.method == 'POST') {
          return jsonResponse(videoExportJson(id: 5, status: 'pending'));
        }
        if (path == '/api/video/exports' && request.method == 'GET') {
          return jsonResponse({
            'items': [videoExportJson(id: 5, status: 'downloading', receivedBytes: 5, totalBytes: 10)]
          });
        }
        if (path == '/api/video/exports/5/retry') {
          return jsonResponse(videoExportJson(id: 5, status: 'pending'));
        }
        if (path == '/api/video/exports/5/cancel') {
          return jsonResponse(videoExportJson(id: 5, status: 'cancelled'));
        }
        if (path == '/api/video/exports/5/file' && request.method == 'DELETE') {
          return jsonResponse({'removed': true});
        }
        if (path == '/api/video/exports/5' && request.method == 'DELETE') {
          return jsonResponse({'removed': true});
        }
        if (path == '/api/video/exports/cleanup' && request.method == 'POST') {
          return jsonResponse({'removed': 2});
        }
        if (path == '/api/video/exports/batch' && request.method == 'POST') {
          return jsonResponse({
            'batch_id': 'b1',
            'items': [
              videoExportJson(id: 11, status: 'pending', format: 'mp4', batchId: 'b1', batchIndex: 1),
              videoExportJson(id: 12, status: 'pending', format: 'mp4', batchId: 'b1', batchIndex: 2),
            ],
          });
        }
        if (path == '/api/video/exports/batch/b1/cancel' && request.method == 'POST') {
          return jsonResponse({
            'items': [
              videoExportJson(id: 11, status: 'cancelled', format: 'mp4', batchId: 'b1', batchIndex: 1),
              videoExportJson(id: 12, status: 'cancelled', format: 'mp4', batchId: 'b1', batchIndex: 2),
            ],
          });
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      }),
    );
    final tools = await client.getVideoTools();
    expect(tools.ready, isTrue);
    expect(requests[0].headers[ApiClient.tokenHeader], 'tok');

    final info = await client.resolveVideo('BV1h7C1z6E3c');
    expect(jsonDecode(requests[1].body), {'url': 'BV1h7C1z6E3c'});
    expect(requests[1].headers[ApiClient.tokenHeader], 'tok');
    expect(info.title, '测试视频');
    expect(info.audioBitrateKbps, 211);

    final created = await client.createVideoExport('BV1h7C1z6E3c');
    expect(jsonDecode(requests[2].body), {'url': 'BV1h7C1z6E3c', 'format': 'm4a'});
    expect(created.id, 5);
    expect(created.isActive, isTrue);

    final active = await client.listVideoExports();
    expect(requests[3].url.queryParameters['active'], '0');
    final activeOnly = await client.listVideoExports(activeOnly: true);
    expect(requests[4].url.queryParameters['active'], '1');
    expect(activeOnly.single.progress, closeTo(0.5, 0.001));

    final retried = await client.retryVideoExport(5);
    expect(requests[5].method, 'POST');
    expect(requests[5].url.path, '/api/video/exports/5/retry');
    expect(retried.status, 'pending');

    final cancelled = await client.cancelVideoExport(5);
    expect(cancelled.status, 'cancelled');

    await client.deleteVideoExportFile(5);
    expect(requests[7].method, 'DELETE');
    expect(requests[7].url.path, '/api/video/exports/5/file');
    expect(active.single.status, 'downloading');

    final mp4 = await client.createVideoExport('BV1h7C1z6E3c', format: 'mp4');
    expect(jsonDecode(requests[8].body), {'url': 'BV1h7C1z6E3c', 'format': 'mp4'});
    expect(mp4.id, 5);

    final batch = await client.createVideoExportBatch('BV1bK411W797');
    expect(requests[9].method, 'POST');
    expect(requests[9].url.path, '/api/video/exports/batch');
    expect(jsonDecode(requests[9].body), {'url': 'BV1bK411W797', 'format': 'mp4'});
    expect(batch.batchId, 'b1');
    expect(batch.items.map((item) => item.batchIndex), [1, 2]);
    expect(batch.items.every((item) => item.isMp4 && item.inBatch), isTrue);

    final cancelledBatch = await client.cancelVideoExportBatch('b1');
    expect(requests[10].method, 'POST');
    expect(requests[10].url.path, '/api/video/exports/batch/b1/cancel');
    expect(cancelledBatch.map((item) => item.status), ['cancelled', 'cancelled']);

    await client.deleteVideoExport(5);
    expect(requests[11].method, 'DELETE');
    expect(requests[11].url.path, '/api/video/exports/5');
    expect(requests[11].url.queryParameters['delete_file'], '0');

    await client.deleteVideoExport(5, deleteFile: true);
    expect(requests[12].method, 'DELETE');
    expect(requests[12].url.path, '/api/video/exports/5');
    expect(requests[12].url.queryParameters['delete_file'], '1');

    final removedCount = await client.clearFinishedVideoExports();
    expect(requests[13].method, 'POST');
    expect(requests[13].url.path, '/api/video/exports/cleanup');
    expect(removedCount, 2);
    client.close();
  });

  test('视频解析不可用时错误体映射为 ApiException', () async {
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async => jsonResponse(
            {
              'error': {'code': 'VIDEO_UNAVAILABLE', 'message': '该视频需要登录或付费（会员/充电专属），暂不支持'}
            },
            statusCode: 422,
          )),
    );
    await expectLater(
      client.resolveVideo('BV1xx411c7mD'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 422)
            .having((e) => e.code, 'code', 'VIDEO_UNAVAILABLE')
            .having((e) => e.message, 'message', contains('会员/充电专属')),
      ),
    );
    client.close();
  });

  test('清空搜索会话与清空历史接口的路径、方法与解析', () async {
    final requests = <http.Request>[];
    final client = ApiClient(
      baseUrl: testBaseUrl,
      token: 'tok',
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/api/search/session') {
          return jsonResponse({'removed': 2});
        }
        if (request.url.path == '/api/library/history') {
          return jsonResponse({'cleared': 3, 'removed_tracks': 2});
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      }),
    );
    final removed = await client.clearSearchSession();
    expect(removed, 2);
    expect(requests[0].method, 'DELETE');
    expect(requests[0].url.path, '/api/search/session');
    expect(requests[0].headers[ApiClient.tokenHeader], 'tok');

    final history = await client.clearHistory();
    expect(history.cleared, 3);
    expect(history.removedTracks, 2);
    expect(requests[1].method, 'DELETE');
    expect(requests[1].url.path, '/api/library/history');
    client.close();
  });

}
