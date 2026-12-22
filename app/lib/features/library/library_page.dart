import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/formatting.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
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

  Future<void> _confirmClearHistory() async {
    final library = context.read<LibraryController>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空历史'),
        content: const Text(
          '将清空全部播放历史，并清理未下载且无下载记录的曲目数据。\n\n不会删除任何本地文件、导出文件与下载记录。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final result = await library.clearHistory();
    if (!mounted) return;
    if (result == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(library.error ?? '清空历史失败')),
      );
      return;
    }
    if (_queryController.text.isNotEmpty) _queryController.clear();
    final message =
        result.removedTracks > 0 ? '已清空历史，清理 ${result.removedTracks} 首曲目' : '已清空历史';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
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
    final p = AppPalette.of(context);
    final label = theme.textTheme.labelLarge;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 18, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('历史', style: theme.textTheme.headlineSmall?.copyWith(color: p.ink)),
                        const SizedBox(height: 6),
                        Text(
                          '搜索过的全部曲目与下载状态',
                          style: TextStyle(fontSize: 13, color: p.ink3, height: 1.5),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: p.panel,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '共 ${library.total} 首',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.ink2),
                    ),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    onPressed: (library.total == 0 || library.loading) ? null : _confirmClearHistory,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: const Text('清空历史'),
                  ),
                  const SizedBox(width: 2),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: library.reload,
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    color: p.ink3,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final field = TextField(
                    controller: _queryController,
                    textInputAction: TextInputAction.search,
                    onSubmitted: library.setQuery,
                    decoration: InputDecoration(
                      hintText: '在历史记录中搜索（歌名/歌手）',
                      prefixIcon: const Icon(Icons.search_rounded, size: 19),
                      suffixIcon: _queryController.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 18),
                              onPressed: () {
                                _queryController.clear();
                                library.setQuery('');
                              },
                            ),
                    ),
                  );
                  final searchButton = FilledButton(
                    onPressed: () => library.setQuery(_queryController.text),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(84, 42),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      shape: const StadiumBorder(),
                    ),
                    child: const Text('搜索'),
                  );
                  final segmented = _StatusSegmented(
                    value: library.statusFilter,
                    onChanged: library.setStatusFilter,
                  );
                  final sourceDropdown = _SourceDropdown(
                    value: library.sourceFilter,
                    sources: app.sources,
                    onChanged: library.setSourceFilter,
                  );
                  if (constraints.maxWidth >= 780) {
                    return Row(
                      children: [
                        Expanded(child: field),
                        const SizedBox(width: 8),
                        searchButton,
                        const SizedBox(width: 8),
                        segmented,
                        const SizedBox(width: 8),
                        sourceDropdown,
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(child: field),
                          const SizedBox(width: 8),
                          searchButton,
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          segmented,
                          const SizedBox(width: 8),
                          sourceDropdown,
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
            if (library.error != null)
              Container(
                margin: const EdgeInsets.fromLTRB(24, 4, 24, 4),
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                decoration: BoxDecoration(
                  color: p.dangerSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline_rounded, size: 18, color: scheme.onErrorContainer),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        library.error!,
                        style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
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
            Expanded(
              child: _buildBody(library, downloads, player, playback, app, p, label),
            ),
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
    AppPalette p,
    TextStyle? label,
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
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: p.blueSoft,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.library_music_outlined, size: 32, color: p.blueText),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      filtered ? '没有符合条件的曲目' : '还没有历史记录，去「搜索」页搜首歌吧',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      filtered ? '试试更换筛选条件或清空搜索关键词' : '搜索并下载喜欢的歌曲后，会出现在这里',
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
    return SingleChildScrollView(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(24, 2, 24, 24),
      child: Container(
        decoration: BoxDecoration(
          color: p.panel,
          borderRadius: BorderRadius.circular(14),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var i = 0; i < library.items.length; i++) ...[
              if (i > 0) Divider(height: 1, indent: 16, endIndent: 16, color: p.line),
              _buildRow(library.items[i], library, downloads, player, playback, app, p, label),
            ],
            if (library.hasMore) ...[
              Divider(height: 1, indent: 16, endIndent: 16, color: p.line),
              const Padding(
                padding: EdgeInsets.all(14),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRow(
    TrackDto track,
    LibraryController library,
    DownloadController downloads,
    PlayerController player,
    PlaybackSelection playback,
    AppController app,
    AppPalette p,
    TextStyle? label,
  ) {
    final active = downloads.activeTaskForTrack(track.id);
    final isDownloaded = track.downloaded && track.localPath != null;
    final canPlay = track.playable || isDownloaded;
    final isCurrent = playback.trackId == track.id;
    final playingThis = isCurrent && playback.playing;
    final parts = <String>[
      if (track.artist.isNotEmpty) track.artist,
      if (track.album != null && track.album!.isNotEmpty) track.album!,
      formatDuration(track.durationMs),
    ];
    final tint = p.coverFor(track.id);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: isCurrent ? p.pinkSoft : Colors.transparent,
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: canPlay ? (playingThis ? '暂停' : '播放') : '该曲目暂不可播放',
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
            iconSize: 18,
            style: IconButton.styleFrom(
              backgroundColor: playingThis ? p.pink : (canPlay ? p.blueSoft : p.panel2),
              foregroundColor: playingThis ? Colors.white : (canPlay ? p.blueText : p.ink3),
              disabledBackgroundColor: p.panel2,
              disabledForegroundColor: p.ink3,
              fixedSize: const Size(34, 34),
              minimumSize: const Size(34, 34),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: const CircleBorder(),
            ),
            icon: Icon(playingThis ? Icons.pause_rounded : Icons.play_arrow_rounded),
          ),
          const SizedBox(width: 10),
          CoverTile(
            label: monogramOf(track.title),
            background: tint.background,
            foreground: tint.foreground,
          ),
          const SizedBox(width: 12),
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
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: isCurrent ? p.pinkText : p.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  parts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: p.ink3),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            height: 22,
            constraints: const BoxConstraints(minWidth: 78),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: p.panel2,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              app.displayNameFor(track.source),
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: p.ink2),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 186,
            child: Align(
              alignment: Alignment.centerRight,
              child: _buildTrailing(track, active, isDownloaded, p, label),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrailing(
    TrackDto track,
    DownloadDto? active,
    bool isDownloaded,
    AppPalette p,
    TextStyle? label,
  ) {
    final actionStyle = IconButton.styleFrom(
      foregroundColor: p.ink3,
      fixedSize: const Size(30, 30),
      minimumSize: const Size(30, 30),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    if (active != null) {
      return Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Text(
          active.status == 'pending'
              ? '排队中'
              : (active.progress != null
                  ? '下载中 ${(active.progress! * 100).round()}%'
                  : '下载中'),
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.blueText),
        ),
      );
    }
    if (isDownloaded) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: p.jadeSoft,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check_circle_rounded, color: p.jade, size: 14),
                const SizedBox(width: 4),
                Text(
                  '已下载',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.jade),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: '在本地目录打开',
            onPressed: () => _openInFolder(track),
            style: actionStyle,
            icon: const Icon(Icons.folder_open_rounded, size: 18),
          ),
          IconButton(
            tooltip: '删除本地文件',
            onPressed: () => _confirmDelete(track),
            style: actionStyle,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
          ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Text(
        track.downloadStatus == 'failed'
            ? '下载失败'
            : track.downloadStatus == 'cancelled'
                ? '已取消'
                : '未下载',
        style: TextStyle(
          fontSize: 12,
          color: track.downloadStatus == 'failed' ? p.danger : p.ink3,
        ),
      ),
    );
  }
}

class _StatusSegmented extends StatelessWidget {
  const _StatusSegmented({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  static const _options = <(String, String)>[
    ('all', '全部'),
    ('downloaded', '已下载'),
    ('not_downloaded', '未下载'),
  ];

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return Container(
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final option in _options)
            Material(
              color: value == option.$1 ? p.segActive : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => onChanged(option.$1),
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  child: Text(
                    option.$2,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: value == option.$1 ? FontWeight.w600 : FontWeight.w500,
                      color: value == option.$1 ? p.ink : p.ink3,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SourceDropdown extends StatelessWidget {
  const _SourceDropdown({required this.value, required this.sources, required this.onChanged});

  final String? value;
  final List<SourceDto> sources;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final textStyle = Theme.of(context).textTheme.bodyMedium?.copyWith(
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          color: p.ink2,
        );
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(10),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: value,
          isDense: true,
          icon: Icon(Icons.expand_more_rounded, size: 18, color: p.ink3),
          style: textStyle,
          dropdownColor: p.bg,
          borderRadius: BorderRadius.circular(10),
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('全部来源')),
            for (final source in sources)
              DropdownMenuItem<String?>(
                value: source.name,
                child: Text(source.displayName),
              ),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}
