import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/formatting.dart';
import '../../core/models.dart';
import 'video_controller.dart';

class VideoPage extends StatefulWidget {
  const VideoPage({super.key});

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  final TextEditingController _urlController = TextEditingController();
  bool _creating = false;
  String? _pendingAction;

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _resolve() async {
    final video = context.read<VideoController>();
    await video.resolveUrl(_urlController.text);
  }

  Future<void> _export({String format = 'm4a'}) async {
    final video = context.read<VideoController>();
    final info = video.info;
    if (info == null) return;
    setState(() {
      _creating = true;
      _pendingAction = format;
    });
    final ok = await video.export(info.url, format: format);
    if (!mounted) return;
    setState(() {
      _creating = false;
      _pendingAction = null;
    });
    final message = ok
        ? (format == 'mp4'
            ? '已开始导出 MP4，完成后会在「导出记录」显示保存路径'
            : '已开始导出，完成后会在「导出记录」显示保存路径')
        : (video.error ?? '创建导出任务失败');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _exportBatch() async {
    final video = context.read<VideoController>();
    final info = video.info;
    if (info == null) return;
    setState(() {
      _creating = true;
      _pendingAction = 'batch';
    });
    final ok = await video.exportBatch(info.url);
    if (!mounted) return;
    setState(() {
      _creating = false;
      _pendingAction = null;
    });
    final message = ok
        ? '已提交批量导出（共 ${info.entryCount} 项），完成后会在「导出记录」显示保存路径'
        : (video.error ?? '创建批量导出失败');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _cancelBatch(String batchId) async {
    final video = context.read<VideoController>();
    final ok = await video.cancelBatch(batchId);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(video.error ?? '取消批量导出失败')),
    );
  }

  Future<void> _confirmDelete(VideoExportDto item) async {
    final video = context.read<VideoController>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除本地文件'),
        content: Text(
          '将删除本地文件：\n${item.filePath ?? item.title}\n\n导出记录会保留，可重新导出。',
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
    if (confirmed != true) return;
    final error = await video.deleteFile(item.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error ?? '已删除本地文件')),
    );
  }

  Future<void> _confirmDeleteRecord(VideoExportDto item) async {
    final video = context.read<VideoController>();
    final title = item.title.isNotEmpty ? item.title : item.sourceUrl;
    final hasFile = item.isDone && item.hasFile;
    final lines = <String>[
      if (item.isActive) '任务仍在进行中，删除记录会同时取消该任务。',
      '将删除导出记录：$title',
      if (hasFile) '本地文件：${item.filePath}\n是否同时删除本地文件？',
    ];
    final confirmed = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除导出记录'),
        content: Text(lines.join('\n\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          if (hasFile)
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('record'),
              child: const Text('仅删记录'),
            ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(hasFile ? 'both' : 'record'),
            child: Text(hasFile ? '一起删除' : '删除'),
          ),
        ],
      ),
    );
    if (confirmed == null) return;
    final error = await video.deleteExport(item.id, deleteFile: confirmed == 'both');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error ?? '已删除导出记录')),
    );
  }

  Future<void> _confirmClearFinished() async {
    final video = context.read<VideoController>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清理导出记录'),
        content: const Text(
          '将清理失败、已取消以及已完成但本地文件已不存在的导出记录（不会删除任何本地文件）。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final removed = await video.clearFinishedExports();
    if (!mounted) return;
    final message = removed == null
        ? (video.error ?? '清理导出记录失败')
        : (removed == 0 ? '没有可清理的导出记录' : '已清理 $removed 条导出记录');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openInFolder(VideoExportDto item) async {
    final path = item.filePath;
    if (path == null) return;
    final app = context.read<AppController>();
    final ok = await app.folderOpener.revealFile(path);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法打开本地目录，请确认文件仍存在')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final video = context.watch<VideoController>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'B 站视频导出',
                    style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '粘贴视频链接、BV 号或合集链接，导出纯音频 m4a 或 mp4 视频（多 P/合集可批量导出 MP4，仅支持公开内容，供个人学习使用）',
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: _buildUrlField(scheme)),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed: video.resolving ? null : _resolve,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(88, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 22),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        child: video.resolving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('解析'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (video.tools != null && !video.tools!.ready)
              _Banner(
                message: video.tools!.message ?? '未检测到 ffmpeg，无法导出音频',
                actionLabel: '重新检测',
                onAction: video.loadTools,
              ),
            if (video.toolsError != null)
              _Banner(
                message: video.toolsError!,
                actionLabel: '重新检测',
                onAction: video.loadTools,
              ),
            if (video.resolveError != null)
              _Banner(
                message: video.resolveError!,
                actionLabel: '重试',
                onAction: _resolve,
              ),
            if (video.error != null)
              _Banner(
                message: video.error!,
                actionLabel: '刷新',
                onAction: video.refreshFromServer,
              ),
            if (video.info != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 4),
                child: _buildInfoCard(video, video.info!, theme, scheme),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 16, 6),
              child: Row(
                children: [
                  Text(
                    '导出记录',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (video.exports.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${video.exports.length}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  TextButton.icon(
                    onPressed: video.exports.isEmpty ? null : _confirmClearFinished,
                    icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                    label: const Text('清理记录'),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: video.refreshFromServer,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
            ),
            ..._buildBatchBars(video, theme, scheme),
            Expanded(child: _buildExports(video, theme, scheme)),
          ],
        ),
      ),
    );
  }

  Widget _buildUrlField(ColorScheme scheme) {
    return TextField(
      controller: _urlController,
      textInputAction: TextInputAction.go,
      onSubmitted: (_) => _resolve(),
      decoration: InputDecoration(
        hintText: '粘贴 B 站视频链接、BV 号、b23.tv 短链或合集链接',
        prefixIcon: const Icon(Icons.link_rounded),
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.primary, width: 1.6),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        suffixIcon: _urlController.text.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.clear_rounded),
                onPressed: () {
                  _urlController.clear();
                  setState(() {});
                  context.read<VideoController>().clearInfo();
                },
              ),
      ),
    );
  }

  Widget _actionIcon(String action, IconData fallback) {
    if (!_creating || _pendingAction != action) return Icon(fallback, size: 18);
    return const SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(strokeWidth: 2),
    );
  }

  Widget _buildInfoCard(
    VideoController video,
    VideoInfoDto info,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final toolsReady = video.tools?.ready ?? false;
    final canExport = toolsReady && !_creating;
    String? hint;
    if (video.tools == null) {
      hint = '正在检测 ffmpeg…';
    } else if (!toolsReady) {
      hint = '需要安装 ffmpeg 并加入 PATH 后才能导出';
    }
    final isPlaylist = info.isPlaylist;
    final summary = info.videoSummaryLabel;
    final buttonStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, 42),
      padding: const EdgeInsets.symmetric(horizontal: 18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Cover(url: info.coverUrl),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  info.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.3),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (info.uploader.isNotEmpty)
                      _MetaChip(icon: Icons.person_outline_rounded, label: 'UP主：${info.uploader}'),
                    if (!isPlaylist) ...[
                      _MetaChip(icon: Icons.schedule_rounded, label: formatDuration(info.durationMs)),
                      _MetaChip(
                        icon: Icons.smart_display_outlined,
                        label: info.page > 1 ? '${info.bvid} · P${info.page}' : info.bvid,
                      ),
                      if (info.audioBitrateKbps != null)
                        _MetaChip(
                          icon: Icons.graphic_eq_rounded,
                          label: 'AAC 约 ${info.audioBitrateKbps} kbps',
                        ),
                      if (summary != null)
                        _MetaChip(icon: Icons.hd_outlined, label: summary),
                    ] else
                      _MetaChip(
                        icon: info.isCollection
                            ? Icons.video_collection_outlined
                            : Icons.playlist_play_rounded,
                        label: info.isCollection
                            ? '合集 · 共 ${info.entryCount} 个视频'
                            : '共 ${info.entryCount} 个分 P',
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    if (!isPlaylist)
                      FilledButton.tonalIcon(
                        onPressed: canExport ? () => _export(format: 'm4a') : null,
                        style: buttonStyle,
                        icon: _actionIcon('m4a', Icons.audio_file_rounded),
                        label: const Text('导出 m4a'),
                      )
                    else if (info.isParts)
                      FilledButton.tonalIcon(
                        onPressed: canExport ? () => _export(format: 'm4a') : null,
                        style: buttonStyle,
                        icon: _actionIcon('m4a', Icons.audio_file_rounded),
                        label: const Text('导出 m4a（P1）'),
                      ),
                    FilledButton.icon(
                      onPressed: canExport
                          ? (isPlaylist ? _exportBatch : () => _export(format: 'mp4'))
                          : null,
                      style: buttonStyle,
                      icon: _actionIcon(
                        isPlaylist ? 'batch' : 'mp4',
                        isPlaylist ? Icons.collections_bookmark_rounded : Icons.movie_rounded,
                      ),
                      label: Text(
                        isPlaylist ? '导出全部 MP4 (${info.entryCount})' : '导出 mp4',
                      ),
                    ),
                  ],
                ),
                if (hint != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 15, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          hint,
                          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildBatchBars(VideoController video, ThemeData theme, ColorScheme scheme) {
    final groups = <String, List<VideoExportDto>>{};
    for (final item in video.exports) {
      final batchId = item.batchId;
      if (batchId == null || batchId.isEmpty) continue;
      groups.putIfAbsent(batchId, () => []).add(item);
    }
    final bars = <Widget>[];
    for (final entry in groups.entries) {
      final items = entry.value;
      final activeCount = items.where((item) => item.isActive).length;
      if (activeCount == 0) continue;
      bars.add(
        Container(
          margin: const EdgeInsets.fromLTRB(24, 4, 24, 6),
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          decoration: BoxDecoration(
            color: scheme.primaryContainer.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(Icons.queue_music_rounded, size: 18, color: scheme.onPrimaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '批量导出 · 进行中 $activeCount / 共 ${items.length} 项',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _cancelBatch(entry.key),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.onPrimaryContainer,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                child: const Text('取消整批'),
              ),
            ],
          ),
        ),
      );
    }
    return bars;
  }

  Widget _buildExports(VideoController video, ThemeData theme, ColorScheme scheme) {
    if (video.exports.isEmpty) {
      return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 78,
                      height: 78,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer.withValues(alpha: 0.55),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.video_library_outlined, size: 34, color: scheme.onPrimaryContainer),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '还没有导出记录，粘贴一个 B 站视频链接或合集链接开始导出吧',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '支持 bilibili.com 视频/合集链接、BV 号、av 号与 b23.tv 短链，可用 ?p=N 指定分 P',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 24),
      itemCount: video.exports.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) => _buildRow(video, video.exports[index], scheme),
    );
  }

  Widget _buildRow(VideoController video, VideoExportDto item, ColorScheme scheme) {
    final title = item.title.isNotEmpty
        ? item.title
        : (item.bvid != null && item.bvid!.isNotEmpty
            ? '${item.bvid} · P${item.page}'
            : item.sourceUrl);
    final metaParts = <String>[
      if (item.uploader.isNotEmpty) item.uploader,
      'B站',
      item.formatLabel,
      if (item.durationMs != null) formatDuration(item.durationMs),
      if (item.isMp4 && item.videoBitrateKbps != null)
        '${item.videoBitrateKbps} kbps'
      else if (!item.isMp4 && item.audioBitrateKbps != null)
        '${item.audioBitrateKbps} kbps',
      if (item.inBatch && item.batchIndex != null) '批次 ${item.batchIndex}',
    ];
    final status = _statusInfo(item, scheme);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(color: status.background, borderRadius: BorderRadius.circular(12)),
            child: Icon(status.icon, size: 22, color: status.color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: scheme.onSurface),
                ),
                const SizedBox(height: 2),
                Text(
                  metaParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Text(
                  status.text,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: status.color),
                ),
                if (item.status == 'downloading')
                  Padding(
                    padding: const EdgeInsets.only(top: 8, right: 32),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: item.progress,
                        minHeight: 5,
                        backgroundColor: scheme.surfaceContainerHighest,
                      ),
                    ),
                  ),
                if (item.isDone && item.hasFile)
                  Container(
                    margin: const EdgeInsets.only(top: 8, right: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.folder_open_rounded, size: 14, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Expanded(
                          child: SelectableText(
                            item.filePath!,
                            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (item.isActive)
                IconButton(
                  tooltip: '取消导出',
                  onPressed: () => video.cancel(item.id),
                  icon: const Icon(Icons.close_rounded),
                ),
              if (item.status == 'failed' || item.status == 'cancelled')
                IconButton.filledTonal(
                  tooltip: '重试',
                  onPressed: () => video.retry(item.id),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              if (item.isDone && item.hasFile)
                IconButton(
                  tooltip: '在本地目录打开',
                  onPressed: () => _openInFolder(item),
                  icon: const Icon(Icons.folder_open_rounded, size: 20),
                ),
              if (item.isDone && item.hasFile)
                IconButton(
                  tooltip: '删除本地文件',
                  onPressed: () => _confirmDelete(item),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              IconButton(
                tooltip: '删除导出记录',
                onPressed: () => _confirmDeleteRecord(item),
                icon: const Icon(Icons.delete_forever_outlined),
              ),
            ],
          ),
        ],
      ),
    );
  }

  ({String text, Color color, IconData icon, Color background}) _statusInfo(
    VideoExportDto item,
    ColorScheme scheme,
  ) {
    final primaryTint = scheme.primaryContainer.withValues(alpha: 0.6);
    switch (item.status) {
      case 'pending':
        return (
          text: '排队中',
          color: scheme.primary,
          icon: Icons.hourglass_empty_rounded,
          background: primaryTint,
        );
      case 'resolving':
        return (
          text: '解析中',
          color: scheme.primary,
          icon: Icons.search_rounded,
          background: primaryTint,
        );
      case 'downloading':
        final progress = item.progress;
        return (
          text: progress != null ? '下载中 ${(progress * 100).round()}%' : '下载中',
          color: scheme.primary,
          icon: Icons.download_rounded,
          background: primaryTint,
        );
      case 'transcoding':
        return (
          text: item.isMp4 ? '合并中…' : '封装中',
          color: scheme.primary,
          icon: Icons.graphic_eq_rounded,
          background: primaryTint,
        );
      case 'done':
        if (item.hasFile) {
          final size = item.fileSize != null && item.fileSize! > 0 ? '（${formatBytes(item.fileSize!)}）' : '';
          final successColor = scheme.brightness == Brightness.dark
              ? const Color(0xFF7ED89A)
              : const Color(0xFF2E7D32);
          return (
            text: '已导出$size',
            color: successColor,
            icon: Icons.check_rounded,
            background: successColor.withValues(alpha: 0.14),
          );
        }
        return (
          text: '文件已删除，可重新导出',
          color: scheme.onSurfaceVariant,
          icon: Icons.folder_off_outlined,
          background: scheme.surfaceContainerHighest,
        );
      case 'failed':
        return (
          text: '导出失败：${item.error ?? '未知原因'}',
          color: scheme.error,
          icon: Icons.error_outline_rounded,
          background: scheme.errorContainer.withValues(alpha: 0.65),
        );
      case 'cancelled':
        return (
          text: '已取消',
          color: scheme.onSurfaceVariant,
          icon: Icons.cancel_outlined,
          background: scheme.surfaceContainerHighest,
        );
      default:
        return (
          text: item.status,
          color: scheme.onSurfaceVariant,
          icon: Icons.info_outline_rounded,
          background: scheme.surfaceContainerHighest,
        );
    }
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: 160,
      height: 90,
      color: scheme.primaryContainer.withValues(alpha: 0.5),
      alignment: Alignment.center,
      child: Icon(
        Icons.music_video_outlined,
        size: 32,
        color: scheme.onPrimaryContainer.withValues(alpha: 0.75),
      ),
    );
    final source = url;
    if (source == null || source.isEmpty) {
      return ClipRRect(borderRadius: BorderRadius.circular(12), child: placeholder);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.network(
        source,
        width: 160,
        height: 90,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.message, required this.actionLabel, required this.onAction});

  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(24, 4, 24, 4),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 20, color: scheme.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer, height: 1.35),
            ),
          ),
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}
