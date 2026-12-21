/// 音频播放后端抽象：封装 audioplayers，便于控制器单测替换为 Fake。
library;

import 'package:audioplayers/audioplayers.dart';

abstract class AudioBackend {
  Stream<void> get onComplete;
  Stream<Duration> get onDurationChanged;
  Stream<Duration> get onPositionChanged;
  Stream<bool> get onPlayingChanged;

  Future<void> playUrl(String url, {String? mimeType});
  Future<void> playFile(String path);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> dispose();
}

class AudioplayersBackend implements AudioBackend {
  AudioplayersBackend() : _player = AudioPlayer() {
    // audioplayers 默认用 FramePositionUpdater：播放时每帧（约 60 次/秒）经平台通道
    // 查询播放位置并推送事件，会持续触发界面重建导致播放卡顿；改为每 250ms 查询一次。
    _player.positionUpdater = TimerPositionUpdater(
      getPosition: _player.getCurrentPosition,
      interval: const Duration(milliseconds: 250),
    );
  }

  final AudioPlayer _player;

  @override
  Stream<void> get onComplete => _player.onPlayerComplete;

  @override
  Stream<Duration> get onDurationChanged => _player.onDurationChanged;

  @override
  Stream<Duration> get onPositionChanged => _player.onPositionChanged;

  @override
  Stream<bool> get onPlayingChanged =>
      _player.onPlayerStateChanged.map((state) => state == PlayerState.playing);

  @override
  Future<void> playUrl(String url, {String? mimeType}) async {
    await _player.play(UrlSource(url, mimeType: mimeType));
  }

  @override
  Future<void> playFile(String path) async {
    await _player.play(DeviceFileSource(path));
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> resume() => _player.resume();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> dispose() => _player.dispose();
}
