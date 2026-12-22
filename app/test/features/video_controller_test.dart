import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  test('loadTools 成功与失败', () async {
    var fail = false;
    final app = createTestApp((request) async {
      if (request.url.path == '/api/video/tools') {
        if (fail) {
          return jsonResponse(
            {'error': {'code': 'INTERNAL_ERROR', 'message': '服务内部错误'}},
            statusCode: 500,
          );
        }
        return jsonResponse(videoToolsJson());
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await app.video.loadTools();
    expect(app.video.tools?.ready, isTrue);
    expect(app.video.toolsError, isNull);

    fail = true;
    await app.video.loadTools();
    expect(app.video.toolsError, '服务内部错误');
  });

  test('resolveUrl 校验空输入、成功返回信息、失败展示中文原因', () async {
    final app = createTestApp((request) async {
      if (request.url.path == '/api/video/resolve' && request.method == 'POST') {
        final url = (jsonDecode(request.body) as Map)['url'] as String;
        if (url.contains('bad')) {
          return jsonResponse(
            {
              'error': {'code': 'VIDEO_UNAVAILABLE', 'message': '该视频需要登录或付费（会员/充电专属），暂不支持'}
            },
            statusCode: 422,
          );
        }
        return jsonResponse(videoInfoJson());
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    expect(await app.video.resolveUrl('   '), isFalse);
    expect(app.video.resolveError, contains('请输入'));

    expect(await app.video.resolveUrl('BV1h7C1z6E3c'), isTrue);
    expect(app.video.resolving, isFalse);
    expect(app.video.info?.title, '测试视频');
    expect(app.video.resolveError, isNull);

    expect(await app.video.resolveUrl('bad'), isFalse);
    expect(app.video.info, isNull);
    expect(app.video.resolveError, contains('会员/充电专属'));

    app.video.clearInfo();
    expect(app.video.resolveError, isNull);
  });

  test('export 创建任务并轮询到完成', () async {
    var completed = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (request.method == 'POST' && path == '/api/video/exports') {
        expect(jsonDecode(request.body), {'url': 'BV1h7C1z6E3c', 'format': 'm4a'});
        return jsonResponse(
          videoExportJson(id: 5, status: 'downloading', receivedBytes: 20, totalBytes: 100),
        );
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        final activeOnly = request.url.queryParameters['active'] == '1';
        if (activeOnly) {
          return jsonResponse({
            'items': completed
                ? []
                : [videoExportJson(id: 5, status: 'downloading', receivedBytes: 60, totalBytes: 100)],
          });
        }
        return jsonResponse({
          'items': [
            videoExportJson(
              id: 5,
              status: completed ? 'done' : 'downloading',
              receivedBytes: completed ? 100 : 20,
              totalBytes: 100,
              filePath: completed ? 'C:/dl/测试UP主 - 测试视频 [B站].m4a' : null,
              fileSize: completed ? 1536000 : null,
            )
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    expect(await app.video.export('BV1h7C1z6E3c'), isTrue);
    expect(app.video.exports.single.status, 'downloading');
    expect(app.video.hasActive, isTrue);
    expect(app.video.exports.single.progress, closeTo(0.2, 0.001));

    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(app.video.exports.single.receivedBytes, 60);

    completed = true;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(app.video.hasActive, isFalse);
    expect(app.video.exports.single.status, 'done');
    expect(app.video.exports.single.filePath, 'C:/dl/测试UP主 - 测试视频 [B站].m4a');
  });

  test('export 指定 mp4 格式并传递 format', () async {
    final app = createTestApp((request) async {
      if (request.method == 'POST' && request.url.path == '/api/video/exports') {
        expect(jsonDecode(request.body), {'url': 'BV1h7C1z6E3c', 'format': 'mp4'});
        return jsonResponse(
          videoExportJson(
            id: 8,
            status: 'done',
            format: 'mp4',
            filePath: 'C:/dl/测试UP主 - 测试视频 [B站].mp4',
          ),
        );
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    expect(await app.video.export('BV1h7C1z6E3c', format: 'mp4'), isTrue);
    expect(app.video.exports.single.format, 'mp4');
    expect(app.video.exports.single.formatLabel, 'mp4');
    expect(app.video.hasActive, isFalse);
  });

  test('exportBatch 批量创建并轮询，cancelBatch 更新批次任务', () async {
    var cancelled = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (request.method == 'POST' && path == '/api/video/exports/batch') {
        expect(
          jsonDecode(request.body),
          {'url': 'https://www.bilibili.com/video/BV1bK411W797', 'format': 'mp4'},
        );
        return jsonResponse({
          'batch_id': 'b1',
          'items': [
            videoExportJson(
              id: 11,
              status: 'downloading',
              format: 'mp4',
              batchId: 'b1',
              batchIndex: 1,
              title: '',
              receivedBytes: 30,
              totalBytes: 100,
            ),
            videoExportJson(
              id: 12,
              status: 'pending',
              format: 'mp4',
              batchId: 'b1',
              batchIndex: 2,
              title: '',
            ),
          ],
        });
      }
      if (request.method == 'POST' && path == '/api/video/exports/batch/b1/cancel') {
        cancelled = true;
        return jsonResponse({
          'items': [
            videoExportJson(id: 11, status: 'done', format: 'mp4', batchId: 'b1', batchIndex: 1, title: '第1P'),
            videoExportJson(
              id: 12, status: 'cancelled', format: 'mp4', batchId: 'b1', batchIndex: 2, title: '第2P'
            ),
          ],
        });
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        final activeOnly = request.url.queryParameters['active'] == '1';
        final items = [
          videoExportJson(
            id: 11,
            status: 'downloading',
            format: 'mp4',
            batchId: 'b1',
            batchIndex: 1,
            title: '第1P',
            receivedBytes: 30,
            totalBytes: 100,
          ),
          videoExportJson(id: 12, status: 'pending', format: 'mp4', batchId: 'b1', batchIndex: 2, title: '第2P'),
        ];
        if (activeOnly) return jsonResponse({'items': cancelled ? [] : items});
        return jsonResponse({'items': items});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    expect(await app.video.exportBatch('https://www.bilibili.com/video/BV1bK411W797'), isTrue);
    expect(app.video.exports.map((item) => item.id).toList(), [12, 11]);
    expect(app.video.hasActive, isTrue);
    expect(app.video.exports.firstWhere((item) => item.id == 11).progress, closeTo(0.3, 0.001));

    expect(await app.video.cancelBatch('b1'), isTrue);
    expect(cancelled, isTrue);
    expect(app.video.exports.firstWhere((item) => item.id == 11).status, 'done');
    expect(app.video.exports.firstWhere((item) => item.id == 12).status, 'cancelled');
    expect(app.video.hasActive, isFalse);
  });

  test('exportBatch 失败设置 error 并返回 false', () async {
    final app = createTestApp((request) async => jsonResponse(
          {
            'error': {'code': 'VIDEO_BATCH_TOO_LARGE', 'message': '该合集共 64 个视频，单次最多导出 50 个'}
          },
          statusCode: 422,
        ));
    addTearDown(app.dispose);

    expect(await app.video.exportBatch('https://space.bilibili.com/2142762/lists/3662502'), isFalse);
    expect(app.video.error, contains('单次最多导出 50 个'));
    expect(app.video.exports, isEmpty);
  });

  test('export 失败设置 error 并返回 false', () async {
    final app = createTestApp((request) async => jsonResponse(
          {
            'error': {'code': 'FFMPEG_NOT_AVAILABLE', 'message': '未检测到 ffmpeg 或 ffprobe，无法导出音频'}
          },
          statusCode: 409,
        ));
    addTearDown(app.dispose);

    expect(await app.video.export('BV1h7C1z6E3c'), isFalse);
    expect(app.video.error, contains('ffmpeg'));
    expect(app.video.exports, isEmpty);
  });

  test('retry、cancel 与 deleteFile 更新导出记录', () async {
    var status = 'failed';
    var deleted = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/exports/5/retry') {
        status = 'downloading';
        return jsonResponse(videoExportJson(id: 5, status: 'downloading'));
      }
      if (path == '/api/video/exports/5/cancel') {
        status = 'cancelled';
        return jsonResponse(videoExportJson(id: 5, status: 'cancelled'));
      }
      if (request.method == 'DELETE' && path == '/api/video/exports/5/file') {
        deleted = true;
        return jsonResponse({'removed': true});
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        final activeOnly = request.url.queryParameters['active'] == '1';
        final item = videoExportJson(
          id: 5,
          status: status,
          filePath: status == 'done' && !deleted ? 'C:/dl/测试视频.m4a' : null,
          fileSize: status == 'done' && !deleted ? 1024 : null,
          error: status == 'failed' ? '封装失败' : null,
        );
        if (activeOnly) {
          return jsonResponse({
            'items': status == 'downloading' || status == 'pending' ? [item] : []
          });
        }
        return jsonResponse({'items': [item]});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    await app.video.refreshFromServer();
    expect(app.video.exports.single.status, 'failed');
    expect(app.video.exports.single.error, '封装失败');
    expect(app.video.hasActive, isFalse);

    expect(await app.video.retry(5), isTrue);
    expect(app.video.exports.single.status, 'downloading');
    expect(app.video.hasActive, isTrue);

    expect(await app.video.cancel(5), isTrue);
    expect(app.video.exports.single.status, 'cancelled');
    expect(app.video.hasActive, isFalse);

    status = 'done';
    await app.video.refreshFromServer();
    expect(app.video.exports.single.isDone, isTrue);
    expect(app.video.exports.single.hasFile, isTrue);

    final error = await app.video.deleteFile(5);
    expect(error, isNull);
    expect(deleted, isTrue);
    expect(app.video.exports.single.isDone, isTrue);
    expect(app.video.exports.single.hasFile, isFalse);
  });

  test('deleteExport 删除记录并支持同时删除文件，失败返回错误信息', () async {
    var deleteFileParam = '';
    var fail = false;
    final app = createTestApp((request) async {
      final deleting = request.method == 'DELETE' &&
          RegExp(r'^/api/video/exports/\d+$').hasMatch(request.url.path);
      if (deleting) {
        deleteFileParam = request.url.queryParameters['delete_file'] ?? '';
        if (fail) {
          return jsonResponse(
            {
              'error': {
                'code': 'FILE_DELETE_FAILED',
                'message': '删除本地文件失败，请检查文件是否被占用',
              }
            },
            statusCode: 500,
          );
        }
        return jsonResponse({'removed': true});
      }
      if (request.method == 'GET' && request.url.path == '/api/video/exports') {
        return jsonResponse({
          'items': [
            videoExportJson(id: 5, status: 'done', filePath: 'C:/dl/a.m4a', fileSize: 10),
            videoExportJson(id: 4, status: 'failed', title: '失败项'),
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    expect(app.video.exports.length, 2);

    final error = await app.video.deleteExport(5, deleteFile: true);
    expect(error, isNull);
    expect(deleteFileParam, '1');
    expect(app.video.exports.map((item) => item.id).toList(), [4]);

    fail = true;
    final failed = await app.video.deleteExport(4);
    expect(deleteFileParam, '0');
    expect(failed, contains('请检查文件是否被占用'));
    expect(app.video.error, contains('请检查文件是否被占用'));
    expect(app.video.exports.map((item) => item.id).toList(), [4]);
  });

  test('clearFinishedExports 清理后刷新列表并返回清理条数', () async {
    var cleared = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (request.method == 'POST' && path == '/api/video/exports/cleanup') {
        cleared = true;
        return jsonResponse({'removed': 2});
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({
          'items': cleared
              ? [videoExportJson(id: 5, status: 'done', filePath: 'C:/dl/a.m4a', fileSize: 10)]
              : [
                  videoExportJson(id: 5, status: 'done', filePath: 'C:/dl/a.m4a', fileSize: 10),
                  videoExportJson(id: 4, status: 'failed', title: '失败项'),
                  videoExportJson(id: 3, status: 'cancelled', title: '取消项'),
                ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    expect(app.video.exports.length, 3);

    final removed = await app.video.clearFinishedExports();
    expect(removed, 2);
    expect(app.video.exports.map((item) => item.id).toList(), [5]);
  });

  test('clearFinishedExports 失败设置 error 并返回 null', () async {
    final app = createTestApp((request) async => jsonResponse(
          {'error': {'code': 'INTERNAL_ERROR', 'message': '服务内部错误'}},
          statusCode: 500,
        ));
    addTearDown(app.dispose);

    expect(await app.video.clearFinishedExports(), isNull);
    expect(app.video.error, '服务内部错误');
  });

  test('deleteFile 失败返回错误信息', () async {
    final app = createTestApp((request) async {
      if (request.method == 'DELETE') {
        return jsonResponse(
          {'error': {'code': 'FILE_NOT_FOUND', 'message': '文件不存在或已被移动'}},
          statusCode: 404,
        );
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);

    final error = await app.video.deleteFile(9);
    expect(error, '文件不存在或已被移动');
    expect(app.video.error, '文件不存在或已被移动');
  });
}
