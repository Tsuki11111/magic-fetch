import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatting.dart';
import '../../core/models.dart';
import 'player_controller.dart';

class PlayerBar extends StatefulWidget {
  const PlayerBar({super.key});

  @override
  State<PlayerBar> createState() => _PlayerBarState();
}

class _PlayerBarState extends State<PlayerBar> {
  double? _dragMs;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Container(
          height: 78,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
            ),
          ),
          child: track == null
              ? Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.music_note_rounded, size: 20, color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '未在播放 · 在搜索页、曲库页或本地页点击播放',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ],
                )
              : _buildPlayer(player, track, scheme),
        ),
      ),
    );
  }

  Widget _buildPlayer(PlayerController player, TrackDto track, ColorScheme scheme) {
    final maxMs = player.duration.inMilliseconds.toDouble();
    final canSeek = maxMs > 0;
    final sliderMax = canSeek ? maxMs : 1.0;
    final rawValue = _dragMs ?? player.position.inMilliseconds.toDouble();
    final sliderValue = rawValue.clamp(0.0, sliderMax);
    const timeStyle = TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]);
    return Row(
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(Icons.music_note_rounded, color: scheme.onPrimaryContainer),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 200,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(
                player.error ??
                    '${track.artist.isEmpty ? '未知歌手' : track.artist} · '
                        '${track.downloaded ? '本地文件' : '在线试听'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: player.error != null ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: '上一首',
          onPressed: player.previous,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        IconButton.filled(
          tooltip: player.playing ? '暂停' : '播放',
          onPressed: player.toggle,
          iconSize: 24,
          icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        ),
        IconButton(
          tooltip: '下一首',
          onPressed: player.next,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        const SizedBox(width: 8),
        Text(formatClock(player.position), style: timeStyle.copyWith(color: scheme.onSurfaceVariant)),
        Expanded(
          child: Slider(
            min: 0,
            max: sliderMax,
            value: sliderValue,
            onChanged: canSeek ? (value) => setState(() => _dragMs = value) : null,
            onChangeEnd: canSeek
                ? (value) {
                    setState(() => _dragMs = null);
                    player.seek(Duration(milliseconds: value.round()));
                  }
                : null,
          ),
        ),
        Text(formatClock(player.duration), style: timeStyle.copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(width: 10),
        Icon(
          player.volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          size: 20,
          color: scheme.onSurfaceVariant,
        ),
        SizedBox(
          width: 90,
          child: Slider(
            min: 0,
            max: 1,
            value: player.volume.clamp(0.0, 1.0),
            onChanged: player.setVolume,
          ),
        ),
      ],
    );
  }
}
