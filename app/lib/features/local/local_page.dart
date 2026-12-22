import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_controller.dart';
import '../../core/formatting.dart';
import '../../core/local_music_scanner.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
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
    final p = AppPalette.of(context);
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
                        Text('本地音乐', style: theme.textTheme.headlineSmall?.copyWith(color: p.ink)),
                        const SizedBox(height: 6),
                        Text(
                          local.directory != null
                              ? '下载目录：${local.directory}'
                              : '下载目录中的本地音乐文件',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
                      '共 ${local.items.length} 首',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.ink2),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: '打开本地目录',
                    onPressed: local.directory == null
                        ? null
                        : () => _openDirectory(local.directory),
                    icon: const Icon(Icons.folder_open_rounded, size: 20),
                    color: p.ink3,
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: local.loading ? null : local.reload,
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    color: p.ink3,
                  ),
                ],
              ),
            ),
            if (local.error != null)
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
                        local.error!,
                        style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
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
            Expanded(child: _buildBody(local, player, playback, theme, p)),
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
    AppPalette p,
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
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: p.blueSoft,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.folder_outlined, size: 32, color: p.blueText),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '下载目录里还没有音乐文件',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '把音频文件放入下载目录，或在搜索页下载歌曲后会显示在这里',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: p.ink3),
                    ),
                    if (local.directory != null) ...[
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: () => _openDirectory(local.directory),
                        icon: const Icon(Icons.folder_open_rounded, size: 16),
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
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
      child: Container(
        decoration: BoxDecoration(
          color: p.panel,
          borderRadius: BorderRadius.circular(14),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var i = 0; i < local.items.length; i++) ...[
              if (i > 0) Divider(height: 1, indent: 16, endIndent: 16, color: p.line),
              _buildRow(local.items[i], i, local, player, playback, p),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRow(
    LocalMusicFile file,
    int index,
    LocalMusicController local,
    PlayerController player,
    PlaybackSelection playback,
    AppPalette p,
  ) {
    final track = _trackFor(file);
    final isCurrent = playback.trackId == track.id;
    final playingThis = isCurrent && playback.playing;
    final parts = <String>[
      if (track.artist.isNotEmpty) track.artist,
      formatBytes(file.sizeBytes),
      _formatModified(file.modifiedAt),
    ];
    final actionStyle = IconButton.styleFrom(
      foregroundColor: p.ink3,
      fixedSize: const Size(30, 30),
      minimumSize: const Size(30, 30),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
      decoration: BoxDecoration(
        color: isCurrent ? p.pinkSoft : Colors.transparent,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Text(
              (index + 1).toString().padLeft(2, '0'),
              textAlign: TextAlign.right,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: isCurrent ? p.pinkText : p.ink3,
              ),
            ),
          ),
          const SizedBox(width: 12),
          IconButton(
            tooltip: playingThis ? '暂停' : '播放',
            onPressed: () => _togglePlay(file, local, player),
            iconSize: 18,
            style: IconButton.styleFrom(
              backgroundColor: playingThis ? p.pink : p.blueSoft,
              foregroundColor: playingThis ? Colors.white : p.blueText,
              fixedSize: const Size(34, 34),
              minimumSize: const Size(34, 34),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: const CircleBorder(),
            ),
            icon: Icon(playingThis ? Icons.pause_rounded : Icons.play_arrow_rounded),
          ),
          const SizedBox(width: 12),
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
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: isCurrent ? p.pinkText : p.ink,
                    ),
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
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: p.panel2,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              file.extension.toUpperCase(),
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: p.ink2,
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: '在本地目录打开',
            onPressed: () => _revealFile(file.path),
            style: actionStyle,
            icon: const Icon(Icons.folder_open_rounded, size: 18),
          ),
        ],
      ),
    );
  }
}
