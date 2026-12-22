import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/formatting.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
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
    final p = AppPalette.of(context);
    return Container(
      height: 80,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: p.bg,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: track == null
          ? Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: p.panel,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(Icons.music_note_rounded, size: 20, color: p.ink3),
                ),
                const SizedBox(width: 12),
                Text(
                  '未在播放 · 在搜索页、历史页或本地页点击播放',
                  style: TextStyle(fontSize: 13, color: p.ink3),
                ),
              ],
            )
          : _buildPlayer(player, track, p),
    );
  }

  Widget _buildPlayer(PlayerController player, TrackDto track, AppPalette p) {
    final maxMs = player.duration.inMilliseconds.toDouble();
    final canSeek = maxMs > 0;
    final sliderMax = canSeek ? maxMs : 1.0;
    final rawValue = _dragMs ?? player.position.inMilliseconds.toDouble();
    final sliderValue = rawValue.clamp(0.0, sliderMax);
    final timeStyle = TextStyle(
      fontSize: 11,
      fontFamily: 'Consolas',
      color: p.ink3,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final tint = p.coverFor(track.id);
    return Row(
      children: [
        CoverTile(
          label: monogramOf(track.title),
          background: tint.background,
          foreground: tint.foreground,
          size: 46,
          radius: 11,
          fontSize: 18,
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
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink),
              ),
              const SizedBox(height: 3),
              Text(
                player.error ??
                    '${track.artist.isEmpty ? '未知歌手' : track.artist} · '
                        '${track.downloaded ? '本地文件' : '在线试听'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: player.error != null ? p.danger : p.ink3,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: '上一首',
          onPressed: player.previous,
          color: p.ink2,
          iconSize: 22,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        IconButton.filled(
          tooltip: player.playing ? '暂停' : '播放',
          onPressed: player.toggle,
          iconSize: 20,
          style: IconButton.styleFrom(
            backgroundColor: p.pink,
            foregroundColor: Colors.white,
            fixedSize: const Size(38, 38),
            minimumSize: const Size(38, 38),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: const CircleBorder(),
          ),
          icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        ),
        IconButton(
          tooltip: '下一首',
          onPressed: player.next,
          color: p.ink2,
          iconSize: 22,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        const SizedBox(width: 8),
        Text(formatClock(player.position), style: timeStyle),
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
        Text(formatClock(player.duration), style: timeStyle),
        const SizedBox(width: 10),
        Icon(
          player.volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          size: 18,
          color: p.ink3,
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
