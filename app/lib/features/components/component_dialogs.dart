/// 组件下载/安装/修复弹窗（确认 → 进度 → 成功/失败）与「更改安装目录」共用流程。
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/components/component_config.dart';
import '../../core/components/component_manager.dart';
import '../../core/components/component_manifest.dart';
import '../../core/folder_opener.dart';
import '../../theme/app_theme.dart';

/// 目录选择器抽象（默认调用系统目录选择框；测试可注入固定路径）。
typedef DirectoryPicker = Future<String?> Function();

Future<String?> pickDirectoryWithSystemDialog() =>
    getDirectoryPath(confirmButtonText: '选择此目录');

/// 展示组件下载安装弹窗；安装成功并点击「完成」返回 true，取消/失败关闭返回 false。
///
/// [run] 默认调用 `manager.install(componentId)`；sidecar 修复等场景可传入自定义流程
/// （如先停止 sidecar、安装后重新启动）。
Future<bool> showComponentInstallDialog(
  BuildContext context, {
  required ComponentManager manager,
  required String componentId,
  Future<bool> Function()? run,
  FolderOpener? folderOpener,
  DirectoryPicker? pickDirectory,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ComponentInstallDialog(
      manager: manager,
      componentId: componentId,
      run: run,
      folderOpener: folderOpener,
      pickDirectory: pickDirectory,
    ),
  );
  return result ?? false;
}

/// 选择新安装目录 → 校验 → （已安装时确认）→ 迁移；成功返回 true。
Future<bool> pickAndChangeRoot(
  BuildContext context,
  ComponentManager manager, {
  DirectoryPicker? pickDirectory,
}) async {
  final picker = pickDirectory ?? pickDirectoryWithSystemDialog;
  final path = await picker();
  if (path == null || !context.mounted) return false;
  final validation = await manager.validateRoot(path);
  if (!context.mounted) return false;
  if (validation != null) {
    await _showInfoDialog(context, title: '无法使用该目录', message: validation);
    return false;
  }
  final normalized = normalizeRootPath(path);
  if (manager.ffmpeg.installed) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('迁移组件目录'),
        content: SizedBox(
          width: 420,
          child: Text(
            '将把已下载的 ffmpeg 套件迁移到：\n$normalized\n\n迁移过程中请勿关闭应用或取消。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('开始迁移'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return false;
  }
  final error = await manager.changeRoot(path);
  if (!context.mounted) return false;
  if (error != null) {
    await _showInfoDialog(context, title: '更改安装目录失败', message: error);
    return false;
  }
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(const SnackBar(content: Text('组件安装目录已更新')));
  return true;
}

Future<void> _showInfoDialog(
  BuildContext context, {
  required String title,
  required String message,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: SizedBox(width: 420, child: Text(message)),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

enum _DialogStage { confirm, running, success, failure }

class _ComponentInstallDialog extends StatefulWidget {
  const _ComponentInstallDialog({
    required this.manager,
    required this.componentId,
    this.run,
    this.folderOpener,
    this.pickDirectory,
  });

  final ComponentManager manager;
  final String componentId;
  final Future<bool> Function()? run;
  final FolderOpener? folderOpener;
  final DirectoryPicker? pickDirectory;

  @override
  State<_ComponentInstallDialog> createState() =>
      _ComponentInstallDialogState();
}

class _ComponentInstallDialogState extends State<_ComponentInstallDialog> {
  _DialogStage _stage = _DialogStage.confirm;
  String? _error;

  ComponentManager get _manager => widget.manager;
  ComponentSpec? get _spec => _manager.specFor(widget.componentId);
  FolderOpener get _opener => widget.folderOpener ?? _manager.folderOpener;

  Future<bool> _runInstall() {
    final run = widget.run;
    return run != null ? run() : _manager.install(widget.componentId);
  }

  Future<void> _start() async {
    setState(() {
      _stage = _DialogStage.running;
      _error = null;
    });
    final ok = await _runInstall();
    if (!mounted) return;
    if (ok) {
      setState(() => _stage = _DialogStage.success);
      return;
    }
    final error = _manager.statusOf(widget.componentId).error;
    if (error == null || error.isEmpty) {
      // 用户取消：不报错，直接关闭
      Navigator.of(context).pop(false);
      return;
    }
    setState(() {
      _stage = _DialogStage.failure;
      _error = error;
    });
  }

  String? _installedExePath() {
    if (widget.componentId == ComponentId.sidecar) {
      return _manager.sidecarExePath;
    }
    final state = _manager.ffmpeg;
    if (state.executablePath != null) return state.executablePath;
    final spec = _spec;
    if (spec != null) return '${_manager.ffmpegRoot}\\${spec.version}\\ffmpeg.exe';
    return null;
  }

  String? _installDir() {
    final exe = _installedExePath();
    if (exe == null) return null;
    return File(exe).parent.path;
  }

  Future<void> _revealInstalled() async {
    final path = _installedExePath();
    if (path == null) return;
    final ok = await _opener.revealFile(path);
    if (!mounted || ok) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(const SnackBar(content: Text('无法打开本地目录，请确认文件仍存在')));
  }

  Future<void> _openInstallDir() async {
    final path = _installDir();
    if (path == null) return;
    final ok = await _opener.openDirectory(path);
    if (!mounted || ok) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(const SnackBar(content: Text('无法打开安装目录，请确认目录存在')));
  }

  TextStyle _monoStyle(AppPalette p, {Color? color}) => TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    fontSize: 12,
    color: color ?? p.ink2,
  );

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return ListenableBuilder(
      listenable: _manager,
      builder: (context, _) {
        switch (_stage) {
          case _DialogStage.confirm:
            return _buildConfirm(context, p);
          case _DialogStage.running:
            return _buildRunning(context, p);
          case _DialogStage.success:
            return _buildSuccess(context, p);
          case _DialogStage.failure:
            return _buildFailure(context, p);
        }
      },
    );
  }

  Widget _buildConfirm(BuildContext context, AppPalette p) {
    final spec = _spec;
    if (spec == null) {
      return AlertDialog(
        title: const Text('下载运行环境'),
        content: const SizedBox(width: 440, child: Text('当前版本未内置组件清单')),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('关闭'),
          ),
        ],
      );
    }
    final isFfmpeg = widget.componentId == ComponentId.ffmpeg;
    final targetDir = isFfmpeg
        ? '${_manager.ffmpegRoot}\\${spec.version}'
        : _manager.sidecarDir;
    return AlertDialog(
      title: Text('下载 ${spec.displayName}'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _infoRow(
                p,
                '组件',
                Text(
                  spec.displayName,
                  style: TextStyle(fontSize: 13, color: p.ink),
                ),
              ),
              _infoRow(
                p,
                '版本',
                Text(spec.version, style: _monoStyle(p, color: p.ink)),
              ),
              _infoRow(
                p,
                '大小',
                Text(
                  formatMegabytes(spec.sizeBytes),
                  style: TextStyle(fontSize: 13, color: p.ink),
                ),
              ),
              _infoRow(
                p,
                '下载地址',
                Text(spec.urls.isEmpty ? '-' : spec.urls.first, style: _monoStyle(p)),
              ),
              _infoRow(
                p,
                '目标目录',
                Text(targetDir, style: _monoStyle(p, color: p.ink)),
                trailing: isFfmpeg
                    ? TextButton(
                        onPressed: _manager.busy
                            ? null
                            : () => pickAndChangeRoot(
                                context,
                                _manager,
                                pickDirectory: widget.pickDirectory,
                              ),
                        child: const Text('更改目录'),
                      )
                    : null,
              ),
              const SizedBox(height: 4),
              Text(
                isFfmpeg
                    ? '下载完成后会校验 SHA-256 并解压到目标目录；之后可在设置中更改安装目录。'
                    : '下载完成后会校验 SHA-256 并替换应用目录下的 sidecar 本地服务。',
                style: TextStyle(fontSize: 12, color: p.ink3, height: 1.5),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.download_rounded, size: 17),
          label: const Text('开始下载'),
        ),
      ],
    );
  }

  Widget _infoRow(
    AppPalette p,
    String label,
    Widget value, {
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                label,
                style: TextStyle(fontSize: 12.5, color: p.ink3),
              ),
            ),
          ),
          Expanded(child: value),
          ?trailing,
        ],
      ),
    );
  }

  Widget _buildRunning(BuildContext context, AppPalette p) {
    final spec = _spec;
    final status = _manager.statusOf(widget.componentId);
    final Widget body;
    switch (status.phase) {
      case ComponentPhase.downloading:
        final percent = (status.fraction * 100).floor();
        body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: status.fraction,
                minHeight: 8,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '$percent%',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: p.ink,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_formatSize(status.receivedBytes)} / ${_formatSize(status.totalBytes)}',
                  style: _monoStyle(p),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              status.receivedBytes == 0
                  ? '正在连接下载源…'
                  : '速度 ${_formatRate(status.speedBytesPerSec)}',
              style: TextStyle(fontSize: 12.5, color: p.ink3),
            ),
          ],
        );
      case ComponentPhase.verifying:
        body = _stageBody(p, '校验文件完整性…');
      case ComponentPhase.installing:
        body = _stageBody(p, '正在解压安装…');
      case ComponentPhase.migrating:
        body = _stageBody(p, '正在迁移组件目录…');
      case ComponentPhase.idle:
        body = _stageBody(p, '正在处理…');
    }
    return AlertDialog(
      title: Text('正在下载 ${spec?.displayName ?? '组件'}'),
      content: SizedBox(width: 480, child: body),
      actions: status.phase == ComponentPhase.downloading
          ? [
              TextButton(
                onPressed: _manager.cancel,
                child: const Text('取消'),
              ),
            ]
          : const [SizedBox(height: 8)],
    );
  }

  Widget _stageBody(AppPalette p, String text) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: const LinearProgressIndicator(minHeight: 8),
        ),
        const SizedBox(height: 12),
        Text(text, style: TextStyle(fontSize: 13, color: p.ink2)),
      ],
    );
  }

  Widget _buildSuccess(BuildContext context, AppPalette p) {
    final spec = _spec;
    final target = _installDir() ?? '';
    return AlertDialog(
      title: const Text('下载安装完成'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: p.jadeSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.check_rounded, color: p.jade, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '${spec?.displayName ?? '组件'} ${spec?.version ?? ''} 已安装',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: p.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text('安装目录', style: TextStyle(fontSize: 12, color: p.ink3)),
            const SizedBox(height: 3),
            Text(target, style: _monoStyle(p)),
          ],
        ),
      ),
      actions: [
        OutlinedButton.icon(
          onPressed: _openInstallDir,
          icon: const Icon(Icons.folder_open_rounded, size: 16),
          label: const Text('打开安装目录'),
        ),
        OutlinedButton.icon(
          onPressed: _revealInstalled,
          icon: const Icon(Icons.folder_rounded, size: 16),
          label: const Text('在本地目录打开'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('完成'),
        ),
      ],
    );
  }

  Widget _buildFailure(BuildContext context, AppPalette p) {
    return AlertDialog(
      title: const Text('下载安装失败'),
      content: SizedBox(
        width: 480,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, color: p.danger, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _error ?? '未知错误',
                style: TextStyle(fontSize: 13, color: p.ink2, height: 1.5),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('关闭'),
        ),
        FilledButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('重试'),
        ),
      ],
    );
  }
}

String _formatSize(int bytes) {
  if (bytes >= 1024 * 1024) return formatMegabytes(bytes);
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}

String _formatRate(double bytesPerSecond) {
  if (bytesPerSecond <= 0) return '0 B/s';
  if (bytesPerSecond >= 1024 * 1024) {
    return '${(bytesPerSecond / 1024 / 1024).toStringAsFixed(1)} MB/s';
  }
  if (bytesPerSecond >= 1024) {
    return '${(bytesPerSecond / 1024).toStringAsFixed(0)} KB/s';
  }
  return '${bytesPerSecond.round()} B/s';
}
