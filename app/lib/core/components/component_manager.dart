/// 运行环境组件管理器：状态检测、下载安装、重新校验、删除、改安装目录与迁移、日志。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_version.dart';
import '../folder_opener.dart';
import 'component_config.dart';
import 'component_downloader.dart';
import 'component_installer.dart';
import 'component_manifest.dart';
import 'component_manifest.g.dart';

enum ComponentPhase { idle, downloading, verifying, installing, migrating }

const Object _unset = Object();

class ComponentStatus {
  const ComponentStatus({
    required this.id,
    this.phase = ComponentPhase.idle,
    this.installed = false,
    this.versionMismatch = false,
    this.installedVersion,
    this.executablePath,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.error,
    this.sidecarVersion,
  });

  final String id;
  final ComponentPhase phase;
  final bool installed;

  /// sidecar 运行版本与 [appVersion] 不一致（需重新下载修复）。
  final bool versionMismatch;
  final String? installedVersion;
  final String? executablePath;
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final String? error;

  /// sidecar 当前运行版本（来自 `/api/health`，未运行为 null）。
  final String? sidecarVersion;

  bool get busy => phase != ComponentPhase.idle;

  double get fraction {
    if (totalBytes <= 0) return 0;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  ComponentStatus copyWith({
    ComponentPhase? phase,
    bool? installed,
    bool? versionMismatch,
    Object? installedVersion = _unset,
    Object? executablePath = _unset,
    int? receivedBytes,
    int? totalBytes,
    double? speedBytesPerSec,
    Object? error = _unset,
    Object? sidecarVersion = _unset,
  }) {
    return ComponentStatus(
      id: id,
      phase: phase ?? this.phase,
      installed: installed ?? this.installed,
      versionMismatch: versionMismatch ?? this.versionMismatch,
      installedVersion: identical(installedVersion, _unset)
          ? this.installedVersion
          : installedVersion as String?,
      executablePath: identical(executablePath, _unset)
          ? this.executablePath
          : executablePath as String?,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      error: identical(error, _unset) ? this.error : error as String?,
      sidecarVersion: identical(sidecarVersion, _unset)
          ? this.sidecarVersion
          : sidecarVersion as String?,
    );
  }
}

typedef SidecarVersionProvider = Future<String?> Function();

class ComponentManager extends ChangeNotifier {
  ComponentManager({
    required this.dataDir,
    required this.appDir,
    ComponentManifest? manifest,
    HttpClient Function()? httpClientFactory,
    this._smokeRunner,
    FolderOpener? folderOpener,
    DateTime Function()? now,
    DiskProbe? diskProbe,
    this._sidecarVersionProvider,
    this._retryDelays = const [Duration(seconds: 1), Duration(seconds: 2)],
    this._smokeTimeout = const Duration(seconds: 10),
    this._runInstallerInIsolate = true,
  }) : manifest = manifest ?? componentManifest,
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       folderOpener = folderOpener ?? const WindowsFolderOpener(),
       _now = now ?? DateTime.now,
       diskProbe = diskProbe ?? WindowsDiskProbe(),
       _configStore = RuntimeConfigStore(dataDir) {
    _statuses[ComponentId.ffmpeg] = const ComponentStatus(id: ComponentId.ffmpeg);
    _statuses[ComponentId.sidecar] = const ComponentStatus(id: ComponentId.sidecar);
  }

  final String dataDir;

  /// 应用目录（`magic-fetch.exe` 所在目录）；sidecar 修复包安装在 `<appDir>\sidecar\`。
  final String appDir;
  final ComponentManifest manifest;
  final FolderOpener folderOpener;
  final DiskProbe diskProbe;

  final HttpClient Function() _httpClientFactory;
  final InstallProcessRunner? _smokeRunner;
  final DateTime Function() _now;
  final SidecarVersionProvider? _sidecarVersionProvider;
  final List<Duration> _retryDelays;
  final Duration _smokeTimeout;
  final bool _runInstallerInIsolate;
  final RuntimeConfigStore _configStore;

  final Map<String, ComponentStatus> _statuses = {};
  final Stopwatch _progressClock = Stopwatch();
  RuntimeConfig _config = const RuntimeConfig();
  bool _busy = false;
  String? _activeId;
  CancelToken? _cancelToken;
  bool _initialized = false;
  bool _disposed = false;

  /// 组件安装/删除/迁移成功后回调（AppController 用来刷新视频工具状态）。
  ValueChanged<String>? onChanged;

  RuntimeConfig get config => _config;
  bool get initialized => _initialized;

  /// 同一时刻只允许一个组件操作。
  bool get busy => _busy;
  String? get activeId => _activeId;

  String get defaultToolsRoot => '$dataDir\\tools';
  String get toolsRoot => _config.toolsDir ?? defaultToolsRoot;
  bool get isCustomRoot => _config.toolsDir != null;
  String get stagingDir => '$toolsRoot\\.staging';
  String get ffmpegRoot => '$toolsRoot\\ffmpeg';
  String get sidecarDir => '$appDir\\sidecar';
  String get sidecarExePath => '$sidecarDir\\magic-fetch-server.exe';
  String get mirrorPrefix => _config.mirrorPrefix ?? '';

  ComponentStatus statusOf(String id) =>
      _statuses[id] ?? ComponentStatus(id: id);
  ComponentStatus get ffmpeg => statusOf(ComponentId.ffmpeg);
  ComponentStatus get sidecar => statusOf(ComponentId.sidecar);
  ComponentSpec? specFor(String id) => manifest.lookup(id);
  bool hasSpec(String id) => manifest.lookup(id) != null;
  bool get missingManifest => manifest.specs.isEmpty;

  /// 读取 `runtime.json`、清理上次中断遗留的临时文件并检测组件状态。
  Future<void> init() async {
    _config = await _configStore.load();
    await _cleanupLeftovers();
    await _refreshAll();
    _initialized = true;
    _notify();
  }

  /// 重新检测两个组件状态（不执行清理）。
  Future<void> refresh() async {
    if (_busy) return;
    await _refreshAll();
    _notify();
  }

  /// 仅重新检测 sidecar（sidecar 就绪后调用以获取运行版本）。
  Future<void> refreshSidecar() async {
    if (_busy) return;
    await _refreshComponentStatus(ComponentId.sidecar);
    _notify();
  }

  /// 下载并安装组件；成功返回 true（成功后 state.error 为 null）。
  Future<bool> install(String id) async {
    if (_busy) return false;
    final spec = manifest.lookup(id);
    if (spec == null) {
      _statuses[id] = statusOf(id).copyWith(error: '当前版本未内置组件清单');
      _log(id, 'install', '失败', '当前版本未内置组件清单');
      _notify();
      return false;
    }
    _busy = true;
    _activeId = id;
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    final previousConfig = _config;
    _progressClock
      ..reset()
      ..start();
    _statuses[id] = statusOf(id).copyWith(
      phase: ComponentPhase.downloading,
      receivedBytes: 0,
      totalBytes: spec.sizeBytes,
      speedBytesPerSec: 0,
      error: null,
    );
    _notify();
    _log(id, 'install', '开始', null);
    String? partPath;
    try {
      final downloader = ComponentDownloader(
        clientFactory: _httpClientFactory,
        retryDelays: _retryDelays,
        now: _now,
      );
      final result = await downloader.download(
        spec: spec,
        stagingDir: stagingDir,
        mirrorPrefix: _config.mirrorPrefix,
        cancelToken: cancelToken,
        onProgress: (progress) {
          final current = statusOf(id);
          if (current.phase != ComponentPhase.downloading) return;
          _statuses[id] = current.copyWith(
            receivedBytes: progress.receivedBytes,
            totalBytes: progress.totalBytes,
            speedBytesPerSec: progress.speedBytesPerSec,
          );
          if (progress.receivedBytes >= progress.totalBytes ||
              _progressClock.elapsedMilliseconds >= 80) {
            _progressClock.reset();
            _notify();
          }
        },
      );
      partPath = result.partPath;
      _statuses[id] = statusOf(id).copyWith(
        phase: ComponentPhase.verifying,
        speedBytesPerSec: 0,
      );
      _notify();
      _statuses[id] = statusOf(id).copyWith(phase: ComponentPhase.installing);
      _notify();
      final targetDir = id == ComponentId.ffmpeg
          ? '$ffmpegRoot\\${spec.version}'
          : sidecarDir;
      final workDir = id == ComponentId.ffmpeg ? ffmpegRoot : appDir;
      final installer = ComponentInstaller(
        smokeRunner: _smokeRunner,
        smokeTimeout: _smokeTimeout,
        runInIsolate: _runInstallerInIsolate,
      );
      await installer.install(
        spec: spec,
        archivePath: partPath,
        targetDir: targetDir,
        workDir: workDir,
      );
      final credentialPath = id == ComponentId.ffmpeg
          ? '$ffmpegRoot\\installed.json'
          : '$sidecarDir\\installed.json';
      await _writeCredential(
        credentialPath,
        InstalledCredential(
          component: id,
          version: spec.version,
          sha256: spec.sha256,
          sizeBytes: spec.sizeBytes,
          installedAt: _now().toUtc().toIso8601String(),
          sourceUrl: result.sourceUrl,
          installRoot: id == ComponentId.ffmpeg ? toolsRoot : sidecarDir,
        ),
      );
      if (id == ComponentId.ffmpeg) {
        await ensureToolsMarker(toolsRoot);
        _config = RuntimeConfig(
          toolsDir: _config.toolsDir,
          mirrorPrefix: _config.mirrorPrefix,
          managedFfmpeg: '$targetDir\\ffmpeg.exe',
          managedFfprobe: '$targetDir\\ffprobe.exe',
        );
        await _configStore.save(_config);
      }
      await _deleteFileQuietly(partPath);
      partPath = null;
      await _refreshComponentStatus(id);
      _statuses[id] = statusOf(id).copyWith(
        phase: ComponentPhase.idle,
        receivedBytes: 0,
        speedBytesPerSec: 0,
        error: null,
      );
      _log(id, 'install', '成功', null);
      _releaseOperation();
      _notify();
      onChanged?.call(id);
      return true;
    } on DownloadCancelled {
      _log(id, 'install', '已取消', null);
      await _deleteFileQuietly(partPath);
      await _refreshComponentStatus(id);
      _statuses[id] = statusOf(id).copyWith(
        phase: ComponentPhase.idle,
        receivedBytes: 0,
        speedBytesPerSec: 0,
        error: null,
      );
      _releaseOperation();
      _notify();
      return false;
    } on DownloadException catch (e) {
      _config = previousConfig;
      return _failInstall(id, e.message);
    } on ComponentInstallException catch (e) {
      _config = previousConfig;
      return _failInstall(id, e.message);
    } on FileSystemException catch (e) {
      _config = previousConfig;
      return _failInstall(id, '安装失败：${e.osError?.message ?? e.message}');
    } finally {
      await _deleteFileQuietly(partPath);
      if (_busy && _activeId == id) {
        _releaseOperation();
        _notify();
      }
    }
  }

  Future<bool> _failInstall(String id, String message) async {
    _log(id, 'install', '失败', message);
    await _deleteStagingParts();
    await _refreshComponentStatus(id);
    _statuses[id] = statusOf(id).copyWith(
      phase: ComponentPhase.idle,
      receivedBytes: 0,
      speedBytesPerSec: 0,
      error: message,
    );
    _releaseOperation();
    _notify();
    return false;
  }

  /// 重新校验已安装组件；通过返回 true。
  Future<bool> verify(String id) async {
    if (_busy) return false;
    if (manifest.lookup(id) == null) return false;
    _busy = true;
    _activeId = id;
    _notify();
    try {
      if (id == ComponentId.ffmpeg) {
        _statuses[id] = statusOf(id).copyWith(
          phase: ComponentPhase.verifying,
          error: null,
        );
        _notify();
        final ok = await _refreshFfmpeg(deep: true);
        _statuses[id] = statusOf(id).copyWith(
          phase: ComponentPhase.idle,
          error: ok ? null : '组件文件缺失或已损坏，请重新安装',
        );
        _log(id, 'verify', ok ? '通过' : '失败', ok ? null : '组件文件缺失或已损坏');
        return ok;
      }
      await _refreshSidecar();
      final state = statusOf(id);
      final ok = state.installed && !state.versionMismatch;
      _statuses[id] = state.copyWith(
        error: ok ? null : 'sidecar 缺失或版本不匹配，请重新下载',
      );
      _log(id, 'verify', ok ? '通过' : '失败', ok ? null : 'sidecar 缺失或版本不匹配');
      return ok;
    } finally {
      _releaseOperation();
      _notify();
    }
  }

  /// 删除托管的 ffmpeg 套件（仅 ffmpeg）；成功返回 null，失败返回中文错误。
  Future<String?> remove(String id) async {
    if (id != ComponentId.ffmpeg) return '仅支持删除 ffmpeg 套件';
    if (_busy) return '正在执行其他组件操作，请稍后再试';
    _busy = true;
    _activeId = id;
    final previousConfig = _config;
    _notify();
    try {
      final dir = Directory(ffmpegRoot);
      if (await dir.exists()) await dir.delete(recursive: true);
      _config = RuntimeConfig(
        toolsDir: _config.toolsDir,
        mirrorPrefix: _config.mirrorPrefix,
        managedFfmpeg: null,
        managedFfprobe: null,
      );
      await _configStore.save(_config);
      await _deleteStagingParts();
      await _refreshFfmpeg();
      _statuses[id] = statusOf(id).copyWith(error: null);
      _log(id, 'remove', '成功', null);
      _releaseOperation();
      _notify();
      onChanged?.call(id);
      return null;
    } on FileSystemException catch (e) {
      _config = previousConfig;
      final message = '删除失败：${e.osError?.message ?? e.message}';
      _log(id, 'remove', '失败', message);
      _statuses[id] = statusOf(id).copyWith(error: message);
      _releaseOperation();
      _notify();
      return message;
    }
  }

  /// 校验自定义安装根目录；通过返回 null。
  Future<String?> validateRoot(String rawPath) {
    final spec = manifest.lookup(ComponentId.ffmpeg);
    final required = spec == null ? 0 : spec.sizeBytes + spec.installedBytes;
    return validateToolsRoot(
      rawPath,
      requiredBytes: required,
      diskProbe: diskProbe,
    );
  }

  /// 更改安装目录（ffmpeg 已安装时迁移）；成功返回 null，失败返回中文错误且保持旧设置。
  Future<String?> changeRoot(String newRoot) async {
    if (_busy) return '正在执行其他组件操作，请稍后再试';
    final syntaxError = validateRootSyntax(newRoot);
    if (syntaxError != null) return syntaxError;
    final root = normalizeRootPath(newRoot);
    final oldRoot = toolsRoot;
    if (root.toLowerCase() == oldRoot.toLowerCase()) return null;
    final validationError = await validateRoot(root);
    if (validationError != null) return validationError;
    _busy = true;
    _activeId = ComponentId.ffmpeg;
    _statuses[ComponentId.ffmpeg] = statusOf(
      ComponentId.ffmpeg,
    ).copyWith(phase: ComponentPhase.migrating, error: null);
    _notify();
    final previousConfig = _config;
    final oldStatus = statusOf(ComponentId.ffmpeg);
    final oldFfmpegDir = '$oldRoot\\ffmpeg';
    final newFfmpegDir = '$root\\ffmpeg';
    final shouldMigrate = oldStatus.installed;
    var migrated = false;
    try {
      await ensureToolsMarker(root);
      if (shouldMigrate && await Directory(oldFfmpegDir).exists()) {
        if (isSameDrive(oldRoot, root)) {
          await Directory(oldFfmpegDir).rename(newFfmpegDir);
          migrated = true;
        } else {
          await _copyDirectory(Directory(oldFfmpegDir), Directory(newFfmpegDir));
          if (!await _verifyMigratedDirectory(newFfmpegDir)) {
            await _deleteDirectoryQuietly(newFfmpegDir);
            throw const FileSystemException('迁移后的文件校验失败');
          }
          try {
            await Directory(oldFfmpegDir).delete(recursive: true);
          } on FileSystemException {
            await _deleteDirectoryQuietly(newFfmpegDir);
            rethrow;
          }
          migrated = true;
        }
      }
      final version = oldStatus.installedVersion;
      final newVersionDir = version == null ? null : '$newFfmpegDir\\$version';
      _config = RuntimeConfig(
        toolsDir: root,
        mirrorPrefix: _config.mirrorPrefix,
        managedFfmpeg: migrated && newVersionDir != null
            ? '$newVersionDir\\ffmpeg.exe'
            : null,
        managedFfprobe: migrated && newVersionDir != null
            ? '$newVersionDir\\ffprobe.exe'
            : null,
      );
      await _configStore.save(_config);
      if (migrated) {
        final credPath = '$newFfmpegDir\\installed.json';
        final credential = await _readCredential(credPath);
        if (credential != null) {
          await _writeCredential(credPath, credential.withInstallRoot(root));
        }
      }
      await _refreshFfmpeg();
      _statuses[ComponentId.ffmpeg] = statusOf(
        ComponentId.ffmpeg,
      ).copyWith(phase: ComponentPhase.idle, error: null);
      _log(ComponentId.ffmpeg, 'migrate', '成功', 'from=$oldRoot to=$root');
      _releaseOperation();
      _notify();
      onChanged?.call(ComponentId.ffmpeg);
      return null;
    } on FileSystemException catch (e) {
      _config = previousConfig;
      final message = '迁移失败：${e.osError?.message ?? e.message}';
      _log(ComponentId.ffmpeg, 'migrate', '失败', message);
      if (shouldMigrate && !migrated) {
        await _deleteDirectoryQuietly(newFfmpegDir);
      } else if (migrated) {
        await _rollbackMigration(newFfmpegDir, oldFfmpegDir);
      }
      await _refreshFfmpeg();
      _statuses[ComponentId.ffmpeg] = statusOf(
        ComponentId.ffmpeg,
      ).copyWith(phase: ComponentPhase.idle, error: null);
      _releaseOperation();
      _notify();
      return message;
    } finally {
      if (_busy && _activeId == ComponentId.ffmpeg) {
        _releaseOperation();
        _notify();
      }
    }
  }

  /// 设置/清除下载镜像前缀；通过返回 null，否则返回中文错误。
  Future<String?> setMirrorPrefix(String raw) async {
    final trimmed = raw.trim();
    String? next;
    if (trimmed.isNotEmpty) {
      final error = validateMirrorPrefix(trimmed);
      if (error != null) return error;
      next = normalizeMirrorPrefix(trimmed);
    }
    final previousConfig = _config;
    _config = RuntimeConfig(
      toolsDir: _config.toolsDir,
      mirrorPrefix: next,
      managedFfmpeg: _config.managedFfmpeg,
      managedFfprobe: _config.managedFfprobe,
    );
    try {
      await _configStore.save(_config);
    } on FileSystemException catch (e) {
      _config = previousConfig;
      return '保存镜像设置失败：${e.osError?.message ?? e.message}';
    }
    _notify();
    return null;
  }

  /// 取消正在进行的下载（仅下载阶段可取消）。
  void cancel() {
    _cancelToken?.cancel();
  }

  void _releaseOperation() {
    _busy = false;
    _activeId = null;
    _cancelToken = null;
    _progressClock.stop();
  }

  Future<void> _refreshAll() async {
    await _refreshFfmpeg();
    await _refreshSidecar();
  }

  Future<void> _refreshComponentStatus(String id) async {
    if (id == ComponentId.ffmpeg) {
      await _refreshFfmpeg();
    } else {
      await _refreshSidecar();
    }
  }

  Future<bool> _refreshFfmpeg({bool deep = false}) async {
    final spec = manifest.lookup(ComponentId.ffmpeg);
    final requiredFiles =
        spec?.requiredFiles ?? const ['ffmpeg.exe', 'ffprobe.exe'];
    final credential = await _readCredential('$ffmpegRoot\\installed.json');
    var installed = false;
    String? version;
    String? executablePath;
    final versionSafe =
        credential != null &&
        RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(credential.version);
    if (credential != null &&
        credential.component == ComponentId.ffmpeg &&
        versionSafe) {
      final versionDir = '$ffmpegRoot\\${credential.version}';
      if (await Directory(versionDir).exists()) {
        var filesOk = true;
        for (final rel in requiredFiles) {
          final path = '$versionDir\\${rel.replaceAll('/', '\\')}';
          if (!await File(path).exists()) {
            filesOk = false;
            break;
          }
        }
        final matchesManifest =
            spec == null ||
            (credential.sha256 == spec.sha256 &&
                credential.version == spec.version);
        if (filesOk && matchesManifest) {
          installed = true;
          version = credential.version;
          executablePath = '$versionDir\\ffmpeg.exe';
          if (deep) {
            installed = await _runSmoke(executablePath);
            if (!installed) {
              version = null;
              executablePath = null;
            }
          }
        }
      }
    }
    final previous = statusOf(ComponentId.ffmpeg);
    _statuses[ComponentId.ffmpeg] = previous.copyWith(
      installed: installed,
      installedVersion: version,
      executablePath: executablePath,
    );
    return installed;
  }

  Future<void> _refreshSidecar() async {
    final exeExists = await File(sidecarExePath).exists();
    String? runningVersion;
    final provider = _sidecarVersionProvider;
    if (provider != null) {
      try {
        runningVersion = await provider();
      } on Exception {
        runningVersion = null;
      }
    }
    final mismatch =
        exeExists && runningVersion != null && runningVersion != appVersion;
    final previous = statusOf(ComponentId.sidecar);
    _statuses[ComponentId.sidecar] = previous.copyWith(
      installed: exeExists,
      versionMismatch: mismatch,
      installedVersion: exeExists ? appVersion : null,
      executablePath: exeExists ? sidecarExePath : null,
      sidecarVersion: runningVersion,
    );
  }

  Future<bool> _runSmoke(String ffmpegExe) async {
    final runner = _smokeRunner ?? _defaultSmokeRunner;
    final dir = File(ffmpegExe).parent.path;
    final checks = <(String, String)>[
      (ffmpegExe, 'ffmpeg version'),
      ('$dir\\ffprobe.exe', 'ffprobe version'),
    ];
    for (final (exe, expected) in checks) {
      try {
        final result = await runner(
          exe,
          const ['-version'],
        ).timeout(_smokeTimeout);
        final output = '${result.stdout}\n${result.stderr}';
        if (result.exitCode != 0 || !output.contains(expected)) return false;
      } on Exception {
        return false;
      }
    }
    return true;
  }

  Future<void> _cleanupLeftovers() async {
    Future<void> cleanPrefixed(String dir, String prefix) async {
      try {
        final directory = Directory(dir);
        if (!await directory.exists()) return;
        await for (final entity in directory.list(followLinks: false)) {
          final name = entity.path.split(RegExp(r'[\\/]')).last;
          if (!name.startsWith(prefix)) continue;
          if (entity is Directory) {
            await _deleteDirectoryQuietly(entity.path);
          } else if (entity is File) {
            await _deleteFileQuietly(entity.path);
          }
        }
      } on FileSystemException {
        // 清理失败不影响主流程
      }
    }

    await cleanPrefixed(ffmpegRoot, '.mf-ffmpeg.');
    await cleanPrefixed(appDir, '.mf-sidecar.');
    await _deleteStagingParts();
  }

  Future<void> _deleteStagingParts() async {
    try {
      final staging = Directory(stagingDir);
      if (!await staging.exists()) return;
      await for (final entity in staging.list(followLinks: false)) {
        final name = entity.path.split(RegExp(r'[\\/]')).last;
        if (entity is File && name.endsWith('.part')) {
          await _deleteFileQuietly(entity.path);
        }
      }
    } on FileSystemException {
      // 清理失败不影响主流程
    }
  }

  Future<void> _rollbackMigration(String newDir, String oldDir) async {
    try {
      if (await Directory(oldDir).exists()) return;
      try {
        await Directory(newDir).rename(oldDir);
      } on FileSystemException {
        await _copyDirectory(Directory(newDir), Directory(oldDir));
        await _deleteDirectoryQuietly(newDir);
      }
    } on FileSystemException {
      // 回滚尽力而为，保持数据可人工恢复
    }
  }

  Future<bool> _verifyMigratedDirectory(String ffmpegDir) async {
    final credential = await _readCredential('$ffmpegDir\\installed.json');
    if (credential == null) return false;
    final versionDir = '$ffmpegDir\\${credential.version}';
    if (!await Directory(versionDir).exists()) return false;
    final spec = manifest.lookup(ComponentId.ffmpeg);
    final requiredFiles =
        spec?.requiredFiles ?? const ['ffmpeg.exe', 'ffprobe.exe'];
    for (final rel in requiredFiles) {
      final path = '$versionDir\\${rel.replaceAll('/', '\\')}';
      if (!await File(path).exists()) return false;
    }
    return true;
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    await destination.create(recursive: true);
    await for (final entity in source.list(followLinks: false)) {
      final name = entity.path.split(RegExp(r'[\\/]')).last;
      final targetPath = '${destination.path}${Platform.pathSeparator}$name';
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(targetPath));
      } else if (entity is File) {
        await entity.copy(targetPath);
      }
    }
  }

  Future<InstalledCredential?> _readCredential(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return InstalledCredential.tryParse(jsonDecode(await file.readAsString()));
    } on Exception {
      return null;
    }
  }

  Future<void> _writeCredential(
    String path,
    InstalledCredential credential,
  ) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(credential.toJson()), flush: true);
  }

  Future<void> _deleteFileQuietly(String? path) async {
    if (path == null) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // 清理失败不覆盖主错误
    }
  }

  Future<void> _deleteDirectoryQuietly(String path) async {
    try {
      final dir = Directory(path);
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // 清理失败留待下次启动清理
    }
  }

  void _log(String component, String action, String result, String? error) {
    try {
      final dir = Directory('$dataDir\\logs');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final line =
          '${_now().toUtc().toIso8601String()} component=$component action=$action result=$result'
          '${error == null ? '' : ' error=${error.replaceAll(RegExp(r'[\r\n]+'), ' ')}'}';
      File(
        '$dataDir\\logs\\components.log',
      ).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      // 日志写入失败不影响组件操作
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelToken?.cancel();
    super.dispose();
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
