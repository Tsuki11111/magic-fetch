import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_fetch_app/core/local_music_scanner.dart';

void main() {
  test('parseLocalMusicName 解析“歌手 - 歌名 [来源]”命名', () {
    expect(
      parseLocalMusicName('周杰伦 - 晴天 [网易云音乐].mp3'),
      (title: '晴天', artist: '周杰伦'),
    );
    expect(
      parseLocalMusicName('测试UP主 - 测试视频 [B站].m4a'),
      (title: '测试视频', artist: '测试UP主'),
    );
    expect(parseLocalMusicName('单曲名.flac'), (title: '单曲名', artist: ''));
    expect(
      parseLocalMusicName('a - b - c [X].ogg'),
      (title: 'b - c', artist: 'a'),
    );
  });

  test('IoLocalMusicScanner 只列出音频文件并按修改时间倒序', () async {
    final dir = await Directory.systemTemp.createTemp('mf-local-scan-');
    addTearDown(() => dir.delete(recursive: true));
    final base = '${dir.path}/';
    File('${base}older.mp3')
      ..writeAsBytesSync([1, 2, 3])
      ..setLastModifiedSync(DateTime(2026, 1, 1));
    File('$base歌手 - 新歌 [B站].m4a')
      ..writeAsBytesSync([1, 2, 3, 4])
      ..setLastModifiedSync(DateTime(2026, 6, 1));
    File('${base}notes.txt').writeAsStringSync('x');
    File('${base}song.mp3.part').writeAsBytesSync([1]);
    Directory('${base}sub').createSync();

    final files = await const IoLocalMusicScanner().scan(dir.path);
    expect(files.map((file) => file.name).toList(), [
      '歌手 - 新歌 [B站].m4a',
      'older.mp3',
    ]);
    expect(files.first.extension, 'm4a');
    expect(files.first.sizeBytes, 4);
    expect(files.first.parsedName.title, '新歌');
    expect(files.first.parsedName.artist, '歌手');

    expect(await const IoLocalMusicScanner().scan('${base}missing'), isEmpty);
  });
}
