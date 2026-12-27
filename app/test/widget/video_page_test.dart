import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';
import 'package:magic_fetch_app/features/video/video_page.dart';

import '../core/components/component_test_helpers.dart';
import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('ffmpeg 缺失时展示横幅并禁用导出', (tester) async {
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') {
        return jsonResponse(videoToolsJson(
          ffmpegAvailable: false,
          ffprobeAvailable: false,
          ffmpegVersion: null,
          message: '未检测到 ffmpeg 与 ffprobe，请安装 ffmpeg 并加入 PATH',
        ));
      }
      if (path == '/api/video/resolve') return jsonResponse(videoInfoJson());
      if (path == '/api/video/exports') return jsonResponse({'items': []});
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.text('还没有导出记录，粘贴一个 B 站视频链接或合集链接开始导出吧'), findsOneWidget);
    expect(find.text('未检测到 ffmpeg 与 ffprobe，请安装 ffmpeg 并加入 PATH'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '重新检测'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'BV1h7C1z6E3c');
    await tester.tap(find.widgetWithText(FilledButton, '解析'));
    await tester.pumpAndSettle();
    expect(find.text('测试视频'), findsOneWidget);
    expect(find.textContaining('AAC 约 211 kbps'), findsOneWidget);
    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, '导出 m4a'));
    expect(button.onPressed, isNull);
    expect(find.text('需要安装 ffmpeg 并加入 PATH 后才能导出'), findsOneWidget);
  });

  testWidgets('解析视频信息后导出 m4a 并展示进度与完成路径', (tester) async {
    var finished = false;
    var created = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'POST' && path == '/api/video/resolve') {
        expect(jsonDecode(request.body), {'url': 'BV1h7C1z6E3c'});
        return jsonResponse(videoInfoJson(page: 2));
      }
      if (request.method == 'POST' && path == '/api/video/exports') {
        created = true;
        return jsonResponse(
          videoExportJson(id: 5, status: 'downloading', receivedBytes: 40, totalBytes: 100),
        );
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        final activeOnly = request.url.queryParameters['active'] == '1';
        if (activeOnly) {
          return jsonResponse({
            'items': finished
                ? []
                : [videoExportJson(id: 5, status: 'downloading', receivedBytes: 60, totalBytes: 100)],
          });
        }
        return jsonResponse({
          'items': [
            videoExportJson(
              id: 5,
              status: finished ? 'done' : 'downloading',
              receivedBytes: finished ? 100 : 60,
              totalBytes: 100,
              filePath: finished ? 'C:/dl/测试UP主 - 测试视频 [B站].m4a' : null,
              fileSize: finished ? 1536000 : null,
            )
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.text('还没有导出记录，粘贴一个 B 站视频链接或合集链接开始导出吧'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'BV1h7C1z6E3c');
    await tester.tap(find.widgetWithText(FilledButton, '解析'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('测试视频'), findsOneWidget);
    expect(find.textContaining('UP主：测试UP主'), findsOneWidget);
    expect(find.textContaining('BV1h7C1z6E3c · P2'), findsOneWidget);
    expect(find.textContaining('AAC 约 211 kbps'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '导出 m4a'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(created, isTrue);
    expect(find.textContaining('已开始导出'), findsOneWidget);
    expect(find.text('测试视频'), findsNWidgets(2));

    await tester.pump(const Duration(milliseconds: 40));
    expect(find.text('下载中 60%'), findsOneWidget);

    finished = true;
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.textContaining('已导出'), findsOneWidget);
    expect(find.text('C:/dl/测试UP主 - 测试视频 [B站].m4a'), findsOneWidget);
    expect(find.byTooltip('删除本地文件'), findsOneWidget);
  });

  testWidgets('失败记录展示原因，重试后变为活跃并可取消', (tester) async {
    var status = 'failed';
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/exports/5/retry') {
        status = 'pending';
        return jsonResponse(videoExportJson(id: 5, status: 'pending'));
      }
      if (path == '/api/video/exports/5/cancel') {
        status = 'cancelled';
        return jsonResponse(videoExportJson(id: 5, status: 'cancelled'));
      }
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'GET' && path == '/api/video/exports') {
        final item = videoExportJson(
          id: 5,
          status: status,
          error: status == 'failed' ? '该视频触发 B 站风控校验，暂不支持解析' : null,
        );
        final activeOnly = request.url.queryParameters['active'] == '1';
        if (activeOnly) {
          return jsonResponse({
            'items': status == 'pending' ? [item] : []
          });
        }
        return jsonResponse({'items': [item]});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.text('导出失败：该视频触发 B 站风控校验，暂不支持解析'), findsOneWidget);
    expect(find.byTooltip('重试'), findsOneWidget);

    await tester.tap(find.byTooltip('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(status, 'pending');
    expect(find.text('排队中'), findsOneWidget);
    expect(find.byTooltip('取消导出'), findsOneWidget);

    await tester.tap(find.byTooltip('取消导出'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(status, 'cancelled');
    expect(find.text('已取消'), findsOneWidget);
    expect(find.byTooltip('重试'), findsOneWidget);
  });

  testWidgets('删除本地文件需要确认且记录保留', (tester) async {
    var deleted = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (request.method == 'DELETE' && path == '/api/video/exports/5/file') {
        deleted = true;
        return jsonResponse({'removed': true});
      }
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({
          'items': [
            videoExportJson(
              id: 5,
              status: 'done',
              filePath: deleted ? null : 'C:/dl/测试UP主 - 测试视频 [B站].m4a',
              fileSize: deleted ? null : 1536000,
            )
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.text('C:/dl/测试UP主 - 测试视频 [B站].m4a'), findsOneWidget);

    await tester.tap(find.byTooltip('删除本地文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('导出记录会保留'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
    expect(find.text('已删除本地文件'), findsOneWidget);
    expect(find.text('文件已删除，可重新导出'), findsOneWidget);
    expect(find.byTooltip('删除本地文件'), findsNothing);
  });

  testWidgets('已导出的 m4a 可在本地目录中定位', (tester) async {
    final opener = FakeFolderOpener();
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
        if (request.method == 'GET' && path == '/api/video/exports') {
          return jsonResponse({
            'items': [
              videoExportJson(
                id: 5,
                status: 'done',
                filePath: 'C:/dl/测试UP主 - 测试视频 [B站].m4a',
                fileSize: 1536000,
              )
            ],
          });
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('在本地目录打开'));
    await tester.pumpAndSettle();
    expect(opener.revealedFiles, ['C:/dl/测试UP主 - 测试视频 [B站].m4a']);
  });

  testWidgets('导出文件不存在时提示无法打开本地目录', (tester) async {
    final opener = FakeFolderOpener(revealResult: false);
    final app = createTestApp(
      (request) async {
        final path = request.url.path;
        if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
        if (request.method == 'GET' && path == '/api/video/exports') {
          return jsonResponse({
            'items': [
              videoExportJson(
                id: 5,
                status: 'done',
                filePath: 'C:/dl/测试UP主 - 测试视频 [B站].m4a',
                fileSize: 1536000,
              )
            ],
          });
        }
        return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
      },
      folderOpener: opener,
    );
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('在本地目录打开'));
    await tester.pumpAndSettle();
    expect(find.text('无法打开本地目录，请确认文件仍存在'), findsOneWidget);
  });

  testWidgets('单条视频展示画质信息并导出 mp4', (tester) async {
    var createdFormat = '';
    var finished = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'POST' && path == '/api/video/resolve') {
        return jsonResponse(videoInfoJson(
          videoCodec: 'avc',
          videoWidth: 1080,
          videoHeight: 1920,
          videoBitrateKbps: 3455,
          videoFilesize: 24996952,
        ));
      }
      if (request.method == 'POST' && path == '/api/video/exports') {
        createdFormat = ((jsonDecode(request.body) as Map)['format'] as String?) ?? '';
        return jsonResponse(
          videoExportJson(
            id: 6,
            status: 'transcoding',
            format: 'mp4',
            videoCodec: 'avc',
            videoWidth: 1080,
            videoHeight: 1920,
            videoBitrateKbps: 3455,
          ),
        );
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        final activeOnly = request.url.queryParameters['active'] == '1';
        final item = videoExportJson(
          id: 6,
          status: finished ? 'done' : 'transcoding',
          format: 'mp4',
          videoCodec: 'avc',
          videoWidth: 1080,
          videoHeight: 1920,
          videoBitrateKbps: 3455,
          filePath: finished ? 'C:/dl/测试UP主 - 测试视频 [B站].mp4' : null,
          fileSize: finished ? 24996952 : null,
        );
        if (activeOnly) {
          return jsonResponse({'items': finished ? [] : [item]});
        }
        return jsonResponse({'items': [item]});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'BV1h7C1z6E3c');
    await tester.tap(find.widgetWithText(FilledButton, '解析'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('1080P · H.264 · 约 24 MB'), findsOneWidget);
    expect(find.text('导出 m4a'), findsOneWidget);
    expect(find.text('导出 mp4'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '导出 mp4'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(createdFormat, 'mp4');
    expect(find.text('合并中…'), findsOneWidget);
    expect(find.textContaining('mp4 · 1080P · H.264'), findsOneWidget);

    finished = true;
    await tester.pump(const Duration(milliseconds: 620));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.textContaining('已导出'), findsOneWidget);
    expect(find.text('C:/dl/测试UP主 - 测试视频 [B站].mp4'), findsOneWidget);
  });

  testWidgets('多 P 链接展示导出 m4a（P1）与导出全部 MP4，可取消整批', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    var batchCreated = false;
    var batchCancelled = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'POST' && path == '/api/video/resolve') {
        return jsonResponse(videoInfoJson(
          bvid: '',
          url: 'https://www.bilibili.com/video/BV1bK411W797',
          title: '多 P 测试',
          durationMs: null,
          audioBitrateKbps: null,
          kind: 'parts',
          entries: [
            {'bvid': 'BV1bK411W797', 'page': 1, 'url': 'https://www.bilibili.com/video/BV1bK411W797?p=1'},
            {'bvid': 'BV1bK411W797', 'page': 2, 'url': 'https://www.bilibili.com/video/BV1bK411W797?p=2'},
            {'bvid': 'BV1bK411W797', 'page': 3, 'url': 'https://www.bilibili.com/video/BV1bK411W797?p=3'},
          ],
        ));
      }
      if (request.method == 'POST' && path == '/api/video/exports/batch') {
        expect(
          jsonDecode(request.body),
          {'url': 'https://www.bilibili.com/video/BV1bK411W797', 'format': 'mp4'},
        );
        batchCreated = true;
        return jsonResponse({
          'batch_id': 'batch-1',
          'items': [
            for (var i = 1; i <= 3; i++)
              videoExportJson(
                id: 20 + i,
                sourceUrl: 'https://www.bilibili.com/video/BV1bK411W797?p=$i',
                bvid: 'BV1bK411W797',
                page: i,
                title: '',
                durationMs: null,
                uploader: '',
                audioBitrateKbps: null,
                status: 'pending',
                format: 'mp4',
                batchId: 'batch-1',
                batchIndex: i,
              ),
          ],
        });
      }
      if (request.method == 'POST' && path == '/api/video/exports/batch/batch-1/cancel') {
        batchCancelled = true;
        return jsonResponse({
          'items': [
            for (var i = 1; i <= 3; i++)
              videoExportJson(
                id: 20 + i,
                sourceUrl: 'https://www.bilibili.com/video/BV1bK411W797?p=$i',
                bvid: 'BV1bK411W797',
                page: i,
                title: '',
                durationMs: null,
                uploader: '',
                audioBitrateKbps: null,
                status: 'cancelled',
                format: 'mp4',
                batchId: 'batch-1',
                batchIndex: i,
              ),
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'BV1bK411W797');
    await tester.tap(find.widgetWithText(FilledButton, '解析'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('多 P 测试'), findsOneWidget);
    expect(find.text('共 3 个分 P'), findsOneWidget);
    expect(find.text('导出 m4a（P1）'), findsOneWidget);
    expect(find.text('导出全部 MP4 (3)'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '导出全部 MP4 (3)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(batchCreated, isTrue);
    expect(find.text('批量导出 · 进行中 3 / 共 3 项'), findsOneWidget);
    expect(find.text('取消整批'), findsOneWidget);
    expect(find.textContaining('批次 1'), findsOneWidget);
    expect(find.text('BV1bK411W797 · P1'), findsOneWidget);

    await tester.tap(find.text('取消整批'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(batchCancelled, isTrue);
    expect(find.text('取消整批'), findsNothing);
    expect(find.text('已取消'), findsNWidgets(3));
  });

  testWidgets('合集链接仅提供导出全部 MP4', (tester) async {
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'POST' && path == '/api/video/resolve') {
        return jsonResponse(videoInfoJson(
          bvid: '',
          url: 'https://space.bilibili.com/2142762/lists/3662502?type=season',
          title: '合集测试',
          durationMs: null,
          audioBitrateKbps: null,
          kind: 'collection',
          entryCount: 12,
        ));
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({'items': []});
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'https://space.bilibili.com/2142762/lists/3662502');
    await tester.tap(find.widgetWithText(FilledButton, '解析'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('合集测试'), findsOneWidget);
    expect(find.text('合集 · 共 12 个视频'), findsOneWidget);
    expect(find.text('导出全部 MP4 (12)'), findsOneWidget);
    expect(find.text('导出 m4a'), findsNothing);
    expect(find.text('导出 m4a（P1）'), findsNothing);
    expect(find.text('导出 mp4'), findsNothing);
  });

  testWidgets('导出记录展示 m4a 与 mp4 格式标签', (tester) async {
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({
          'items': [
            videoExportJson(
              id: 9,
              status: 'done',
              format: 'mp4',
              videoCodec: 'avc',
              videoWidth: 1080,
              videoHeight: 1920,
              videoBitrateKbps: 3455,
              filePath: 'C:/dl/a.mp4',
              fileSize: 1000,
            ),
            videoExportJson(
              id: 8,
              status: 'done',
              format: 'm4a',
              title: '音频标题',
              filePath: 'C:/dl/a.m4a',
              fileSize: 500,
            ),
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.textContaining('mp4 · 1080P · H.264'), findsOneWidget);
    expect(find.textContaining('· m4a ·'), findsOneWidget);
  });

  testWidgets('删除无本地文件的导出记录需要确认', (tester) async {
    var deleted = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'DELETE' && path == '/api/video/exports/5') {
        deleted = true;
        return jsonResponse({'removed': true});
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({
          'items': [videoExportJson(id: 5, status: 'done', title: '无文件记录')],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.text('无文件记录'), findsOneWidget);

    await tester.tap(find.byTooltip('删除导出记录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('将删除导出记录：无文件记录'), findsOneWidget);
    expect(find.text('仅删记录'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
    expect(find.text('无文件记录'), findsNothing);
    expect(find.text('已删除导出记录'), findsOneWidget);
    expect(find.text('还没有导出记录，粘贴一个 B 站视频链接或合集链接开始导出吧'), findsOneWidget);
  });

  testWidgets('删除有本地文件的导出记录可选仅删记录或一起删除', (tester) async {
    var deleteFileParam = '';
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'DELETE' && path == '/api/video/exports/5') {
        deleteFileParam = request.url.queryParameters['delete_file'] ?? '';
        return jsonResponse({'removed': true});
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({
          'items': [
            videoExportJson(
              id: 5,
              status: 'done',
              title: '有文件记录',
              filePath: 'C:/dl/a.m4a',
              fileSize: 1024,
            ),
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除导出记录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('是否同时删除本地文件'), findsOneWidget);
    expect(find.text('仅删记录'), findsOneWidget);
    expect(find.text('一起删除'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '仅删记录'));
    await tester.pumpAndSettle();
    expect(deleteFileParam, '0');
    expect(find.text('有文件记录'), findsNothing);
    expect(find.text('已删除导出记录'), findsOneWidget);
  });

  testWidgets('删除有本地文件的导出记录时选择一起删除', (tester) async {
    var deleteFileParam = '';
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'DELETE' && path == '/api/video/exports/5') {
        deleteFileParam = request.url.queryParameters['delete_file'] ?? '';
        return jsonResponse({'removed': true});
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({
          'items': [
            videoExportJson(
              id: 5,
              status: 'done',
              title: '有文件记录',
              filePath: 'C:/dl/a.m4a',
              fileSize: 1024,
            ),
          ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除导出记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '一起删除'));
    await tester.pumpAndSettle();
    expect(deleteFileParam, '1');
    expect(find.text('有文件记录'), findsNothing);
  });

  testWidgets('清理记录确认后调用清理接口并刷新列表', (tester) async {
    var cleared = false;
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') return jsonResponse(videoToolsJson());
      if (request.method == 'POST' && path == '/api/video/exports/cleanup') {
        cleared = true;
        return jsonResponse({'removed': 2});
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({
          'items': cleared
              ? [videoExportJson(id: 5, status: 'done', filePath: 'C:/dl/a.m4a', fileSize: 1024)]
              : [
                  videoExportJson(id: 5, status: 'done', filePath: 'C:/dl/a.m4a', fileSize: 1024),
                  videoExportJson(id: 4, status: 'failed', title: '失败项', error: '导出失败原因'),
                  videoExportJson(id: 3, status: 'cancelled', title: '取消项'),
                ],
        });
      }
      return jsonResponse({'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}}, statusCode: 404);
    });
    addTearDown(app.dispose);
    await app.video.refreshFromServer();
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.textContaining('导出失败原因'), findsOneWidget);
    expect(find.text('清理记录'), findsOneWidget);

    await tester.tap(find.text('清理记录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('不会删除任何本地文件'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '清理'));
    await tester.pumpAndSettle();
    expect(cleared, isTrue);
    expect(find.text('已清理 2 条导出记录'), findsOneWidget);
    expect(find.textContaining('导出失败原因'), findsNothing);
    expect(find.text('文件已删除，可重新导出'), findsNothing);
    expect(find.byTooltip('在本地目录打开'), findsOneWidget);
  });

  testWidgets('ffmpeg 缺失时横幅可下载 ffmpeg 并刷新视频工具状态', (tester) async {
    final zipBytes = buildZipBytes({
      'ffmpeg.exe': List<int>.filled(200, 1),
      'ffprobe.exe': List<int>.filled(100, 2),
      'LICENSE.txt': 'GPL-3.0-or-later',
    });
    late StubHttpServer server;
    await tester.runAsync(() async {
      server = await StubHttpServer.start();
    });
    addTearDown(server.close);
    server.handler = (request) async {
      request.response.add(zipBytes);
      await request.response.close();
    };
    final spec = testSpec(
      archiveBytes: zipBytes,
      urls: [server.url('/ffmpeg.zip')],
      installedBytes: 4096,
    );
    final manager = createTempComponentManager(
      manifest: ComponentManifest([spec]),
    );
    await tester.runAsync(() => manager.init());
    final app = createTestApp((request) async {
      final path = request.url.path;
      if (path == '/api/video/tools') {
        final installed = manager.ffmpeg.installed;
        return jsonResponse(
          videoToolsJson(
            ffmpegAvailable: installed,
            ffprobeAvailable: installed,
            ffmpegVersion: installed ? 'ffmpeg version N-129410' : null,
            ffmpegSource: installed ? 'managed' : null,
            message: installed ? null : '未检测到 ffmpeg 与 ffprobe，请安装 ffmpeg 并加入 PATH',
          ),
        );
      }
      if (request.method == 'GET' && path == '/api/video/exports') {
        return jsonResponse({'items': []});
      }
      return jsonResponse(
        {'error': {'code': 'NOT_FOUND', 'message': '接口不存在'}},
        statusCode: 404,
      );
    }, components: manager);
    addTearDown(app.dispose);
    await app.video.loadTools();

    await tester.pumpWidget(wrapWithProviders(app, const VideoPage()));
    await tester.pumpAndSettle();
    expect(find.text('下载 ffmpeg'), findsOneWidget);
    expect(find.text('重新检测'), findsOneWidget);

    await tester.tap(find.text('下载 ffmpeg'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('下载 ffmpeg 套件'), findsOneWidget);

    await tester.tap(find.text('开始下载'));
    await tester.pump();
    await pumpUntil(tester, () => manager.ffmpeg.installed && !manager.busy);
    await tester.pump();
    expect(find.text('下载安装完成'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pump();
    await pumpUntil(
      tester,
      () =>
          app.video.tools?.ready == true &&
          find.text('下载 ffmpeg').evaluate().isEmpty,
    );
    await tester.pumpAndSettle();
    expect(find.text('下载 ffmpeg'), findsNothing);
    expect(find.text('重新检测'), findsNothing);
    expect(find.text('ffmpeg 已安装'), findsOneWidget);
  });
}
