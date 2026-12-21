import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/formatting.dart';
import '../../core/local_music_scanner.dart';
import '../../core/models.dart';
import '../player/player_controller.dart';
import 'local_controller.dart';

class LocalPage extends StatefulWidget {
  const LocalPage({super.key});

  @override
  State<LocalPage> createState() => _LocalPageState();
}

class _LocalPageState extends State<LocalPage> {
  bool _requested = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_requested) return;
    _requested = true;
    final local = context.read<LocalMusicController>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(local.reload());
    });
  }

  TrackDto _trackFor(LocalMusicFile file) {
    final parsed = file.parsedName;
    return TrackDto(
      id: -(file.path.hashCode.abs() + 1),
      source: 'local',
      sourceTrackId: file.path,
      title: parsed.title,
      artist: parsed.artist,
      playable: true,
      downloadable: false,
      downloaded: true,
      localPath: file.path,
    );
  }

  void _togglePlay(
    LocalMusicFile file,
    LocalMusicController local,
    PlayerController player,
  ) {
    final track = _trackFor(file);
    if (player.current?.id == track.id) {
      player.toggle();
      return;
    }
    player.playTrack(track, queue: local.items.map(_trackFor).toList());
  }

  Future<void> _revealFile(String path) async {
    final app = context.read<AppController>();
    final ok = await app.folderOpener.revealFile(path);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法打开本地目录，请确认文件仍存在')),
    );
  }

  Future<void> _openDirectory(String? directory) async {
    if (directory == null) return;
    final app = context.read<AppController>();
    final ok = await app.folderOpener.openDirectory(directory);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法打开本地目录，请检查下载目录是否存在')),
    );
  }

  String _formatModified(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final local = context.watch<LocalMusicController>();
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
                        Text('本地音乐', style: theme.textTheme.headlineSmall),
                        const SizedBox(height: 4),
                        Text(
                          local.directory != null
                              ? '下载目录：${local.directory}'
                              : '下载目录中的本地音乐文件',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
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
                      '共 ${local.items.length} 首',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: '打开本地目录',
                    onPressed: local.directory == null
                        ? null
                        : () => _openDirectory(local.directory),
                    icon: const Icon(Icons.folder_open_rounded),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: local.loading ? null : local.reload,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
            ),
            if (local.error != null)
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
                        local.error!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: local.reload,
                      style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Expanded(child: _buildBody(local, player, playback, theme, scheme)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    LocalMusicController local,
    PlayerController player,
    PlaybackSelection playback,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    if (local.loading && local.items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (local.items.isEmpty) {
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
                      child: Icon(
                        Icons.folder_outlined,
                        size: 34,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '下载目录里还没有音乐文件',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '把音频文件放入下载目录，或在搜索页下载歌曲后会显示在这里',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                    ),
                    if (local.directory != null) ...[
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: () => _openDirectory(local.directory),
                        icon: const Icon(Icons.folder_open_rounded, size: 18),
                        label: const Text('打开本地目录'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(24, 2, 24, 24),
      itemCount: local.items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) =>
          _buildRow(local.items[index], local, player, playback, scheme),
    );
  }

  Widget _buildRow(
    LocalMusicFile file,
    LocalMusicController local,
    PlayerController player,
    PlaybackSelection playback,
    ColorScheme scheme,
  ) {
    final track = _trackFor(file);
    final isCurrent = playback.trackId == track.id;
    final parts = <String>[
      if (track.artist.isNotEmpty) track.artist,
      file.extension.toUpperCase(),
      formatBytes(file.sizeBytes),
      _formatModified(file.modifiedAt),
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
            tooltip: isCurrent && playback.playing ? '暂停' : '播放',
            onPressed: () => _togglePlay(file, local, player),
            iconSize: 30,
            icon: Icon(
              isCurrent && playback.playing
                  ? Icons.pause_circle_filled_rounded
                  : Icons.play_circle_outline_rounded,
              color: isCurrent ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message: file.name,
                  child: Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
                      color: isCurrent ? scheme.primary : scheme.onSurface,
                    ),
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
          IconButton(
            tooltip: '在本地目录打开',
            onPressed: () => _revealFile(file.path),
            icon: const Icon(Icons.folder_open_rounded, size: 20),
          ),
        ],
      ),
    );
  }
}
