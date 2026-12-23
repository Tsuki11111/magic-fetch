import 'package:material_ui/material_ui.dart' hide SearchController;
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/formatting.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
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
  bool _multiSelect = false;

  @override
  void dispose() {
    _keywordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _keywordController.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _selectedIds.clear();
      _multiSelect = false;
    });
    await context.read<SearchController>().search(text);
  }

  Future<void> _enqueueSingle(TrackDto track) async {
    final downloads = context.read<DownloadController>();
    final ok = await downloads.enqueue([track.id]);
    if (!mounted) return;
    final message = ok ? '已加入下载队列' : (downloads.error ?? '加入下载队列失败');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openInFolder(String path) async {
    final app = context.read<AppController>();
    final ok = await app.folderOpener.revealFile(path);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法打开本地目录，请确认文件仍存在')),
    );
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
      setState(() {
        _selectedIds.clear();
        _multiSelect = false;
      });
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
    final p = AppPalette.of(context);
    final label = theme.textTheme.labelLarge;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('搜索音乐', style: theme.textTheme.headlineSmall?.copyWith(color: p.ink)),
                  const SizedBox(height: 6),
                  Text(
                    '一次搜索聚合全部已启用音源，只展示可下载曲目，可直接下载或开启多选批量加入队列',
                    style: TextStyle(fontSize: 13, color: p.ink3, height: 1.5),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _keywordController,
                          onSubmitted: (_) => _submit(),
                          textInputAction: TextInputAction.search,
                          decoration: const InputDecoration(
                            hintText: '搜索歌曲、歌手或专辑',
                            prefixIcon: Icon(Icons.search_rounded, size: 19),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: search.loading ? null : _submit,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(96, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 22),
                          shape: const StadiumBorder(),
                        ),
                        icon: const Icon(Icons.search_rounded, size: 18),
                        label: const Text('搜索'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (app.sources.isNotEmpty)
              SizedBox(
                height: 38,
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
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: p.blueSoft2,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 16, color: p.blueText),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '部分音源暂不可用：',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                              color: p.blueText,
                            ),
                          ),
                          for (final failure in search.failures)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                '${app.displayNameFor(failure.source)}：${failure.message}',
                                style: TextStyle(fontSize: 12, color: p.blueText),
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
                        search.error!,
                        style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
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
            if (_multiSelect && _selectedIds.isNotEmpty)
              Container(
                margin: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                height: 46,
                padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
                decoration: BoxDecoration(
                  color: p.pinkSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.check_circle_rounded, size: 20, color: p.pink),
                    const SizedBox(width: 8),
                    Text(
                      '已选 ${_selectedIds.length} 首',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: p.pinkText,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setState(() => _selectedIds.clear()),
                      style: TextButton.styleFrom(
                        foregroundColor: p.ink2,
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: const StadiumBorder(),
                        textStyle: label?.copyWith(fontSize: 12.5),
                      ),
                      child: const Text('取消选择'),
                    ),
                    const SizedBox(width: 4),
                    FilledButton.icon(
                      onPressed: _downloadSelected,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        shape: const StadiumBorder(),
                        textStyle: label?.copyWith(fontSize: 12.5),
                      ),
                      icon: const Icon(Icons.download_rounded, size: 15),
                      label: const Text('下载所选'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 6),
            Expanded(
              child: _buildBody(search, downloads, player, playback, app, theme, p, label),
            ),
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
    AppPalette p,
    TextStyle? label,
  ) {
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
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: p.blueSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.travel_explore_rounded, size: 32, color: p.blueText),
                ),
                const SizedBox(height: 14),
                Text('输入关键词开始搜索', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink)),
                const SizedBox(height: 6),
                Text(
                  '聚合 Audius、ccMixter 与网易云、QQ 音乐、酷狗、酷我、咪咕\n仅限个人学习研究使用',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: p.ink3, height: 1.6),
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
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: p.panel,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.search_off_rounded, size: 32, color: p.ink3),
              ),
              const SizedBox(height: 14),
              Text(
                hasHiddenItems ? '未找到可下载的曲目，换个关键词或音源试试' : '未找到相关曲目，换个关键词或音源试试',
                style: TextStyle(fontSize: 13, color: p.ink3),
              ),
            ],
          ),
        ),
      );
    }
    final rows = visibleItems
        .map((item) => _buildRow(item, visibleItems, downloads, player, playback, app, theme, p, label))
        .toList();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
            child: Row(
              children: [
                Text('搜索结果 · ', style: TextStyle(fontSize: 12, color: p.ink3)),
                Text(
                  '${visibleItems.length}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.ink),
                ),
                Text(' 首可下载', style: TextStyle(fontSize: 12, color: p.ink3)),
                const Spacer(),
                Text(
                  '关键词「${search.keyword}」',
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
                    fontSize: 11.5,
                    color: p.ink3,
                  ),
                ),
                const SizedBox(width: 2),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _multiSelect = !_multiSelect;
                      if (!_multiSelect) _selectedIds.clear();
                    });
                  },
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact,
                    textStyle: label?.copyWith(fontSize: 12.5),
                  ),
                  child: Text(_multiSelect ? '完成' : '多选'),
                ),
              ],
            ),
          ),
          Container(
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
        ],
      ),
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
    AppPalette p,
    TextStyle? label,
  ) {
    final scheme = theme.colorScheme;
    final active = downloads.activeTaskForTrack(track.id);
    final latest = downloads.taskForTrack(track.id);
    final isDownloaded =
        track.downloaded || (latest != null && latest.isDone && latest.filePath != null);
    final isCurrent = playback.trackId == track.id;
    final playingThis = isCurrent && playback.playing;
    final selectable = !isDownloaded && active == null;
    final selected = selectable && _selectedIds.contains(track.id);
    final canPlay = track.playable || isDownloaded;
    final parts = <String>[
      if (track.artist.isNotEmpty) track.artist,
      if (track.album != null && track.album!.isNotEmpty) track.album!,
      formatDuration(track.durationMs),
      if (track.license != null && track.license!.isNotEmpty) track.license!,
    ];
    final reason = track.unavailableReason;
    final tint = p.coverFor(track.id);
    final filePath = latest?.filePath ?? track.localPath;
    final canOpenFolder =
        isDownloaded && filePath != null && filePath.isNotEmpty;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 14, 8),
      decoration: BoxDecoration(
        color: isCurrent
            ? p.pinkSoft
            : (selected ? p.pinkSoft2 : Colors.transparent),
      ),
      child: Row(
        children: [
          if (_multiSelect) ...[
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
            const SizedBox(width: 2),
          ],
          IconButton(
            tooltip: canPlay
                ? (playingThis ? '暂停' : '试听')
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
                if (reason != null && reason.isNotEmpty && !(track.playable && track.downloadable))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      reason,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: p.ink3),
                    ),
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
          const SizedBox(width: 8),
          SizedBox(
            width: 156,
            child: Align(
              alignment: Alignment.centerRight,
              child: _buildTrailing(
                active,
                latest,
                isDownloaded,
                track.downloadStatus,
                downloads,
                p,
                scheme,
                label,
                onDownload: track.downloadable ? () => _enqueueSingle(track) : null,
                onOpenFolder: canOpenFolder ? () => _openInFolder(filePath) : null,
              ),
            ),
          ),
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
    AppPalette p,
    ColorScheme scheme,
    TextStyle? label, {
    VoidCallback? onDownload,
    VoidCallback? onOpenFolder,
  }) {
    if (active != null) {
      final progress = active.progress;
      final text = active.status == 'pending'
          ? '排队中'
          : (progress != null ? '下载中 ${(progress * 100).round()}%' : '下载中');
      return Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  text,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.blueText),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: active.status == 'pending' ? null : progress,
                    minHeight: 6,
                    backgroundColor: p.track,
                    color: p.blue,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '取消下载',
            icon: const Icon(Icons.close_rounded, size: 16),
            color: p.ink3,
            visualDensity: VisualDensity.compact,
            onPressed: () => downloads.cancel(active.id),
          ),
        ],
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
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: p.jade,
                  ),
                ),
              ],
            ),
          ),
          if (onOpenFolder != null) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: '在本地目录打开',
              onPressed: onOpenFolder,
              style: IconButton.styleFrom(
                foregroundColor: p.ink3,
                fixedSize: const Size(30, 30),
                minimumSize: const Size(30, 30),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.folder_open_rounded, size: 18),
            ),
          ],
        ],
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
                color: status == 'failed' ? scheme.error : p.ink3,
              ),
            ),
          ),
          if (latest != null)
            TextButton(
              onPressed: () => downloads.retry(latest.id),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                textStyle: label?.copyWith(fontSize: 12.5),
              ),
              child: const Text('重试'),
            ),
        ],
      );
    }
    if (onDownload != null) {
      return FilledButton(
        onPressed: onDownload,
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: const StadiumBorder(),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: label?.copyWith(fontSize: 12.5),
        ),
        child: const Text('下载'),
      );
    }
    return const SizedBox.shrink();
  }
}
