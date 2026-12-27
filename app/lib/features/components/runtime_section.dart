/// 设置页「运行环境」区：安装目录、ffmpeg 套件、sidecar 本地服务、许可证与下载镜像。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/app_version.dart';
import '../../core/components/component_manager.dart';
import '../../core/components/component_manifest.dart';
import '../../core/folder_opener.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
import '../video/video_controller.dart';
import 'component_dialogs.dart';

class RuntimeSection extends StatelessWidget {
  const RuntimeSection({super.key, this.pickDirectory});

  /// 目录选择器（默认系统目录选择框；测试可注入）。
  final DirectoryPicker? pickDirectory;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final manager = context.watch<ComponentManager>();
    final video = context.watch<VideoController>();
    final p = AppPalette.of(context);
    final ffmpegState = manager.ffmpeg;
    final sidecarState = manager.sidecar;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(p, '运行环境'),
        Card(
          child: Column(
            children: [
              _buildRootTile(context, manager, p),
              const Divider(height: 1, indent: 16, endIndent: 16),
              _buildFfmpegTile(
                context,
                manager,
                video.tools,
                ffmpegState,
                p,
                app.folderOpener,
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              _buildSidecarTile(
                context,
                manager,
                sidecarState,
                p,
                app.folderOpener,
              ),
              if (manager.busy) ...[
                const LinearProgressIndicator(minHeight: 2),
              ],
              const Divider(height: 1, indent: 16, endIndent: 16),
              _buildFooter(context, manager, p),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(AppPalette p, String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8, left: 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: p.ink2,
        ),
      ),
    );
  }

  TextStyle _monoStyle(AppPalette p, {double fontSize = 12}) => TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    fontSize: fontSize,
    color: p.ink3,
  );

  Widget _buildRootTile(
    BuildContext context,
    ComponentManager manager,
    AppPalette p,
  ) {
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      leading: const _RuntimeTileIcon(icon: Icons.folder_outlined),
      title: Text(
        '组件安装目录',
        style: TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: p.ink,
        ),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(manager.toolsRoot, style: _monoStyle(p)),
            const SizedBox(height: 2),
            Text(
              manager.isCustomRoot ? '自定义目录' : '默认目录',
              style: TextStyle(fontSize: 11.5, color: p.ink3),
            ),
          ],
        ),
      ),
      trailing: OutlinedButton.icon(
        onPressed: manager.busy
            ? null
            : () => pickAndChangeRoot(
                context,
                manager,
                pickDirectory: pickDirectory,
              ),
        icon: const Icon(Icons.drive_folder_upload_outlined, size: 16),
        label: const Text('更改…'),
      ),
    );
  }

  ({String status, String? version, String? path}) _ffmpegSummary(
    ComponentManager manager,
    VideoToolsDto? tools,
  ) {
    final state = manager.ffmpeg;
    final spec = manager.specFor(ComponentId.ffmpeg);
    if (state.installed) {
      return (
        status: '已下载',
        version: state.installedVersion ?? spec?.version,
        path: state.executablePath,
      );
    }
    final hasTool =
        tools != null && (tools.ffmpegAvailable || tools.ffprobeAvailable);
    if (hasTool) {
      final status = switch (tools.ffmpegSource) {
        'env' => '使用环境变量',
        'path' => '使用系统 PATH',
        'managed' => '使用托管目录',
        _ => '已安装',
      };
      return (status: status, version: tools.ffmpegVersion, path: tools.ffmpegPath);
    }
    return (status: '未安装', version: tools?.ffmpegVersion, path: tools?.ffmpegPath);
  }

  Widget _buildFfmpegTile(
    BuildContext context,
    ComponentManager manager,
    VideoToolsDto? tools,
    ComponentStatus state,
    AppPalette p,
    FolderOpener folderOpener,
  ) {
    final spec = manager.specFor(ComponentId.ffmpeg);
    final summary = _ffmpegSummary(manager, tools);
    final installing = state.phase != ComponentPhase.idle;
    final statusText = installing
        ? '${summary.status} · 处理中…'
        : [
            summary.status,
            if (summary.version != null && summary.version!.isNotEmpty)
              summary.version!,
          ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      leading: const _RuntimeTileIcon(icon: Icons.movie_filter_outlined),
      title: Text(
        'ffmpeg 套件',
        style: TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: p.ink,
        ),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(statusText, style: TextStyle(fontSize: 12, color: p.ink3)),
            if (summary.path != null && summary.path!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(summary.path!, style: _monoStyle(p, fontSize: 11.5)),
            ],
            if (state.error != null) ...[
              const SizedBox(height: 2),
              Text(
                state.error!,
                style: TextStyle(fontSize: 11.5, color: p.danger),
              ),
            ],
          ],
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.installed)
            OutlinedButton.icon(
              onPressed: () => _reveal(
                context,
                folderOpener,
                state.executablePath,
                failureMessage: '无法打开本地目录，请确认文件仍存在',
              ),
              icon: const Icon(Icons.folder_open_rounded, size: 16),
              label: const Text('在本地目录打开'),
            )
          else
            _maybeTooltip(
              message: spec == null ? '当前版本未内置组件清单' : null,
              child: FilledButton.icon(
                onPressed: (spec == null || manager.busy)
                    ? null
                    : () => _openInstallDialog(context, manager, ComponentId.ffmpeg),
                icon: const Icon(Icons.download_rounded, size: 16),
                label: const Text('下载'),
              ),
            ),
          const SizedBox(width: 2),
          PopupMenuButton<String>(
            tooltip: '更多操作',
            enabled: !manager.busy,
            icon: Icon(Icons.more_horiz_rounded, color: p.ink3),
            onSelected: (value) => unawaited(
              _onFfmpegMenu(context, manager, folderOpener, value),
            ),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'verify',
                enabled: state.installed,
                child: const Text('重新校验'),
              ),
              PopupMenuItem(
                value: 'open',
                enabled: state.installed,
                child: const Text('打开安装目录'),
              ),
              PopupMenuItem(
                value: 'reinstall',
                enabled: spec != null,
                child: const Text('重新安装'),
              ),
              PopupMenuItem(
                value: 'remove',
                enabled: state.installed,
                child: const Text('删除组件'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSidecarTile(
    BuildContext context,
    ComponentManager manager,
    ComponentStatus state,
    AppPalette p,
    FolderOpener folderOpener,
  ) {
    final spec = manager.specFor(ComponentId.sidecar);
    final String statusText;
    if (state.phase != ComponentPhase.idle) {
      statusText = '处理中…';
    } else if (!state.installed) {
      statusText = '未找到内置服务程序';
    } else if (state.versionMismatch) {
      statusText = '版本不匹配 · 运行中 ${state.sidecarVersion}，应为 $appVersion';
    } else {
      statusText = '版本 ${state.sidecarVersion ?? appVersion}';
    }
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      leading: const _RuntimeTileIcon(icon: Icons.dns_outlined),
      title: Text(
        'sidecar 本地服务',
        style: TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: p.ink,
        ),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              statusText,
              style: TextStyle(
                fontSize: 12,
                color: state.versionMismatch ? p.warning : p.ink3,
              ),
            ),
            const SizedBox(height: 2),
            Text(manager.sidecarExePath, style: _monoStyle(p, fontSize: 11.5)),
            if (state.error != null) ...[
              const SizedBox(height: 2),
              Text(
                state.error!,
                style: TextStyle(fontSize: 11.5, color: p.danger),
              ),
            ],
          ],
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.installed)
            OutlinedButton.icon(
              onPressed: () => _reveal(
                context,
                folderOpener,
                manager.sidecarExePath,
                failureMessage: '无法打开本地目录，请确认文件仍存在',
              ),
              icon: const Icon(Icons.folder_open_rounded, size: 16),
              label: const Text('在本地目录打开'),
            )
          else
            _maybeTooltip(
              message: spec == null ? '当前版本未内置组件清单' : null,
              child: FilledButton.icon(
                onPressed: (spec == null || manager.busy)
                    ? null
                    : () => _repairSidecar(context, manager),
                icon: const Icon(Icons.download_rounded, size: 16),
                label: const Text('下载'),
              ),
            ),
          const SizedBox(width: 2),
          PopupMenuButton<String>(
            tooltip: '更多操作',
            enabled: !manager.busy,
            icon: Icon(Icons.more_horiz_rounded, color: p.ink3),
            onSelected: (value) => unawaited(
              _onSidecarMenu(context, manager, folderOpener, value),
            ),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'redownload',
                enabled: spec != null,
                child: const Text('重新下载 sidecar'),
              ),
              PopupMenuItem(
                value: 'open',
                enabled: state.installed,
                child: const Text('打开安装目录'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context,
    ComponentManager manager,
    AppPalette p,
  ) {
    final ffmpegSpec = manager.specFor(ComponentId.ffmpeg);
    final source = ffmpegSpec?.sourceLabel ?? 'BtbN/FFmpeg-Builds';
    final license = ffmpegSpec?.licenseLabel ?? 'GPL-3.0-or-later';
    final mirror = manager.config.mirrorPrefix;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ffmpeg 套件来源：$source（$license 构建，随附 LICENSE.txt）；sidecar 本地服务为本项目自有程序（MIT 许可）。',
            style: TextStyle(fontSize: 12, color: p.ink3, height: 1.5),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  mirror == null ? '下载源：GitHub Release（默认）' : '下载源：镜像 $mirror',
                  style: TextStyle(fontSize: 12, color: p.ink3),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                onPressed: () => _editMirror(context, manager),
                icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                label: const Text('下载镜像'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _maybeTooltip({required String? message, required Widget child}) {
    if (message == null) return child;
    return Tooltip(message: message, child: child);
  }

  Future<void> _reveal(
    BuildContext context,
    FolderOpener folderOpener,
    String? path, {
    required String failureMessage,
  }) async {
    if (path == null) return;
    final ok = await folderOpener.revealFile(path);
    if (!context.mounted || ok) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(failureMessage)));
  }

  Future<void> _openInstallDialog(
    BuildContext context,
    ComponentManager manager,
    String componentId, {
    Future<bool> Function()? run,
  }) async {
    final ok = await showComponentInstallDialog(
      context,
      manager: manager,
      componentId: componentId,
      run: run,
    );
    if (!context.mounted) return;
    if (ok) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('组件已安装')));
    }
  }

  Future<void> _repairSidecar(
    BuildContext context,
    ComponentManager manager,
  ) async {
    final app = context.read<AppController>();
    await _openInstallDialog(
      context,
      manager,
      ComponentId.sidecar,
      run: app.repairSidecar,
    );
  }

  Future<void> _onFfmpegMenu(
    BuildContext context,
    ComponentManager manager,
    FolderOpener folderOpener,
    String action,
  ) async {
    switch (action) {
      case 'verify':
        final ok = await manager.verify(ComponentId.ffmpeg);
        if (!context.mounted) return;
        final message = ok
            ? 'ffmpeg 套件校验通过'
            : (manager.ffmpeg.error ?? 'ffmpeg 套件校验失败');
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(message)));
      case 'open':
        final ok = await folderOpener.openDirectory(manager.ffmpegRoot);
        if (!context.mounted || ok) return;
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('无法打开安装目录，请确认目录存在')));
      case 'reinstall':
        await _openInstallDialog(context, manager, ComponentId.ffmpeg);
      case 'remove':
        await _confirmRemove(context, manager);
    }
  }

  Future<void> _onSidecarMenu(
    BuildContext context,
    ComponentManager manager,
    FolderOpener folderOpener,
    String action,
  ) async {
    switch (action) {
      case 'redownload':
        await _repairSidecar(context, manager);
      case 'open':
        final ok = await folderOpener.openDirectory(manager.sidecarDir);
        if (!context.mounted || ok) return;
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('无法打开安装目录，请确认目录存在')));
    }
  }

  Future<void> _confirmRemove(
    BuildContext context,
    ComponentManager manager,
  ) async {
    final version = manager.ffmpeg.installedVersion;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除组件'),
        content: SizedBox(
          width: 420,
          child: Text(
            '将删除已下载的 ffmpeg 套件${version == null ? '' : '（$version）'}及其安装目录。\n\n'
            '不会影响系统 PATH 或环境变量中配置的 ffmpeg；之后可重新下载。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final error = await manager.remove(ComponentId.ffmpeg);
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(error ?? '已删除 ffmpeg 套件')),
    );
  }

  Future<void> _editMirror(
    BuildContext context,
    ComponentManager manager,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _MirrorDialog(manager: manager),
    );
    if (saved == true && context.mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('下载镜像设置已保存')));
    }
  }
}

class _MirrorDialog extends StatefulWidget {
  const _MirrorDialog({required this.manager});

  final ComponentManager manager;

  @override
  State<_MirrorDialog> createState() => _MirrorDialogState();
}

class _MirrorDialogState extends State<_MirrorDialog> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: widget.manager.config.mirrorPrefix ?? '',
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final result = await widget.manager.setMirrorPrefix(_controller.text);
    if (!mounted) return;
    if (result != null) {
      setState(() => _error = result);
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('下载镜像'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '可选：填写 https:// 开头的镜像前缀，会与原始下载地址直接拼接（例如 https://mirror.example/）。'
              '镜像文件同样按内置 SHA-256 校验；留空保存则恢复默认下载源。',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'https://mirror.example/',
                errorText: _error,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

class _RuntimeTileIcon extends StatelessWidget {
  const _RuntimeTileIcon({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: p.blueSoft,
        borderRadius: BorderRadius.circular(36 * 0.26),
      ),
      child: Icon(icon, size: 18, color: p.blueText),
    );
  }
}
