import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_fetch_app/core/folder_opener.dart';

void main() {
  test('目录或文件不存在时返回 false', () async {
    final missing =
        '${Directory.systemTemp.path}${Platform.pathSeparator}music-fetch-missing-${DateTime.now().microsecondsSinceEpoch}';
    const opener = WindowsFolderOpener();
    expect(await opener.openDirectory(missing), isFalse);
    expect(await opener.revealFile(missing), isFalse);
  });
}
