import 'package:material_ui/material_ui.dart' hide SearchController;
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/formatting.dart';
import '../../core/models.dart';
import '../downloads/download_controller.dart';
import '../player/player_controller.dart';
import 'search_controller.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _keywordController = TextEditingController();
  final Set<int> _selectedIds = <int>{};

  @override
  void dispose() {
    _keywordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _keywordController.text.trim();
    if (text.isEmpty) return;
    setState(() => _selectedIds.clear());
    await context.read<SearchController>().search(text);
  }

  Future<void> _downloadSelected() async {
    final search = context.read<SearchController>();
    final downloads = context.read<DownloadController>();
    final ids = search.items
        .where((item) =>
            _selectedIds.contains(item.id) &&
            item.downloadable &&
            !item.downloaded &&
            downloads.activeTaskForTrack(item.id) == null)
        .map((item) => item.id)
        .toList();
    if (ids.isEmpty) {
      setState(() => _selectedIds.clear());
      return;
    }
    final ok = await downloads.enqueue(ids);
    if (!mounted) return;
    if (ok) {
      setState(() => _selectedIds.clear());
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已加入下载队列')));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(downloads.error ?? '加入下载队列失败')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final search = context.watch<SearchController>();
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
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('搜索音乐', style: theme.textTheme.headlineSmall),
                  const SizedBox(height: 4),
                  Text(
                    '一次搜索聚合全部已启用音源，只展示可下载曲目，勾选后可加入下载队列',
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _keywordController,
                          onSubmitted: (_) => _submit(),
                          textInputAction: TextInputAction.search,
                          decoration: const InputDecoration(
                            hintText: '搜索歌曲、歌手或专辑',
                            prefixIcon: Icon(Icons.search_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: search.loading ? null : _submit,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(96, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 22),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        icon: const Icon(Icons.search_rounded, size: 20),
                        label: const Text('搜索'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (app.sources.isNotEmpty)
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: const Text('全部来源'),
                        selected: !search.hasSourceFilter,
                        onSelected: (_) => search.clearSourceFilter(),
                      ),
                    ),
                    for (final source in app.sources)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: FilterChip(
                          label: Text(source.displayName),
                          selected: search.selectedSources.contains(source.name),
                          onSelected: (_) => search.toggleSource(source.name),
                        ),
                      ),
                  ],
                ),
              ),
            if (search.failures.isNotEmpty)
              Container(
                margin: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                decoration: BoxDecoration(
                  color: scheme.tertiaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 18, color: scheme.onTertiaryContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '部分音源暂不可用：',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: scheme.onTertiaryContainer,
                            ),
                          ),
                          for (final failure in search.failures)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                '${app.displayNameFor(failure.source)}：${failure.message}',
                                style: TextStyle(fontSize: 12, color: scheme.onTertiaryContainer),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (search.error != null)
              Container(
                margin: const EdgeInsets.fromLTRB(24, 8, 24, 0),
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
                        search.error!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: _submit,
                      style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            if (_selectedIds.isNotEmpty)
              Container(
                margin: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.check_circle_outline_rounded, size: 18, color: scheme.onPrimaryContainer),
                    const SizedBox(width: 8),
                    Text(
                      '已选 ${_selectedIds.length} 首',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setState(() => _selectedIds.clear()),
                      style: TextButton.styleFrom(foregroundColor: scheme.onPrimaryContainer),
                      child: const Text('取消选择'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _downloadSelected,
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: const Text('下载所选'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 10),
            Expanded(child: _buildBody(search, downloads, player, playback, app, theme)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    SearchController search,
    DownloadController downloads,
    PlayerController player,
    PlaybackSelection playback,
    AppController app,
    ThemeData theme,
  ) {
    final scheme = theme.colorScheme;
    if (search.loading) {
      return const Center(child: CircularProgressIndicator());
    }
    // 搜索页只展示可下载的曲目；不可下载（VIP/付费/仅元数据等）不展示
    final visibleItems = search.items.where((item) => item.downloadable).toList();
    if (visibleItems.isEmpty) {
      if (search.error != null) return const SizedBox.shrink();
      if (!search.hasSearched) {
        return _centeredScrollable(
          Padding(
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
                  child: Icon(Icons.travel_explore_rounded, size: 34, color: scheme.onPrimaryContainer),
                ),
                const SizedBox(height: 14),
                Text('输入关键词开始搜索', style: theme.textTheme.titleSmall),
                const SizedBox(height: 6),
                Text(
                  '聚合 Audius、ccMixter 与网易云、QQ 音乐、酷狗、酷我、咪咕\n仅限个人学习研究使用',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant, height: 1.5),
                ),
              ],
            ),
          ),
        );
      }
      final hasHiddenItems = search.items.isNotEmpty;
      return _centeredScrollable(
        Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 78,
                height: 78,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.search_off_rounded, size: 34, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              Text(
                hasHiddenItems ? '未找到可下载的曲目，换个关键词或音源试试' : '未找到相关曲目，换个关键词或音源试试',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(24, 2, 24, 24),
      itemCount: visibleItems.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) =>
          _buildRow(visibleItems[index], visibleItems, downloads, player, playback, app, theme),
    );
  }

  Widget _centeredScrollable(Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: child),
        ),
      ),
    );
  }

  Widget _buildRow(
    TrackDto track,
    List<TrackDto> visibleItems,
    DownloadController downloads,
    PlayerController player,
    PlaybackSelection playback,
    AppController app,
    ThemeData theme,
  ) {
    final scheme = theme.colorScheme;
    final active = downloads.activeTaskForTrack(track.id);
    final latest = downloads.taskForTrack(track.id);
    final isDownloaded =
        track.downloaded || (latest != null && latest.isDone && latest.filePath != null);
    final isCurrent = playback.trackId == track.id;
    final selectable = !isDownloaded && active == null;
    final selected = selectable && _selectedIds.contains(track.id);
    final canPlay = track.playable || isDownloaded;
    final parts = <String>[
      if (track.artist.isNotEmpty) track.artist,
      if (track.album != null && track.album!.isNotEmpty) track.album!,
      formatDuration(track.durationMs),
      app.displayNameFor(track.source),
      if (track.license != null && track.license!.isNotEmpty) track.license!,
    ];
    final reason = track.unavailableReason;
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 6, 10, 6),
      decoration: BoxDecoration(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.32)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected
              ? scheme.primary.withValues(alpha: 0.55)
              : scheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Row(
        children: [
          Checkbox(
            value: selected,
            onChanged: selectable
                ? (value) {
                    setState(() {
                      if (value == true) {
                        _selectedIds.add(track.id);
                      } else {
                        _selectedIds.remove(track.id);
                      }
                    });
                  }
                : null,
          ),
          IconButton(
            tooltip: canPlay
                ? (isCurrent && playback.playing ? '暂停' : '试听')
                : (reason ?? '该曲目暂不可播放'),
            onPressed: canPlay
                ? () {
                    if (isCurrent) {
                      player.toggle();
                    } else {
                      player.playTrack(
                        track,
                        queue: visibleItems
                            .where((item) => item.playable || item.downloaded)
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
                if (reason != null && reason.isNotEmpty && !(track.playable && track.downloadable))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      reason,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _buildTrailing(active, latest, isDownloaded, track.downloadStatus, downloads, scheme),
        ],
      ),
    );
  }

  Widget _buildTrailing(
    DownloadDto? active,
    DownloadDto? latest,
    bool isDownloaded,
    String? trackDownloadStatus,
    DownloadController downloads,
    ColorScheme scheme,
  ) {
    if (active != null) {
      final progress = active.progress;
      final label = active.status == 'pending'
          ? '排队中'
          : (progress != null ? '下载中 ${(progress * 100).round()}%' : '下载中');
      return SizedBox(
        width: 156,
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    label,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: scheme.primary),
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: active.status == 'pending' ? null : progress,
                      minHeight: 4,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '取消下载',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () => downloads.cancel(active.id),
            ),
          ],
        ),
      );
    }
    if (isDownloaded) {
      final successColor = scheme.brightness == Brightness.dark
          ? const Color(0xFF7ED89A)
          : const Color(0xFF2E7D32);
      return Container(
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
      );
    }
    final status = latest?.status ?? trackDownloadStatus;
    if (status == 'failed' || status == 'cancelled') {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: latest?.error ?? (status == 'cancelled' ? '已取消' : '下载失败'),
            child: Text(
              status == 'failed' ? '下载失败' : '已取消',
              style: TextStyle(
                fontSize: 12,
                color: status == 'failed' ? scheme.error : scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (latest != null)
            TextButton(
              onPressed: () => downloads.retry(latest.id),
              child: const Text('重试'),
            ),
        ],
      );
    }
    return const SizedBox.shrink();
  }
}
