import 'package:flutter_test/flutter_test.dart';
import 'package:music_fetch_app/core/models.dart';
import 'package:music_fetch_app/features/player/player_controller.dart';

import '../helpers/fakes.dart';
import '../helpers/test_app.dart';

void main() {
  test('已下载曲目优先播放本地文件', () async {
    final backend = FakeAudioBackend();
    final player = PlayerController(
      backend: backend,
      streamUrlProvider: (id) => 'http://127.0.0.1:18080/api/stream/$id?token=t',
    );
    addTearDown(player.dispose);

    final track = TrackDto.fromJson(
      trackJson(id: 1, downloaded: true, localPath: 'C:/dl/晴天.mp3'),
    );
    await player.playTrack(track, queue: [track]);
    expect(backend.playedFiles, ['C:/dl/晴天.mp3']);
    expect(backend.playedUrls, isEmpty);
    expect(player.error, isNull);
  });

  test('未下载曲目走本地代理流，QQ 音乐使用 audio/mp4', () async {
    final backend = FakeAudioBackend();
    final player = PlayerController(
      backend: backend,
      streamUrlProvider: (id) => 'http://127.0.0.1:18080/api/stream/$id?token=t',
    );
    addTearDown(player.dispose);

    final track = TrackDto.fromJson(trackJson(id: 2, source: 'qqmusic'));
    await player.playTrack(track);
    expect(backend.playedUrls, ['http://127.0.0.1:18080/api/stream/2?token=t']);
    expect(backend.playedMimeTypes, ['audio/mp4']);
    expect(backend.playedFiles, isEmpty);

    final netease = TrackDto.fromJson(trackJson(id: 3, source: 'netease'));
    await player.playTrack(netease);
    expect(backend.playedMimeTypes.last, 'audio/mpeg');
  });

  test('toggle 暂停/继续，seek 与音量调整', () async {
    final backend = FakeAudioBackend();
    final player = PlayerController(
      backend: backend,
      streamUrlProvider: (id) => 'http://127.0.0.1:18080/api/stream/$id?token=t',
    );
    addTearDown(player.dispose);
    final track = TrackDto.fromJson(trackJson(id: 1));
    await player.playTrack(track);

    backend.emitPlaying(true);
    await Future<void>.delayed(Duration.zero);
    expect(player.playing, isTrue);

    await player.toggle();
    expect(backend.pauseCount, 1);

    backend.emitPlaying(false);
    await Future<void>.delayed(Duration.zero);
    await player.toggle();
    expect(backend.resumeCount, 1);

    backend.emitDuration(const Duration(minutes: 4));
    await Future<void>.delayed(Duration.zero);
    expect(player.duration, const Duration(minutes: 4));

    await player.seek(const Duration(seconds: 30));
    expect(backend.seeks.single, const Duration(seconds: 30));

    await player.seek(const Duration(minutes: 9));
    expect(backend.seeks.last, const Duration(minutes: 4));

    await player.setVolume(0.4);
    expect(backend.volumes.last, closeTo(0.4, 0.0001));
    expect(player.volume, closeTo(0.4, 0.0001));
  });

  test('播放结束后自动播放队列下一首并循环', () async {
    final backend = FakeAudioBackend();
    final player = PlayerController(
      backend: backend,
      streamUrlProvider: (id) => 'http://127.0.0.1:18080/api/stream/$id?token=t',
    );
    addTearDown(player.dispose);
    final queue = [
      TrackDto.fromJson(trackJson(id: 1)),
      TrackDto.fromJson(trackJson(id: 2, title: '七里香')),
    ];
    await player.playTrack(queue.first, queue: queue);
    expect(backend.playedUrls, hasLength(1));

    backend.emitComplete();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(player.current?.id, 2);
    expect(backend.playedUrls, hasLength(2));

    backend.emitComplete();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(player.current?.id, 1);
    expect(backend.playedUrls, hasLength(3));

    await player.previous();
    expect(player.current?.id, 2);
  });

  test('播放异常设置可读错误而不崩溃', () async {
    final backend = FakeAudioBackend()..throwOnPlay = true;
    final player = PlayerController(
      backend: backend,
      streamUrlProvider: (id) => 'http://127.0.0.1:18080/api/stream/$id?token=t',
    );
    addTearDown(player.dispose);
    await player.playTrack(TrackDto.fromJson(trackJson(id: 1)));
    expect(player.error, contains('播放失败'));
    expect(player.playing, isFalse);
  });

  test('本地服务未就绪时试听给出提示', () async {
    final backend = FakeAudioBackend();
    final player = PlayerController(backend: backend);
    addTearDown(player.dispose);
    await player.playTrack(TrackDto.fromJson(trackJson(id: 1)));
    expect(player.error, contains('未就绪'));
    expect(backend.playedUrls, isEmpty);
  });

  test('重复的进度、时长与播放状态事件不重复通知监听者', () async {
    final backend = FakeAudioBackend();
    final player = PlayerController(
      backend: backend,
      streamUrlProvider: (id) => 'http://127.0.0.1:18080/api/stream/$id?token=t',
    );
    addTearDown(player.dispose);
    await player.playTrack(TrackDto.fromJson(trackJson(id: 1)));

    var notifications = 0;
    player.addListener(() => notifications += 1);

    backend.emitPosition(const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 1);

    backend.emitPosition(const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 1);

    backend.emitDuration(const Duration(minutes: 3));
    backend.emitDuration(const Duration(minutes: 3));
    backend.emitPlaying(true);
    backend.emitPlaying(true);
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 3);
  });
}
