/// 在系统文件管理器中打开目录或定位文件。
library;

import 'dart:io';

abstract class FolderOpener {
  /// 打开目录；目录不存在或打开失败返回 false。
  Future<bool> openDirectory(String path);

  /// 在文件管理器中定位并选中文件；文件不存在或打开失败返回 false。
  Future<bool> revealFile(String path);
}

class WindowsFolderOpener implements FolderOpener {
  const WindowsFolderOpener();

  @override
  Future<bool> openDirectory(String path) async {
    if (!Platform.isWindows || !await Directory(path).exists()) return false;
    return _startExplorer([path]);
  }

  @override
  Future<bool> revealFile(String path) async {
    if (!Platform.isWindows || !await File(path).exists()) return false;
    return _startExplorer(['/select,', path]);
  }

  Future<bool> _startExplorer(List<String> arguments) async {
    try {
      await Process.start(
        'explorer.exe',
        arguments,
        mode: ProcessStartMode.detached,
      );
      return true;
    } on ProcessException {
      return false;
    }
  }
}
