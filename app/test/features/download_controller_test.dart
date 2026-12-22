import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/models.dart';

import '../helpers/test_app.dart';

void main() {
  test('enqueue 后轮询到完成并触发 onSettled', () async {
    var completed = false;
    List<int>? requestedTrackIds;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (request.method == 'POST' && path == '/api/downloads') {
        requestedTrackIds = (jsonDecode(request.body)['track_ids'] as List).cast<int>();
        return jsonResponse({
          'tasks': [downloadJson(id: 7, trackId: 1, status: 'downloading', receivedBytes: 10, totalBytes: 100)],
        });
      }
      if (request.method == 'GET' && path == '/api/downloads') {
        if (request.url.queryParameters['active'] == '1') {
          return jsonResponse({
            'items': completed
                ? []
                : [downloadJson(id: 7, trackId: 1, status: 'downloading', receivedBytes: 50, totalBytes: 100)],
          });
        }
        return jsonResponse({
          'items': [
            downloadJson(
              id: 7,
              trackId: 1,
              status: completed ? 'done' : 'downloading',
              receivedBytes: completed ? 100 : 50,
              totalBytes: 100,
              filePath: completed ? 'C:/dl/晴天.mp3' : null,
            )
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    final settled = <Map<int, DownloadDto>>[];
    app.downloads.onSettled = settled.add;

    final ok = await app.downloads.enqueue([1]);
    expect(ok, isTrue);
    expect(requestedTrackIds, [1]);
    expect(app.downloads.hasActive, isTrue);
    expect(app.downloads.activeTaskForTrack(1)?.status, 'downloading');
    expect(app.downloads.activeTaskForTrack(1)?.progress, closeTo(0.1, 0.001));

    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(app.downloads.activeTaskForTrack(1)?.receivedBytes, 50);

    completed = true;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(app.downloads.hasActive, isFalse);
    expect(app.downloads.activeTaskForTrack(1), isNull);
    expect(app.downloads.taskForTrack(1)?.status, 'done');
    expect(app.downloads.taskForTrack(1)?.filePath, 'C:/dl/晴天.mp3');
    expect(settled.last[1]?.status, 'done');
  });

  test('enqueue 失败设置 error 并返回 false', () async {
    final app = createTestApp((request) async => jsonResponse(
          {
            'error': {'code': 'TRACK_NOT_DOWNLOADABLE', 'message': 'VIP/付费内容暂不支持试听与下载'}
          },
          statusCode: 409,
        ));
    addTearDown(app.dispose);
    final ok = await app.downloads.enqueue([1]);
    expect(ok, isFalse);
    expect(app.downloads.error, contains('VIP'));
    expect(app.downloads.hasActive, isFalse);
  });

  test('cancel 与 retry 更新任务状态', () async {
    var status = 'downloading';
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/downloads' && request.method == 'POST') {
        return jsonResponse({'tasks': [downloadJson(id: 7, trackId: 1, status: 'downloading')]});
      }
      if (path == '/api/downloads/7/cancel') {
        status = 'cancelled';
        return jsonResponse(downloadJson(id: 7, trackId: 1, status: 'cancelled'));
      }
      if (path == '/api/downloads/7/retry') {
        status = 'pending';
        return jsonResponse(downloadJson(id: 7, trackId: 1, status: 'pending'));
      }
      if (path == '/api/downloads') {
        final active = request.url.queryParameters['active'] == '1';
        final items = active && status == 'pending'
            ? [downloadJson(id: 7, trackId: 1, status: 'pending')]
            : [
                downloadJson(
                  id: 7,
                  trackId: 1,
                  status: status,
                  filePath: status == 'done' ? 'C:/dl/晴天.mp3' : null,
                )
              ];
        return jsonResponse({'items': items});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    final client = app.client!;
    // 先制造一个“活跃任务”
    final created = await client.createDownloads([1]);
    expect(created, isNotEmpty);
    // 直接经控制器走 refresh 同步
    await app.downloads.refreshFromServer();
    expect(app.downloads.taskForTrack(1)?.status, 'downloading');

    final cancelled = await app.downloads.cancel(7);
    expect(cancelled, isTrue);
    expect(app.downloads.taskForTrack(1)?.status, 'cancelled');
    expect(app.downloads.hasActive, isFalse);

    final retried = await app.downloads.retry(7);
    expect(retried, isTrue);
    expect(app.downloads.taskForTrack(1)?.status, 'pending');
    expect(app.downloads.hasActive, isTrue);
  });
}
