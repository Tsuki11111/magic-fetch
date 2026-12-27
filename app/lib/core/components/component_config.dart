/// 组件安装的运行时配置：`runtime.json` 读写、目录校验（盘符类型/空间/可写/归属标记）、安装凭据模型。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// 安装根目录归属标记文件名；非空目录没有该标记时拒绝作为组件安装目录。
const String toolsMarkerFileName = '.magic-fetch-tools.json';

class RuntimeConfig {
  const RuntimeConfig({
    this.toolsDir,
    this.mirrorPrefix,
    this.managedFfmpeg,
    this.managedFfprobe,
  });

  /// 自定义安装根（绝对路径）；null 表示默认 `<data_dir>\tools`。
  final String? toolsDir;

  /// 镜像前缀（规范化后以 `/` 结尾）；null 表示仅用主下载地址。
  final String? mirrorPrefix;

  /// 托管 ffmpeg / ffprobe 可执行文件绝对路径；null 表示未安装托管 ffmpeg。
  final String? managedFfmpeg;
  final String? managedFfprobe;
}

/// `<data_dir>\runtime.json` 读写；损坏或不可读视为空配置。
class RuntimeConfigStore {
  RuntimeConfigStore(this.dataDir);

  final String dataDir;

  String get filePath => '$dataDir\\runtime.json';

  Future<RuntimeConfig> load() async {
    try {
      final file = File(filePath);
      if (!await file.exists()) return const RuntimeConfig();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const RuntimeConfig();
      String? readString(String key) {
        final value = decoded[key];
        return value is String && value.isNotEmpty ? value : null;
      }

      return RuntimeConfig(
        toolsDir: readString('tools_dir'),
        mirrorPrefix: readString('mirror_prefix'),
        managedFfmpeg: readString('managed_ffmpeg'),
        managedFfprobe: readString('managed_ffprobe'),
      );
    } on Exception {
      return const RuntimeConfig();
    }
  }

  Future<void> save(RuntimeConfig config) async {
    await Directory(dataDir).create(recursive: true);
    final payload = <String, Object?>{
      'tools_dir': config.toolsDir,
      'mirror_prefix': config.mirrorPrefix,
      'managed_ffmpeg': config.managedFfmpeg,
      'managed_ffprobe': config.managedFfprobe,
    };
    final tmp = File('$filePath.tmp');
    await tmp.writeAsString(jsonEncode(payload), flush: true);
    final target = File(filePath);
    if (await target.exists()) await target.delete();
    await tmp.rename(filePath);
  }
}

/// `<root>\ffmpeg\installed.json` 与 `<exe_dir>\sidecar\installed.json` 的安装凭据。
class InstalledCredential {
  const InstalledCredential({
    required this.component,
    required this.version,
    required this.sha256,
    required this.sizeBytes,
    required this.installedAt,
    required this.sourceUrl,
    required this.installRoot,
  });

  final String component;
  final String version;
  final String sha256;
  final int sizeBytes;
  final String installedAt;
  final String sourceUrl;

  /// 组件安装根（ffmpeg 为 tools root，sidecar 为应用目录下的 sidecar 目录）。
  final String installRoot;

  Map<String, Object?> toJson() => {
    'component': component,
    'version': version,
    'sha256': sha256,
    'sizeBytes': sizeBytes,
    'installedAt': installedAt,
    'sourceUrl': sourceUrl,
    'installRoot': installRoot,
  };

  static InstalledCredential? tryParse(Object? decoded) {
    if (decoded is! Map) return null;
    final component = decoded['component'];
    final version = decoded['version'];
    final sha256 = decoded['sha256'];
    final sizeBytes = decoded['sizeBytes'];
    final installedAt = decoded['installedAt'];
    final sourceUrl = decoded['sourceUrl'];
    final installRoot = decoded['installRoot'];
    if (component is! String ||
        version is! String ||
        sha256 is! String ||
        sizeBytes is! num ||
        installedAt is! String ||
        sourceUrl is! String ||
        installRoot is! String) {
      return null;
    }
    return InstalledCredential(
      component: component,
      version: version,
      sha256: sha256,
      sizeBytes: sizeBytes.toInt(),
      installedAt: installedAt,
      sourceUrl: sourceUrl,
      installRoot: installRoot,
    );
  }

  InstalledCredential withInstallRoot(String root) => InstalledCredential(
    component: component,
    version: version,
    sha256: sha256,
    sizeBytes: sizeBytes,
    installedAt: installedAt,
    sourceUrl: sourceUrl,
    installRoot: root,
  );
}

/// 磁盘探测抽象：生产用 `dart:ffi` 调 kernel32，测试可注入假实现。
abstract class DiskProbe {
  /// 是否本地固定磁盘（Windows `DRIVE_FIXED`）。
  bool isFixedDrive(String path);

  /// 路径所在卷的可用空间（字节）；无法获取返回 0。
  int freeBytes(String path);

  /// 实际写入探测文件校验目录可写；目录不存在时尝试创建。
  bool probeWritable(String directory);
}

typedef _GetDriveTypeWNative = Uint32 Function(Pointer<Utf16> rootPathName);
typedef _GetDriveTypeWDart = int Function(Pointer<Utf16> rootPathName);
typedef _GetDiskFreeSpaceExWNative =
    Int32 Function(
      Pointer<Utf16> directoryName,
      Pointer<Uint64> freeBytesAvailable,
      Pointer<Uint64> totalBytes,
      Pointer<Uint64> totalFreeBytes,
    );
typedef _GetDiskFreeSpaceExWDart =
    int Function(
      Pointer<Utf16> directoryName,
      Pointer<Uint64> freeBytesAvailable,
      Pointer<Uint64> totalBytes,
      Pointer<Uint64> totalFreeBytes,
    );

/// Windows 实现：`GetDriveTypeW` 判断固定磁盘，`GetDiskFreeSpaceExW` 取可用空间。
class WindowsDiskProbe implements DiskProbe {
  WindowsDiskProbe() {
    if (!Platform.isWindows) return;
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    _getDriveType = kernel32
        .lookupFunction<_GetDriveTypeWNative, _GetDriveTypeWDart>('GetDriveTypeW');
    _getFreeSpaceEx = kernel32
        .lookupFunction<_GetDiskFreeSpaceExWNative, _GetDiskFreeSpaceExWDart>(
          'GetDiskFreeSpaceExW',
        );
  }

  static const int _driveFixed = 3;

  _GetDriveTypeWDart? _getDriveType;
  _GetDiskFreeSpaceExWDart? _getFreeSpaceEx;

  @override
  bool isFixedDrive(String path) {
    final getDriveType = _getDriveType;
    final root = driveRootOf(path);
    if (getDriveType == null || root == null) return false;
    final ptr = root.toNativeUtf16();
    try {
      return getDriveType(ptr) == _driveFixed;
    } finally {
      malloc.free(ptr);
    }
  }

  @override
  int freeBytes(String path) {
    final getFreeSpaceEx = _getFreeSpaceEx;
    if (getFreeSpaceEx == null) return 0;
    final target = driveRootOf(path) ?? path.replaceAll('/', '\\');
    final targetPtr = target.toNativeUtf16();
    final free = calloc<Uint64>();
    final total = calloc<Uint64>();
    final totalFree = calloc<Uint64>();
    try {
      final ok = getFreeSpaceEx(targetPtr, free, total, totalFree);
      return ok == 0 ? 0 : free.value;
    } finally {
      malloc.free(targetPtr);
      calloc.free(free);
      calloc.free(total);
      calloc.free(totalFree);
    }
  }

  @override
  bool probeWritable(String directory) {
    try {
      final dir = Directory(directory);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final probe = File(
        '$directory\\.magic-fetch-write-probe-${DateTime.now().microsecondsSinceEpoch}',
      );
      probe.writeAsStringSync('ok', flush: true);
      probe.deleteSync();
      return true;
    } on FileSystemException {
      return false;
    }
  }
}

/// 取路径的盘符根（`C:\`）；UNC、相对路径返回 null。
String? driveRootOf(String path) {
  final normalized = path.replaceAll('/', '\\');
  final match = RegExp(r'^([A-Za-z]):\\').firstMatch(normalized);
  if (match == null) return null;
  return '${match.group(1)!.toUpperCase()}:\\';
}

bool isSameDrive(String a, String b) {
  final rootA = driveRootOf(a);
  final rootB = driveRootOf(b);
  return rootA != null && rootB != null && rootA.toLowerCase() == rootB.toLowerCase();
}

/// 校验安装根目录格式（不做磁盘访问）；通过返回 null。
String? validateRootSyntax(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return '请选择安装目录';
  if (trimmed.runes.any((r) => r < 0x20 || r == 0x7f)) return '安装目录包含非法字符';
  final normalized = trimmed.replaceAll('/', '\\');
  if (normalized.startsWith('\\\\')) return '请选择本地固定磁盘目录（不支持网络路径）';
  if (!RegExp(r'^[A-Za-z]:\\').hasMatch(normalized)) {
    return '安装目录必须是绝对路径（例如 D:\\magic-fetch-tools）';
  }
  for (final segment in normalized.substring(3).split('\\')) {
    if (segment == '..') return '安装目录不能包含 ..';
  }
  return null;
}

/// 规范化安装根目录为 `X:\a\b` 形式；调用前需先通过 [validateRootSyntax]。
String normalizeRootPath(String rawPath) {
  final trimmed = rawPath.trim().replaceAll('/', '\\');
  final drive = trimmed.substring(0, 1).toUpperCase();
  final segments = trimmed
      .substring(3)
      .split('\\')
      .where((segment) => segment.isNotEmpty && segment != '.')
      .toList();
  return segments.isEmpty ? '$drive:\\' : '$drive:\\${segments.join('\\')}';
}

String _stripTrailingSeparators(String path) =>
    path.replaceAll('/', '\\').replaceAll(RegExp(r'\\+$'), '').toLowerCase();

/// [child] 是否位于 [root] 之内（含 root 本身）；用于确认迁移/清理目标不越界。
bool isPathWithin(String root, String child) {
  final r = _stripTrailingSeparators(root);
  final c = _stripTrailingSeparators(child);
  return c == r || c.startsWith('$r\\');
}

/// 字节数转为 MB 文案（如 `196.4 MB`）。
String formatMegabytes(int bytes) {
  final mb = bytes / 1024 / 1024;
  if (mb >= 100) return '${mb.round()} MB';
  return '${mb.toStringAsFixed(1)} MB';
}

/// 校验自定义安装根目录；通过返回 null，否则返回中文错误。
Future<String?> validateToolsRoot(
  String rawPath, {
  required int requiredBytes,
  required DiskProbe diskProbe,
}) async {
  final syntaxError = validateRootSyntax(rawPath);
  if (syntaxError != null) return syntaxError;
  final root = normalizeRootPath(rawPath);
  if (!diskProbe.isFixedDrive(root)) {
    return '请选择本地固定磁盘目录（不支持网络位置或可移动磁盘）';
  }
  final dir = Directory(root);
  if (await dir.exists()) {
    try {
      final entries = await dir.list(followLinks: false).toList();
      if (entries.isNotEmpty) {
        final marker = File('$root\\$toolsMarkerFileName');
        if (!await marker.exists()) return '请选择空目录或之前的组件目录';
      }
    } on FileSystemException {
      return '无法访问所选目录，请检查权限';
    }
  }
  final free = diskProbe.freeBytes(root);
  if (requiredBytes > 0 && free < requiredBytes) {
    return '所选目录剩余空间不足（需要至少 ${formatMegabytes(requiredBytes)}）';
  }
  if (!diskProbe.probeWritable(root)) {
    return '所选目录不可写，请检查权限或选择其他目录';
  }
  return null;
}

/// 写入安装根归属标记（已存在时不覆盖）。
Future<void> ensureToolsMarker(String root) async {
  final marker = File('$root\\$toolsMarkerFileName');
  if (await marker.exists()) return;
  await Directory(root).create(recursive: true);
  await marker.writeAsString(jsonEncode({'managed': true}), flush: true);
}
