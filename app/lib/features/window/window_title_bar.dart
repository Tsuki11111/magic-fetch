import 'package:material_ui/material_ui.dart';

import '../../core/window_chrome.dart';
import '../../theme/app_theme.dart';

/// 无边框窗口的自定义标题栏：左侧空白区域可拖动窗口、双击切换最大化；
/// 右侧为最小化、最大化/还原、关闭按钮（由应用自己绘制，不依赖系统标题栏）。
class WindowTitleBar extends StatelessWidget {
  const WindowTitleBar({super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => WindowChrome.startDragging(),
              onDoubleTap: () => WindowChrome.toggleMaximize(),
              child: const SizedBox.expand(),
            ),
          ),
          _WindowControlButton(
            icon: Icons.remove_rounded,
            label: '最小化',
            onTap: WindowChrome.minimize,
          ),
          ValueListenableBuilder<bool>(
            valueListenable: WindowChrome.maximized,
            builder: (context, maximized, _) => _WindowControlButton(
              icon: maximized
                  ? Icons.filter_none_rounded
                  : Icons.crop_square_rounded,
              label: maximized ? '还原' : '最大化',
              onTap: WindowChrome.toggleMaximize,
            ),
          ),
          _WindowControlButton(
            icon: Icons.close_rounded,
            label: '关闭',
            onTap: WindowChrome.close,
            destructive: true,
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

class _WindowControlButton extends StatefulWidget {
  const _WindowControlButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final Future<void> Function() onTap;
  final bool destructive;

  @override
  State<_WindowControlButton> createState() => _WindowControlButtonState();
}

class _WindowControlButtonState extends State<_WindowControlButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final hoverBackground = widget.destructive
        ? const Color(0xFFE81123)
        : p.line;
    final hoverForeground = widget.destructive ? Colors.white : p.ink;
    return Semantics(
      button: true,
      label: widget.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onTap(),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: _hovered ? 1 : 0),
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            builder: (context, t, _) => Container(
              width: 44,
              height: 36,
              alignment: Alignment.center,
              color: Color.lerp(Colors.transparent, hoverBackground, t),
              child: Icon(
                widget.icon,
                size: 16,
                color: Color.lerp(p.ink2, hoverForeground, t),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
