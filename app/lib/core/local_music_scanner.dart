/// 扫描本地下载目录中的音频文件。
library;

import 'dart:io';

const Set<String> audioFileExtensions = {
  'mp3',
  'm4a',
  'aac',
  'flac',
  'wav',
  'ogg',
  'opus',
  'wma',
};

class LocalMusicFile {
  const LocalMusicFile({
    required this.path,
    required this.name,
    required this.extension,
    required this.sizeBytes,
    required this.modifiedAt,
  });

  final String path;
  final String name;
  final String extension;
  final int sizeBytes;
  final DateTime modifiedAt;

  ({String title, String artist}) get parsedName => parseLocalMusicName(name);
}

/// 解析下载文件名为展示用的标题/歌手（约定格式：`歌手 - 歌名 [来源].ext`）。
({String title, String artist}) parseLocalMusicName(String fileName) {
  var stem = _fileStem(fileName).trim();
  stem = stem.replaceFirst(RegExp(r'\s*\[[^\[\]]*\]\s*$'), '').trim();
  final separator = stem.indexOf(' - ');
  if (separator > 0 && separator + 3 < stem.length) {
    final artist = stem.substring(0, separator).trim();
    final title = stem.substring(separator + 3).trim();
    if (artist.isNotEmpty && title.isNotEmpty) {
      return (title: title, artist: artist);
    }
  }
  return (title: stem.isEmpty ? fileName : stem, artist: '');
}

String _fileStem(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot <= 0) return fileName;
  return fileName.substring(0, dot);
}

String _extensionOf(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot <= 0 || dot == fileName.length - 1) return '';
  return fileName.substring(dot + 1).toLowerCase();
}

abstract class LocalMusicScanner {
  /// 列出目录下的音频文件（不递归子目录，按修改时间倒序）；目录不存在返回空列表。
  Future<List<LocalMusicFile>> scan(String directory);
}

class IoLocalMusicScanner implements LocalMusicScanner {
  const IoLocalMusicScanner();

  @override
  Future<List<LocalMusicFile>> scan(String directory) async {
    final dir = Directory(directory);
    if (!await dir.exists()) return const [];
    final files = <LocalMusicFile>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.path.replaceAll('\\', '/').split('/').last;
      final extension = _extensionOf(name);
      if (!audioFileExtensions.contains(extension)) continue;
      try {
        final stat = await entity.stat();
        if (stat.type != FileSystemEntityType.file) continue;
        files.add(
          LocalMusicFile(
            path: entity.path,
            name: name,
            extension: extension,
            sizeBytes: stat.size,
            modifiedAt: stat.modified,
          ),
        );
      } on FileSystemException {
        continue;
      }
    }
    files.sort((a, b) {
      final byTime = b.modifiedAt.compareTo(a.modifiedAt);
      return byTime != 0 ? byTime : a.name.compareTo(b.name);
    });
    return files;
  }
}
