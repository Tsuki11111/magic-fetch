import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/components/component_manager.dart';
import '../../core/components/component_manifest.dart';
import '../../core/formatting.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
import '../components/component_dialogs.dart';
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

  Future<void> _downloadFfmpeg() async {
    final video = context.read<VideoController>();
    final manager = context.read<ComponentManager>();
    final ok = await showComponentInstallDialog(
      context,
      manager: manager,
      componentId: ComponentId.ffmpeg,
    );
    if (!mounted || !ok) return;
    await video.loadTools();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('ffmpeg 已安装')));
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
    final p = AppPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'B 站视频导出',
                    style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, color: p.ink),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '粘贴视频链接、BV 号或合集链接，导出纯音频 m4a 或 mp4 视频（多 P/合集可批量导出 MP4，仅支持公开内容，供个人学习使用）',
                    style: TextStyle(fontSize: 13, color: p.ink3, height: 1.5),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: _buildUrlField()),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed: video.resolving ? null : _resolve,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(88, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 22),
                          shape: const StadiumBorder(),
                        ),
                        child: video.resolving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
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
                secondaryLabel: context.select<ComponentManager, bool>(
                  (manager) => manager.hasSpec(ComponentId.ffmpeg),
                )
                    ? '下载 ffmpeg'
                    : null,
                onSecondary: _downloadFfmpeg,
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
                child: _buildInfoCard(video, video.info!, theme, p),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 16, 6),
              child: Row(
                children: [
                  Text(
                    '导出记录',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.ink),
                  ),
                  if (video.exports.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      height: 20,
                      constraints: const BoxConstraints(minWidth: 20),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: p.pinkSoft3,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${video.exports.length}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'Consolas',
                          color: p.pinkText,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  TextButton.icon(
                    onPressed: video.exports.isEmpty ? null : _confirmClearFinished,
                    icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                    label: const Text('清理记录'),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: video.refreshFromServer,
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    color: p.ink3,
                  ),
                ],
              ),
            ),
            ..._buildBatchBars(video, p),
            Expanded(child: _buildExports(video, p)),
          ],
        ),
      ),
    );
  }

  Widget _buildUrlField() {
    return TextField(
      controller: _urlController,
      textInputAction: TextInputAction.go,
      onSubmitted: (_) => _resolve(),
      decoration: InputDecoration(
        hintText: '粘贴 B 站视频链接、BV 号、b23.tv 短链或合集链接',
        prefixIcon: const Icon(Icons.link_rounded, size: 19),
        suffixIcon: _urlController.text.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.clear_rounded, size: 18),
                onPressed: () {
                  _urlController.clear();
                  setState(() {});
                  context.read<VideoController>().clearInfo();
                },
              ),
      ),
    );
  }

  Widget _actionIcon(String action, IconData fallback, Color color) {
    if (!_creating || _pendingAction != action) return Icon(fallback, size: 17, color: color);
    return SizedBox(
      width: 15,
      height: 15,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    );
  }

  Widget _buildInfoCard(
    VideoController video,
    VideoInfoDto info,
    ThemeData theme,
    AppPalette p,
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
    final softStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      shape: const StadiumBorder(),
      backgroundColor: p.btnSoftBg,
      foregroundColor: p.btnSoftInk,
      disabledBackgroundColor: p.panel2,
      disabledForegroundColor: p.ink3,
      side: BorderSide(color: p.btnSoftBorder),
    );
    final primaryStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      shape: const StadiumBorder(),
    );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(14),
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
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.4, color: p.ink),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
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
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (!isPlaylist)
                      FilledButton.tonalIcon(
                        onPressed: canExport ? () => _export(format: 'm4a') : null,
                        style: softStyle,
                        icon: _actionIcon('m4a', Icons.audio_file_rounded, p.blueText),
                        label: const Text('导出 m4a'),
                      )
                    else if (info.isParts)
                      FilledButton.tonalIcon(
                        onPressed: canExport ? () => _export(format: 'm4a') : null,
                        style: softStyle,
                        icon: _actionIcon('m4a', Icons.audio_file_rounded, p.blueText),
                        label: const Text('导出 m4a（P1）'),
                      ),
                    FilledButton.icon(
                      onPressed: canExport
                          ? (isPlaylist ? _exportBatch : () => _export(format: 'mp4'))
                          : null,
                      style: primaryStyle,
                      icon: _actionIcon(
                        isPlaylist ? 'batch' : 'mp4',
                        isPlaylist ? Icons.collections_bookmark_rounded : Icons.movie_rounded,
                        Colors.white,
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
                      Icon(Icons.info_outline_rounded, size: 14, color: p.ink3),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          hint,
                          style: TextStyle(fontSize: 12, color: p.ink3),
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

  List<Widget> _buildBatchBars(VideoController video, AppPalette p) {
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
          height: 40,
          padding: const EdgeInsets.fromLTRB(14, 0, 8, 0),
          decoration: BoxDecoration(
            color: p.blueSoft2,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(Icons.queue_music_rounded, size: 16, color: p.blueText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '批量导出 · 进行中 $activeCount / 共 ${items.length} 项',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: p.blueText,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _cancelBatch(entry.key),
                style: TextButton.styleFrom(
                  foregroundColor: p.blueText,
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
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

  Widget _buildExports(VideoController video, AppPalette p) {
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
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: p.blueSoft,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.video_library_outlined, size: 32, color: p.blueText),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '还没有导出记录，粘贴一个 B 站视频链接或合集链接开始导出吧',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '支持 bilibili.com 视频/合集链接、BV 号、av 号与 b23.tv 短链，可用 ?p=N 指定分 P',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: p.ink3),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final rows = video.exports.map((item) => _buildRow(video, item, p)).toList();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 24),
      child: Container(
        decoration: BoxDecoration(
          color: p.panel,
          borderRadius: BorderRadius.circular(14),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) Divider(height: 1, indent: 16, endIndent: 16, color: p.line),
              rows[i],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRow(VideoController video, VideoExportDto item, AppPalette p) {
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
    final status = _statusInfo(item, p);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: status.background,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(status.icon, size: 18, color: status.color),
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
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
                ),
                const SizedBox(height: 3),
                Text(
                  metaParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: p.ink3),
                ),
                const SizedBox(height: 5),
                Text(
                  status.text,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: status.color),
                ),
                if (item.status == 'downloading')
                  Padding(
                    padding: const EdgeInsets.only(top: 8, right: 32),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: item.progress,
                        minHeight: 6,
                        backgroundColor: p.track,
                        color: p.blue,
                      ),
                    ),
                  ),
                if (item.isDone && item.hasFile)
                  Container(
                    margin: const EdgeInsets.only(top: 8, right: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: p.panel2,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.folder_open_rounded, size: 13, color: p.ink3),
                        const SizedBox(width: 6),
                        Expanded(
                          child: SelectableText(
                            item.filePath!,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
                              fontSize: 11.5,
                              color: p.ink3,
                            ),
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
                  color: p.ink3,
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              if (item.status == 'failed' || item.status == 'cancelled')
                IconButton(
                  tooltip: '重试',
                  onPressed: () => video.retry(item.id),
                  color: p.blueText,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
              if (item.isDone && item.hasFile)
                IconButton(
                  tooltip: '在本地目录打开',
                  onPressed: () => _openInFolder(item),
                  color: p.ink3,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                ),
              if (item.isDone && item.hasFile)
                IconButton(
                  tooltip: '删除本地文件',
                  onPressed: () => _confirmDelete(item),
                  color: p.ink3,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                ),
              IconButton(
                tooltip: '删除导出记录',
                onPressed: () => _confirmDeleteRecord(item),
                color: p.ink3,
                icon: const Icon(Icons.delete_forever_outlined, size: 18),
              ),
            ],
          ),
        ],
      ),
    );
  }

  ({String text, Color color, IconData icon, Color background}) _statusInfo(
    VideoExportDto item,
    AppPalette p,
  ) {
    switch (item.status) {
      case 'pending':
        return (
          text: '排队中',
          color: p.blueText,
          icon: Icons.hourglass_empty_rounded,
          background: p.blueSoft,
        );
      case 'resolving':
        return (
          text: '解析中',
          color: p.blueText,
          icon: Icons.search_rounded,
          background: p.blueSoft,
        );
      case 'downloading':
        final progress = item.progress;
        return (
          text: progress != null ? '下载中 ${(progress * 100).round()}%' : '下载中',
          color: p.blueText,
          icon: Icons.download_rounded,
          background: p.blueSoft,
        );
      case 'transcoding':
        return (
          text: item.isMp4 ? '合并中…' : '封装中',
          color: p.blueText,
          icon: Icons.graphic_eq_rounded,
          background: p.blueSoft,
        );
      case 'done':
        if (item.hasFile) {
          final size = item.fileSize != null && item.fileSize! > 0 ? '（${formatBytes(item.fileSize!)}）' : '';
          return (
            text: '已导出$size',
            color: p.jade,
            icon: Icons.check_rounded,
            background: p.jadeSoft,
          );
        }
        return (
          text: '文件已删除，可重新导出',
          color: p.ink3,
          icon: Icons.folder_off_outlined,
          background: p.panel2,
        );
      case 'failed':
        return (
          text: '导出失败：${item.error ?? '未知原因'}',
          color: p.danger,
          icon: Icons.error_outline_rounded,
          background: p.dangerSoft,
        );
      case 'cancelled':
        return (
          text: '已取消',
          color: p.ink3,
          icon: Icons.cancel_outlined,
          background: p.panel2,
        );
      default:
        return (
          text: item.status,
          color: p.ink3,
          icon: Icons.info_outline_rounded,
          background: p.panel2,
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
    final p = AppPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: p.panel2,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: p.ink3),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: p.ink2)),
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
    final p = AppPalette.of(context);
    final placeholder = SizedBox(
      width: 168,
      height: 96,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [p.skyTop, p.skyBottom],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              right: 18,
              top: 12,
              child: Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(color: p.sun, shape: BoxShape.circle),
              ),
            ),
            Positioned(
              left: 14,
              top: 18,
              child: Container(
                width: 32,
                height: 12,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            Positioned(
              left: 62,
              top: 38,
              child: Container(
                width: 20,
                height: 10,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            Center(
              child: Icon(
                Icons.music_video_outlined,
                size: 26,
                color: p.vChar.withValues(alpha: 0.45),
              ),
            ),
          ],
        ),
      ),
    );
    final source = url;
    if (source == null || source.isEmpty) {
      return ClipRRect(borderRadius: BorderRadius.circular(10), child: placeholder);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        source,
        width: 168,
        height: 96,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.message,
    required this.actionLabel,
    required this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  final String message;
  final String actionLabel;
  final VoidCallback onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(24, 4, 24, 4),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer, fontSize: 13, height: 1.35),
            ),
          ),
          if (secondaryLabel != null && onSecondary != null)
            TextButton(
              onPressed: onSecondary,
              style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
              child: Text(secondaryLabel!),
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
