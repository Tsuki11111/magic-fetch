import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/formatting.dart';
import '../../core/models.dart';
import '../downloads/download_controller.dart';
import '../player/player_controller.dart';
import 'library_controller.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final TextEditingController _queryController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 300) {
      context.read<LibraryController>().loadMore();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _confirmDelete(TrackDto track) async {
    final library = context.read<LibraryController>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除本地文件'),
        content: Text(
          '将删除本地文件：\n${track.localPath ?? track.title}\n\n曲目记录会保留，可重新下载。',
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
    final error = await library.deleteLocalFile(track.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error ?? '已删除本地文件')),
    );
  }

  Future<void> _openInFolder(TrackDto track) async {
    final path = track.localPath;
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
    final app = context.watch<AppController>();
    final library = context.watch<LibraryController>();
    final downloads = context.watch<DownloadController>();
    // 只订阅当前曲目与播放状态，进度变化只刷新底部播放条，避免整页重建。
    final playback = context.select<PlayerController, PlaybackSelection>(
      (player) => (trackId: player.current?.id, playing: player.playing),
    );
    final player = context.read<PlayerController>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('本地曲库', style: theme.textTheme.headlineSmall),
                        const SizedBox(height: 4),
                        Text(
                          '已下载的歌曲与本地文件管理',
                          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '共 ${library.total} 首',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: scheme.onSurfaceVariant),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: library.reload,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _queryController,
                      textInputAction: TextInputAction.search,
                      onSubmitted: library.setQuery,
                      decoration: InputDecoration(
                        hintText: '在本地曲库中搜索（歌名/歌手）',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _queryController.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.clear_rounded),
                                onPressed: () {
                                  _queryController.clear();
                                  library.setQuery('');
                                },
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: () => library.setQuery(_queryController.text),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(88, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('搜索'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Row(
                children: [
                  Text('来源', style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String?>(
                        value: library.sourceFilter,
                        isDense: true,
                        borderRadius: BorderRadius.circular(10),
                        items: [
                          const DropdownMenuItem<String?>(value: null, child: Text('全部来源')),
                          for (final source in app.sources)
                            DropdownMenuItem<String?>(
                              value: source.name,
                              child: Text(source.displayName),
                            ),
                        ],
                        onChanged: library.setSourceFilter,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Text('状态', style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: library.statusFilter,
                        isDense: true,
                        borderRadius: BorderRadius.circular(10),
                        items: const [
                          DropdownMenuItem(value: 'all', child: Text('全部')),
                          DropdownMenuItem(value: 'downloaded', child: Text('已下载')),
                          DropdownMenuItem(value: 'not_downloaded', child: Text('未下载')),
                        ],
                        onChanged: (value) {
                          if (value != null) library.setStatusFilter(value);
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (library.error != null)
              Container(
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
                        library.error!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: library.reload,
                      style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Expanded(child: _buildBody(library, downloads, player, playback, app, theme, scheme)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    LibraryController library,
    DownloadController downloads,
    PlayerController player,
    PlaybackSelection playback,
    AppController app,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    if (library.loading && library.items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (library.items.isEmpty) {
      final filtered = library.query.isNotEmpty ||
          library.sourceFilter != null ||
          library.statusFilter != 'all';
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
                      child: Icon(Icons.library_music_outlined, size: 34, color: scheme.onPrimaryContainer),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      filtered ? '没有符合条件的曲目' : '曲库还是空的，去「搜索」页搜首歌吧',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      filtered ? '试试更换筛选条件或清空搜索关键词' : '搜索并下载喜欢的歌曲后，会出现在这里',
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
    final itemCount = library.items.length + (library.hasMore ? 1 : 0);
    return ListView.separated(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(24, 2, 24, 24),
      itemCount: itemCount,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        if (index >= library.items.length) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return _buildRow(library.items[index], library, downloads, player, playback, app, scheme);
      },
    );
  }

  Widget _buildRow(
    TrackDto track,
    LibraryController library,
    DownloadController downloads,
    PlayerController player,
    PlaybackSelection playback,
    AppController app,
    ColorScheme scheme,
  ) {
    final active = downloads.activeTaskForTrack(track.id);
    final isDownloaded = track.downloaded && track.localPath != null;
    final canPlay = track.playable || isDownloaded;
    final isCurrent = playback.trackId == track.id;
    final parts = <String>[
      if (track.artist.isNotEmpty) track.artist,
      if (track.album != null && track.album!.isNotEmpty) track.album!,
      formatDuration(track.durationMs),
      app.displayNameFor(track.source),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 10, 6),
      decoration: BoxDecoration(
        color: isCurrent
            ? scheme.primaryContainer.withValues(alpha: 0.28)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCurrent
              ? scheme.primary.withValues(alpha: 0.45)
              : scheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: canPlay ? (isCurrent && playback.playing ? '暂停' : '播放') : '该曲目暂不可播放',
            onPressed: canPlay
                ? () {
                    if (isCurrent) {
                      player.toggle();
                    } else {
                      player.playTrack(
                        track,
                        queue: library.items
                            .where((item) => item.playable || (item.downloaded && item.localPath != null))
                            .toList(),
                      );
                    }
                  }
                : null,
            iconSize: 30,
            icon: Icon(
              isCurrent && playback.playing
                  ? Icons.pause_circle_filled_rounded
                  : Icons.play_circle_outline_rounded,
              color: canPlay
                  ? (isCurrent ? scheme.primary : scheme.onSurfaceVariant)
                  : scheme.outlineVariant,
            ),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
                    color: isCurrent ? scheme.primary : scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  parts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (active != null)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    active.status == 'pending'
                        ? '排队中'
                        : (active.progress != null
                            ? '下载中 ${(active.progress! * 100).round()}%'
                            : '下载中'),
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: scheme.primary),
                  ),
                )
              else if (isDownloaded)
                Builder(builder: (context) {
                  final successColor = scheme.brightness == Brightness.dark
                      ? const Color(0xFF7ED89A)
                      : const Color(0xFF2E7D32);
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: successColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_circle_rounded, color: successColor, size: 16),
                            const SizedBox(width: 4),
                            Text(
                              '已下载',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: successColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 2),
                      IconButton(
                        tooltip: '在本地目录打开',
                        onPressed: () => _openInFolder(track),
                        icon: const Icon(Icons.folder_open_rounded, size: 20),
                      ),
                      IconButton(
                        tooltip: '删除本地文件',
                        onPressed: () => _confirmDelete(track),
                        icon: const Icon(Icons.delete_outline_rounded, size: 20),
                      ),
                    ],
                  );
                })
              else
                Text(
                  track.downloadStatus == 'failed'
                      ? '下载失败'
                      : track.downloadStatus == 'cancelled'
                          ? '已取消'
                          : '未下载',
                  style: TextStyle(
                    fontSize: 12,
                    color: track.downloadStatus == 'failed' ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
