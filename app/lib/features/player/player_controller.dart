/// 播放控制器：统一播放已下载本地文件（DeviceFileSource）与未下载的本地代理流（UrlSource）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/audio_backend.dart';
import '../../core/models.dart';

/// 列表页只关心「当前曲目 + 是否正在播放」；播放进度变化只应刷新底部播放条。
typedef PlaybackSelection = ({int? trackId, bool playing});

String mimeTypeForSource(String source) {
  return source == 'qqmusic' ? 'audio/mp4' : 'audio/mpeg';
}

class PlayerController extends ChangeNotifier {
  PlayerController({
    AudioBackend? backend,
    this.streamUrlProvider,
  }) : _backend = backend ?? AudioplayersBackend() {
    _subscriptions.add(_backend.onComplete.listen((_) => _handleComplete()));
    _subscriptions.add(_backend.onDurationChanged.listen((value) {
      if (value == _duration) return;
      _duration = value;
      _safeNotify();
    }));
    _subscriptions.add(_backend.onPositionChanged.listen((value) {
      if (value == _position) return;
      _position = value;
      _safeNotify();
    }));
    _subscriptions.add(_backend.onPlayingChanged.listen((value) {
      if (value == _playing) return;
      _playing = value;
      _safeNotify();
    }));
  }

  final AudioBackend _backend;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  String? Function(int trackId)? streamUrlProvider;

  List<TrackDto> _queue = const [];
  int _index = -1;
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 1.0;
  String? _error;
  bool _disposed = false;

  List<TrackDto> get queue => _queue;
  int get index => _index;
  TrackDto? get current =>
      (_index >= 0 && _index < _queue.length) ? _queue[_index] : null;
  bool get playing => _playing;
  Duration get position => _position;
  Duration get duration => _duration;
  double get volume => _volume;
  String? get error => _error;

  Future<void> playTrack(TrackDto track, {List<TrackDto>? queue}) async {
    final candidates = (queue ?? [track])
        .where((item) => item.playable || item.downloaded)
        .toList();
    final position = candidates.indexWhere((item) => item.id == track.id);
    if (position >= 0) {
      _queue = candidates;
      _index = position;
    } else {
      _queue = [track, ...candidates];
      _index = 0;
    }
    await _playCurrent();
  }

  Future<void> _playCurrent() async {
    final track = current;
    if (track == null) return;
    _error = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _safeNotify();
    try {
      await _backend.setVolume(_volume);
      final localPath = track.localPath;
      if (track.downloaded && localPath != null && localPath.isNotEmpty) {
        await _backend.playFile(localPath);
      } else {
        final url = streamUrlProvider?.call(track.id);
        if (url == null) {
          _error = '本地服务未就绪，无法试听';
          _playing = false;
          _safeNotify();
          return;
        }
        await _backend.playUrl(url, mimeType: mimeTypeForSource(track.source));
      }
    } catch (error) {
      _error = '播放失败：${_friendly(error)}';
      _playing = false;
      _safeNotify();
    }
  }

  Future<void> toggle() async {
    if (_playing) {
      try {
        await _backend.pause();
      } catch (error) {
        _error = '暂停失败：${_friendly(error)}';
        _safeNotify();
      }
      return;
    }
    if (current == null) {
      if (_queue.isNotEmpty && _index >= 0) await _playCurrent();
      return;
    }
    try {
      await _backend.resume();
    } catch (error) {
      _error = '继续播放失败：${_friendly(error)}';
      _safeNotify();
    }
  }

  Future<void> next() async {
    if (_queue.isEmpty) return;
    _index = (_index + 1) % _queue.length;
    await _playCurrent();
  }

  Future<void> previous() async {
    if (_queue.isEmpty) return;
    _index = (_index - 1 + _queue.length) % _queue.length;
    await _playCurrent();
  }

  Future<void> seek(Duration position) async {
    var target = position;
    if (target < Duration.zero) target = Duration.zero;
    if (_duration > Duration.zero && target > _duration) target = _duration;
    _position = target;
    _safeNotify();
    try {
      await _backend.seek(target);
    } catch (error) {
      _error = '跳转失败：${_friendly(error)}';
      _safeNotify();
    }
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.0);
    _safeNotify();
    try {
      await _backend.setVolume(_volume);
    } catch (_) {
      // 音量设置失败不影响播放
    }
  }

  Future<void> stop() async {
    try {
      await _backend.stop();
    } catch (_) {
      // 忽略停止时的平台异常
    }
    _playing = false;
    _position = Duration.zero;
    _safeNotify();
  }

  /// 当前曲目本地文件被删除后停止播放。
  Future<void> stopIfTrack(int trackId) async {
    if (current?.id == trackId) {
      await stop();
    }
  }

  void _handleComplete() {
    if (_queue.length > 1) {
      unawaited(next());
    } else {
      _playing = false;
      _position = _duration;
      _safeNotify();
    }
  }

  String _friendly(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_backend.dispose());
    super.dispose();
  }
}
