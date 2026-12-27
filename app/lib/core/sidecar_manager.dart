/// 本地 sidecar 进程管理：探测空闲端口、拉起 Python 服务、健康检查、退出清理。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

enum SidecarStatus { starting, ready, disconnected, failed }

class SidecarConfigException implements Exception {
  SidecarConfigException(this.message);

  final String message;
}

class SidecarStartSpec {
  const SidecarStartSpec({
    required this.executable,
    required this.arguments,
    this.workingDirectory,
    required this.environment,
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String> environment;
}

/// 把开发模式命令拆成 token，支持用双引号包住带空格的路径。
List<String> splitCommandLine(String commandLine) {
  final tokens = <String>[];
  final pattern = RegExp(r'"([^"]*)"|(\S+)');
  for (final match in pattern.allMatches(commandLine)) {
    tokens.add(match.group(1) ?? match.group(2)!);
  }
  return tokens;
}

String _defaultDir(String localName, String homeName) {
  final localAppData = Platform.environment['LOCALAPPDATA'];
  if (localAppData != null && localAppData.isNotEmpty) {
    return '$localAppData\\$localName';
  }
  final home = Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      Directory.systemTemp.path;
  return '$home\\$homeName';
}

String defaultDataDir() => _defaultDir('magic-fetch', '.magic-fetch');

String legacyDefaultDataDir() => _defaultDir('music-fetch', '.music-fetch');

/// 首次以 magic-fetch 启动时把旧版 music-fetch 数据目录迁移过来：
/// 目标已存在或无旧目录时不动作；优先原子重命名，失败则递归复制（失败清理半成品）。
bool migrateLegacyDataDir(String targetDir, String legacyDir) {
  final target = Directory(targetDir);
  if (target.existsSync()) return false;
  final legacy = Directory(legacyDir);
  if (!legacy.existsSync()) return false;
  try {
    legacy.renameSync(targetDir);
    return true;
  } on FileSystemException {
    try {
      _copyDirectorySync(legacy, target);
      return true;
    } on FileSystemException {
      try {
        if (target.existsSync()) target.deleteSync(recursive: true);
      } on FileSystemException {
        // 清理失败时保持旧目录原样
      }
      return false;
    }
  }
}

void _copyDirectorySync(Directory source, Directory destination) {
  destination.createSync(recursive: true);
  for (final entity in source.listSync(followLinks: false)) {
    final name = entity.path.split(RegExp(r'[\\/]')).last;
    final targetPath = '${destination.path}${Platform.pathSeparator}$name';
    if (entity is Directory) {
      _copyDirectorySync(entity, Directory(targetPath));
    } else if (entity is File) {
      entity.copySync(targetPath);
    }
  }
}

String? _envDataDir() {
  final value = Platform.environment['MAGIC_FETCH_DATA_DIR'] ??
      Platform.environment['MUSIC_FETCH_DATA_DIR'];
  return (value != null && value.isNotEmpty) ? value : null;
}

/// 数据目录：显式参数 > 环境变量 MAGIC_FETCH_DATA_DIR > 默认目录（magic-fetch）。
String _initialDataDir(String? explicit) {
  if (explicit != null && explicit.isNotEmpty) return explicit;
  return _envDataDir() ?? defaultDataDir();
}

/// 仅当既未传 dataDir 也未设置 MAGIC_FETCH_DATA_DIR 时，才在启动阶段迁移旧目录。
bool _usesDefaultDataDir(String? explicit) =>
    (explicit == null || explicit.isEmpty) && _envDataDir() == null;

class SidecarManager extends ChangeNotifier {
  SidecarManager({
    String? dataDir,
    this.readyTimeout = const Duration(seconds: 15),
    this.healthInterval = const Duration(seconds: 5),
    this.maxPortRetries = 3,
    this.maxAutoRestarts = 3,
    Future<Process> Function(SidecarStartSpec spec)? processStarter,
  })  : dataDir = _initialDataDir(dataDir),
        _shouldMigrateLegacy = _usesDefaultDataDir(dataDir),
        _starter = processStarter ?? _defaultProcessStarter;

  final String dataDir;
  final bool _shouldMigrateLegacy;
  bool _migrationChecked = false;
  final Duration readyTimeout;
  final Duration healthInterval;
  final int maxPortRetries;
  final int maxAutoRestarts;
  final Future<Process> Function(SidecarStartSpec spec) _starter;

  final http.Client _healthClient = http.Client();
  final Random _random = Random.secure();

  SidecarStatus _status = SidecarStatus.starting;
  String? _baseUrl;
  String? _token;
  String? _error;
  List<String> _logTail = const [];
  Process? _process;
  Timer? _healthTimer;
  int _healthFailures = 0;
  int _autoRestarts = 0;
  bool _busy = false;
  bool _exited = false;
  bool _disposed = false;
  static const int _maxConsoleLines = 50;
  final List<String> _consoleTail = [];

  SidecarStatus get status => _status;
  String? get baseUrl => _baseUrl;
  String? get token => _token;
  String? get error => _error;
  List<String> get logTail => _logTail;

  static Future<Process> _defaultProcessStarter(SidecarStartSpec spec) {
    return Process.start(
      spec.executable,
      spec.arguments,
      workingDirectory: spec.workingDirectory,
      environment: spec.environment,
    );
  }

  String _randomToken() {
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<int> _probeFreePort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  SidecarStartSpec _buildSpec(int port, String token) {
    final environment = {...Platform.environment, 'MAGIC_FETCH_TOKEN': token};
    final serveArgs = <String>[
      '--host',
      '127.0.0.1',
      '--port',
      '$port',
      '--data-dir',
      dataDir,
      '--parent-pid',
      '$pid',
    ];
    final devCommand = (Platform.environment['MAGIC_FETCH_SIDECAR_CMD'] ??
            Platform.environment['MUSIC_FETCH_SIDECAR_CMD'])
        ?.trim() ??
    '';
    if (devCommand.isNotEmpty) {
      final tokens = splitCommandLine(devCommand);
      if (tokens.isEmpty) {
        throw SidecarConfigException('环境变量 MAGIC_FETCH_SIDECAR_CMD 为空，无法启动本地服务');
      }
      final devCwd = Platform.environment['MAGIC_FETCH_SIDECAR_CWD'] ??
        Platform.environment['MUSIC_FETCH_SIDECAR_CWD'];
      return SidecarStartSpec(
        executable: tokens.first,
        arguments: [...tokens.skip(1), ...serveArgs],
        workingDirectory: (devCwd != null && devCwd.isNotEmpty) ? devCwd : null,
        environment: environment,
      );
    }
    final exePath = _bundledSidecarPath();
    if (!File(exePath).existsSync()) {
      throw SidecarConfigException('未找到内置服务程序：$exePath');
    }
    return SidecarStartSpec(
      executable: exePath,
      arguments: ['serve', ...serveArgs],
      environment: environment,
    );
  }

  String _bundledSidecarPath() {
    final appDir = File(Platform.resolvedExecutable).parent.path;
    return '$appDir\\sidecar\\magic-fetch-server.exe';
  }

  /// 读取运行中 sidecar 的版本号（`/api/health`）；未就绪或请求失败返回 null。
  Future<String?> fetchVersion() async {
    final url = _baseUrl;
    if (url == null || _disposed) return null;
    try {
      final response = await _healthClient
          .get(Uri.parse('$url/api/health'))
          .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['version'] is String) {
        return decoded['version'] as String;
      }
    } on Exception {
      // 请求失败视为未知版本
    }
    return null;
  }

  Future<bool> _ping(String baseUrl) async {
    try {
      final response = await _healthClient
          .get(Uri.parse('$baseUrl/api/health'))
          .timeout(const Duration(seconds: 3));
      return response.statusCode == 200;
    } on Exception {
      return false;
    }
  }

  Future<void> start() async {
    if (_busy || _disposed) return;
    if (_shouldMigrateLegacy && !_migrationChecked) {
      _migrationChecked = true;
      migrateLegacyDataDir(dataDir, legacyDefaultDataDir());
    }
    _busy = true;
    _healthTimer?.cancel();
    _healthTimer = null;
    _status = SidecarStatus.starting;
    _error = null;
    _notify();
    try {
      var lastError = '本地服务启动失败，请重试';
      for (var attempt = 0; attempt < maxPortRetries; attempt++) {
        if (_disposed) return;
        final int port;
        try {
          port = await _probeFreePort();
        } on OSError catch (error) {
          lastError = '无法分配本地端口：${error.message}';
          break;
        }
        final token = _randomToken();
        final SidecarStartSpec spec;
        try {
          spec = _buildSpec(port, token);
        } on SidecarConfigException catch (error) {
          lastError = error.message;
          break;
        }
        Process process;
        try {
          process = await _starter(spec);
        } on ProcessException catch (error) {
          lastError = '无法启动本地服务：${error.message}';
          continue;
        }
        _process = process;
        _exited = false;
        _attachOutputDrain(process);
        unawaited(process.exitCode.then((code) => _onProcessExit(process, code)));
        final baseUrl = 'http://127.0.0.1:$port';
        final ready = await _waitReady(baseUrl, process);
        if (ready && !_disposed) {
          _baseUrl = baseUrl;
          _token = token;
          _status = SidecarStatus.ready;
          _healthFailures = 0;
          _notify();
          _startHealthLoop();
          return;
        }
        lastError = '本地服务启动超时，请查看日志';
        await _killProcess();
      }
      if (!_disposed) {
        _fail(lastError);
      }
    } finally {
      _busy = false;
    }
  }

  Future<bool> _waitReady(String baseUrl, Process process) async {
    final stopwatch = Stopwatch()..start();
    while (stopwatch.elapsed < readyTimeout) {
      if (_disposed || _exited || _process != process) return false;
      if (await _ping(baseUrl)) return true;
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    return false;
  }

  void _startHealthLoop() {
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(healthInterval, (_) => _checkHealth());
  }

  Future<void> _checkHealth() async {
    if (_busy || _disposed || _status != SidecarStatus.ready) return;
    final baseUrl = _baseUrl;
    if (baseUrl == null) return;
    if (await _ping(baseUrl)) {
      _healthFailures = 0;
      return;
    }
    _healthFailures += 1;
    if (_healthFailures >= 3) {
      _handleUnhealthy('本地服务无响应');
    }
  }

  void _onProcessExit(Process process, int code) {
    if (_disposed || process != _process) return;
    _process = null;
    _exited = true;
    if (_status == SidecarStatus.ready) {
      _handleUnhealthy('本地服务已退出（退出码 $code）');
    }
  }

  void _handleUnhealthy(String message) {
    if (_disposed) return;
    _healthTimer?.cancel();
    _healthTimer = null;
    _status = SidecarStatus.disconnected;
    _error = message;
    _logTail = _readLogTail();
    _notify();
    if (_autoRestarts < maxAutoRestarts) {
      _autoRestarts += 1;
      unawaited(start());
    }
  }

  void _fail(String message) {
    _status = SidecarStatus.failed;
    _error = message;
    _logTail = _readLogTail();
    _notify();
  }

  Future<void> restart() async {
    if (_busy || _disposed) return;
    _autoRestarts = 0;
    _healthTimer?.cancel();
    _healthTimer = null;
    await _killProcess();
    await start();
  }

  Future<void> stop() async {
    _healthTimer?.cancel();
    _healthTimer = null;
    await _killProcess();
  }

  Future<void> _killProcess() async {
    final process = _process;
    _process = null;
    if (process == null) return;
    try {
      process.kill();
    } on ProcessException {
      // 进程可能已自行退出
    }
    try {
      await process.exitCode.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      try {
        process.kill(ProcessSignal.sigkill);
      } on ProcessException {
        // 忽略
      }
    }
  }

  // Process.start 默认把子进程 stdout/stderr 接到管道；不持续读取的话，管道写满后
  // sidecar 写日志会被阻塞到事件循环停摆（搜索时必现），所以启动后立刻接管并排空。
  void _attachOutputDrain(Process process) {
    _consoleTail.clear();
    void listen(Stream<List<int>> stream) {
      stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(_recordConsoleLine, onError: (_) {});
    }

    listen(process.stdout);
    listen(process.stderr);
  }

  void _recordConsoleLine(String line) {
    if (line.trim().isEmpty) return;
    _consoleTail.add(line);
    if (_consoleTail.length > _maxConsoleLines) {
      _consoleTail.removeRange(0, _consoleTail.length - _maxConsoleLines);
    }
  }

  List<String> _readLogTail() {
    try {
      final file = File('$dataDir\\logs\\sidecar.log');
      if (file.existsSync()) {
        final lines = file.readAsLinesSync();
        if (lines.isNotEmpty) {
          return lines.length <= 15 ? lines : lines.sublist(lines.length - 15);
        }
      }
    } on FileSystemException {
      // 文件日志不可用时退回控制台输出尾部
    }
    if (_consoleTail.isEmpty) return const [];
    return _consoleTail.length <= 15
        ? List.of(_consoleTail)
        : _consoleTail.sublist(_consoleTail.length - 15);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _healthTimer?.cancel();
    _healthTimer = null;
    final process = _process;
    _process = null;
    if (process != null) {
      try {
        process.kill();
      } on ProcessException {
        // 忽略
      }
    }
    _healthClient.close();
    super.dispose();
  }
}
