/// 组件包解压与安装：成员白名单、路径安全校验、解压大小上限、冒烟测试、原子切换与回滚。
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';

import 'component_config.dart';
import 'component_manifest.dart';

class ComponentInstallException implements Exception {
  ComponentInstallException(this.message);

  final String message;

  @override
  String toString() => message;
}

typedef InstallProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// 解压安装组件包。
///
/// 默认在后台 isolate 执行解压与冒烟（ffmpeg 套件约 300MB，避免阻塞界面）；
/// 注入 [smokeRunner] 或 `runInIsolate: false` 时在当前 isolate 同步执行（测试用）。
class ComponentInstaller {
  ComponentInstaller({
    this._smokeRunner,
    this.smokeTimeout = const Duration(seconds: 10),
    this.runInIsolate = true,
  });

  final InstallProcessRunner? _smokeRunner;
  final Duration smokeTimeout;
  final bool runInIsolate;

  /// 把 [archivePath] 解压安装到 [targetDir]；临时目录与旧目录备份位于同盘的 [workDir]。
  ///
  /// 成功返回后旧目录已删除；失败抛 [ComponentInstallException]，已安装的旧目录保持可用。
  Future<void> install({
    required ComponentSpec spec,
    required String archivePath,
    required String targetDir,
    required String workDir,
  }) async {
    final request = <String, Object?>{
      'componentId': spec.id,
      'archivePath': archivePath,
      'targetDir': targetDir,
      'workDir': workDir,
      'exactMembers': spec.exactMembers,
      'requiredFiles': spec.requiredFiles,
      'installedBytes': spec.installedBytes,
      'smokeTimeoutMs': smokeTimeout.inMilliseconds,
    };
    final runner = _smokeRunner;
    if (runInIsolate && runner == null) {
      await Isolate.run(() => _installEntry(request, null));
    } else {
      await _installEntry(request, runner ?? _defaultSmokeRunner);
    }
  }
}

Future<ProcessResult> _defaultSmokeRunner(
  String executable,
  List<String> arguments,
) {
  return Process.run(
    executable,
    arguments,
    stdoutEncoding: systemEncoding,
    stderrEncoding: systemEncoding,
  );
}

Future<void> _installEntry(
  Map<String, Object?> request,
  InstallProcessRunner? runner,
) async {
  final componentId = request['componentId'] as String;
  final archivePath = request['archivePath'] as String;
  final targetDir = request['targetDir'] as String;
  final workDir = request['workDir'] as String;
  final exactMembers = (request['exactMembers'] as List?)?.cast<String>();
  final requiredFiles = (request['requiredFiles'] as List).cast<String>();
  final installedBytes = request['installedBytes'] as int;
  final smokeTimeout = Duration(milliseconds: request['smokeTimeoutMs'] as int);
  final smokeRunner = runner ?? _defaultSmokeRunner;
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final tempDir = '$workDir\\.mf-$componentId.extracting-$stamp';
  final oldDir = '$workDir\\.mf-$componentId.old-$stamp';
  final target = Directory(targetDir);
  final old = Directory(oldDir);
  var movedOld = false;
  var placedNew = false;
  try {
    await Directory(workDir).create(recursive: true);
    await Directory(tempDir).create(recursive: true);
    _extractArchive(
      archivePath: archivePath,
      tempDir: tempDir,
      exactMembers: exactMembers,
      requiredFiles: requiredFiles,
      installedBytes: installedBytes,
    );
    if (componentId == ComponentId.ffmpeg) {
      await _smokeCheck(tempDir, smokeRunner, smokeTimeout);
    }
    final parent = target.parent;
    if (!await parent.exists()) await parent.create(recursive: true);
    if (await target.exists()) {
      await target.rename(oldDir);
      movedOld = true;
    }
    await Directory(tempDir).rename(targetDir);
    placedNew = true;
    if (movedOld) {
      movedOld = false;
      try {
        await old.delete(recursive: true);
      } on FileSystemException {
        // 旧目录删除失败留待下次启动清理
      }
    }
  } on ComponentInstallException {
    rethrow;
  } on FileSystemException catch (e) {
    if (componentId == ComponentId.sidecar) {
      throw ComponentInstallException('应用目录不可写，请重新解压绿色包');
    }
    throw ComponentInstallException('安装失败：${e.osError?.message ?? e.message}');
  } finally {
    if (!placedNew) {
      if (movedOld) {
        try {
          await old.rename(targetDir);
          movedOld = false;
        } on FileSystemException {
          // 回滚失败时不删除旧目录，避免丢失已安装版本
        }
      }
      try {
        if (await Directory(tempDir).exists()) {
          await Directory(tempDir).delete(recursive: true);
        }
      } on FileSystemException {
        // 清理失败留待下次启动清理
      }
    }
  }
}

void _extractArchive({
  required String archivePath,
  required String tempDir,
  required List<String>? exactMembers,
  required List<String> requiredFiles,
  required int installedBytes,
}) {
  InputFileStream? input;
  try {
    input = InputFileStream(archivePath);
    final archive = ZipDecoder().decodeStream(input, verify: true);
    final seen = <String>{};
    final entries = <(String, ArchiveFile)>[];
    var declaredTotal = 0;
    for (final entry in archive.files) {
      final rawName = entry.name;
      final directoryName = rawName.endsWith('/') || rawName.endsWith('\\');
      // 目录项不落盘，但同样要做路径安全校验（拒绝 `../` 目录项等）。
      final name = _validateEntryName(
        directoryName && rawName.isNotEmpty
            ? rawName.substring(0, rawName.length - 1)
            : rawName,
      );
      if (entry.isDirectory) continue;
      if (!entry.isFile || entry.isSymbolicLink) {
        throw ComponentInstallException('组件包包含不支持的文件类型');
      }
      final fileType = entry.mode & 0xF000;
      if (fileType != 0 && fileType != 0x8000) {
        throw ComponentInstallException('组件包包含不支持的文件类型');
      }
      if (!seen.add(name)) {
        throw ComponentInstallException('组件包包含重复文件：$name');
      }
      // 中央目录声明大小累计校验 + archive 解码按声明大小限流，配合下载阶段 SHA-256，
      // 解压写入量不会超过 installedBytes（防 zip bomb）。
      declaredTotal += entry.size;
      if (declaredTotal > installedBytes) {
        throw ComponentInstallException('组件包解压后超出预期大小，已中止安装');
      }
      entries.add((name, entry));
    }
    if (entries.isEmpty) throw ComponentInstallException('组件包为空');
    if (exactMembers != null) {
      final expected = exactMembers.map(_validateEntryName).toSet();
      if (seen.length != expected.length || !seen.containsAll(expected)) {
        throw ComponentInstallException('组件包内容与清单不一致');
      }
    }
    final tempRoot = Directory(tempDir).absolute.path;
    for (final (name, entry) in entries) {
      final destPath =
          '$tempRoot${Platform.pathSeparator}${name.replaceAll('/', Platform.pathSeparator)}';
      if (!isPathWithin(tempRoot, destPath)) {
        throw ComponentInstallException('组件包包含非法路径：${entry.name}');
      }
      final destFile = File(destPath);
      destFile.parent.createSync(recursive: true);
      final output = OutputFileStream(destPath);
      try {
        entry.writeContent(output);
      } finally {
        output.closeSync();
      }
      if (output.length != entry.size) {
        throw ComponentInstallException('组件包内容与声明大小不一致');
      }
    }
    for (final required in requiredFiles) {
      final rel = _validateEntryName(required);
      final path =
          '$tempRoot${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}';
      if (!File(path).existsSync()) {
        throw ComponentInstallException('组件包缺少必要文件：$rel');
      }
    }
  } on ComponentInstallException {
    rethrow;
  } on ArchiveException catch (e) {
    throw ComponentInstallException('组件包格式无效：${e.message}');
  } on FileSystemException catch (e) {
    throw ComponentInstallException('解压组件包失败：${e.osError?.message ?? e.message}');
  } finally {
    input?.closeSync();
  }
}

/// 校验单个成员名：统一 `/`，拒绝绝对路径、盘符、`..` 段、空段、控制字符。
String _validateEntryName(String raw) {
  if (raw.isEmpty) throw ComponentInstallException('组件包包含空文件名');
  for (final code in raw.codeUnits) {
    if (code < 0x20 || code == 0x7f) {
      throw ComponentInstallException('组件包包含非法文件名');
    }
  }
  final unified = raw.replaceAll('\\', '/');
  if (unified.startsWith('/')) {
    throw ComponentInstallException('组件包包含绝对路径：$raw');
  }
  if (raw.contains(':')) {
    throw ComponentInstallException('组件包包含非法路径：$raw');
  }
  final cleaned = <String>[];
  for (final segment in unified.split('/')) {
    if (segment.isEmpty) {
      throw ComponentInstallException('组件包包含非法路径：$raw');
    }
    if (segment == '.') continue;
    if (segment == '..') {
      throw ComponentInstallException('组件包包含非法路径：$raw');
    }
    cleaned.add(segment);
  }
  if (cleaned.isEmpty) {
    throw ComponentInstallException('组件包包含非法路径：$raw');
  }
  return cleaned.join('/');
}

Future<void> _smokeCheck(
  String tempDir,
  InstallProcessRunner run,
  Duration timeout,
) async {
  final checks = <(String, String)>[
    ('$tempDir${Platform.pathSeparator}ffmpeg.exe', 'ffmpeg version'),
    ('$tempDir${Platform.pathSeparator}ffprobe.exe', 'ffprobe version'),
  ];
  for (final (executable, expected) in checks) {
    ProcessResult result;
    try {
      result = await run(executable, const ['-version']).timeout(timeout);
    } on TimeoutException {
      throw ComponentInstallException('组件安装校验未通过');
    } on Exception {
      throw ComponentInstallException('组件安装校验未通过');
    }
    final output = '${result.stdout}\n${result.stderr}';
    if (result.exitCode != 0 || !output.contains(expected)) {
      throw ComponentInstallException('组件安装校验未通过');
    }
  }
}
