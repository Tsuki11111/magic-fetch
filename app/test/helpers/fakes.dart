import 'dart:async';

import 'package:magic_fetch_app/core/audio_backend.dart';
import 'package:magic_fetch_app/core/folder_opener.dart';
import 'package:magic_fetch_app/core/local_music_scanner.dart';

class FakeAudioBackend implements AudioBackend {
  final StreamController<void> _complete = StreamController<void>.broadcast();
  final StreamController<Duration> _duration = StreamController<Duration>.broadcast();
  final StreamController<Duration> _position = StreamController<Duration>.broadcast();
  final StreamController<bool> _playing = StreamController<bool>.broadcast();

  final List<String> playedUrls = [];
  final List<String> playedMimeTypes = [];
  final List<String> playedFiles = [];
  final List<Duration> seeks = [];
  final List<double> volumes = [];
  int pauseCount = 0;
  int resumeCount = 0;
  int stopCount = 0;
  bool disposed = false;
  bool throwOnPlay = false;

  void emitComplete() => _complete.add(null);
  void emitDuration(Duration value) => _duration.add(value);
  void emitPosition(Duration value) => _position.add(value);
  void emitPlaying(bool value) => _playing.add(value);

  @override
  Stream<void> get onComplete => _complete.stream;

  @override
  Stream<Duration> get onDurationChanged => _duration.stream;

  @override
  Stream<Duration> get onPositionChanged => _position.stream;

  @override
  Stream<bool> get onPlayingChanged => _playing.stream;

  @override
  Future<void> playUrl(String url, {String? mimeType}) async {
    if (throwOnPlay) throw Exception('boom');
    playedUrls.add(url);
    playedMimeTypes.add(mimeType ?? '');
  }

  @override
  Future<void> playFile(String path) async {
    if (throwOnPlay) throw Exception('boom');
    playedFiles.add(path);
  }

  @override
  Future<void> pause() async {
    pauseCount += 1;
  }

  @override
  Future<void> resume() async {
    resumeCount += 1;
  }

  @override
  Future<void> stop() async {
    stopCount += 1;
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _complete.close();
    await _duration.close();
    await _position.close();
    await _playing.close();
  }
}

class FakeFolderOpener implements FolderOpener {
  FakeFolderOpener({this.openResult = true, this.revealResult = true});

  bool openResult;
  bool revealResult;
  final List<String> openedDirectories = [];
  final List<String> revealedFiles = [];

  @override
  Future<bool> openDirectory(String path) async {
    openedDirectories.add(path);
    return openResult;
  }

  @override
  Future<bool> revealFile(String path) async {
    revealedFiles.add(path);
    return revealResult;
  }
}

class FakeLocalMusicScanner implements LocalMusicScanner {
  FakeLocalMusicScanner({this.files = const [], this.error});

  List<LocalMusicFile> files;
  Object? error;
  final List<String> scannedDirectories = [];

  @override
  Future<List<LocalMusicFile>> scan(String directory) async {
    scannedDirectories.add(directory);
    if (error != null) throw error!;
    return files;
  }
}
