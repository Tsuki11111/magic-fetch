import 'dart:async';

import 'package:material_ui/material_ui.dart' hide SearchController;
import 'package:provider/provider.dart';

import 'core/app_controller.dart';
import 'features/downloads/download_controller.dart';
import 'features/library/library_controller.dart';
import 'features/library/library_page.dart';
import 'features/local/local_controller.dart';
import 'features/local/local_page.dart';
import 'features/player/player_bar.dart';
import 'features/player/player_controller.dart';
import 'features/search/search_controller.dart';
import 'features/search/search_page.dart';
import 'features/settings/settings_page.dart';
import 'features/video/video_controller.dart';
import 'features/video/video_page.dart';
import 'theme/app_theme.dart';

class MusicFetchApp extends StatelessWidget {
  const MusicFetchApp({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppController>();
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppController>.value(value: app),
        ChangeNotifierProvider<SearchController>.value(value: app.search),
        ChangeNotifierProvider<LibraryController>.value(value: app.library),
        ChangeNotifierProvider<LocalMusicController>.value(value: app.local),
        ChangeNotifierProvider<DownloadController>.value(value: app.downloads),
        ChangeNotifierProvider<PlayerController>.value(value: app.player),
        ChangeNotifierProvider<VideoController>.value(value: app.video),
      ],
      child: MaterialApp(
        title: 'music-fetch',
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(Brightness.light),
        darkTheme: buildAppTheme(Brightness.dark),
        themeMode: ThemeMode.system,
        home: const HomeShell(),
      ),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const int _localIndex = 2;

  int _index = 0;
  AppController? _app;
  AppStatus? _lastStatus;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.read<AppController>();
    if (_app != app) {
      _app?.removeListener(_onAppChanged);
      _app = app;
      app.addListener(_onAppChanged);
      _lastStatus = app.status;
      if (app.status == AppStatus.ready) _scheduleReadyRefresh();
    }
  }

  void _onAppChanged() {
    final status = _app?.status;
    if (status == _lastStatus) return;
    _lastStatus = status;
    if (status == AppStatus.ready) _scheduleReadyRefresh();
  }

  void _scheduleReadyRefresh() {
    Future<void>.microtask(() async {
      if (!mounted) return;
      final app = context.read<AppController>();
      await app.loadSources();
      if (!mounted) return;
      unawaited(app.library.reload());
      await app.downloads.refreshFromServer(notifySettled: false);
      if (!mounted) return;
      app.search.applyLatestDownloads(app.downloads.latestByTrack);
      unawaited(app.video.refreshFromServer());
      unawaited(app.video.loadTools());
    });
  }

  void _onSelect(int value) {
    final previous = _index;
    setState(() => _index = value);
    final app = context.read<AppController>();
    if (previous == 0 && value != 0) {
      unawaited(app.search.endSession());
    }
    if (value == _localIndex) {
      unawaited(app.local.reload());
    }
    if (value == 1) {
      // 历史只记录在线试听：切到历史页时刷新，刚试听过的曲目立即可见。
      unawaited(app.library.reload());
    }
  }

  @override
  void dispose() {
    _app?.removeListener(_onAppChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    switch (app.status) {
      case AppStatus.starting:
        return _StatusScaffold(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const _BrandMark(size: 56),
              const SizedBox(height: 20),
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 14),
              const Text('正在启动本地服务…'),
            ],
          ),
        );
      case AppStatus.failed:
        return _StatusScaffold(
          child: _FailedView(
            message: app.error ?? '本地服务启动失败',
            logTail: app.logTail,
            onRetry: () => app.restartSidecar(),
          ),
        );
      case AppStatus.ready:
      case AppStatus.disconnected:
        final p = AppPalette.of(context);
        return Scaffold(
          backgroundColor: p.bg,
          body: Row(
            children: [
              AppSidebar(
                selectedIndex: _index,
                connected: app.status == AppStatus.ready,
                onSelect: _onSelect,
              ),
              Expanded(
                child: Column(
                  children: [
                    if (app.status == AppStatus.disconnected)
                      _DisconnectedBanner(
                        message: app.error ?? '本地服务已断开',
                        onRestart: () => app.restartSidecar(),
                      ),
                    Expanded(
                      child: IndexedStack(
                        index: _index,
                        children: const [
                          SearchPage(),
                          LibraryPage(),
                          LocalPage(),
                          VideoPage(),
                          SettingsPage(),
                        ],
                      ),
                    ),
                    const PlayerBar(),
                  ],
                ),
              ),
            ],
          ),
        );
    }
  }
}

class _SidebarDestination {
  const _SidebarDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

const List<_SidebarDestination> _sidebarDestinations = [
  _SidebarDestination(label: '搜索', icon: Icons.search_rounded, selectedIcon: Icons.search_rounded),
  _SidebarDestination(label: '历史', icon: Icons.history_rounded, selectedIcon: Icons.history_rounded),
  _SidebarDestination(label: '本地', icon: Icons.folder_outlined, selectedIcon: Icons.folder_rounded),
  _SidebarDestination(
    label: '视频',
    icon: Icons.video_library_outlined,
    selectedIcon: Icons.video_library_rounded,
  ),
  _SidebarDestination(label: '设置', icon: Icons.settings_outlined, selectedIcon: Icons.settings_rounded),
];

/// 左侧导航栏：品牌、五个页面入口与本地服务状态。
class AppSidebar extends StatelessWidget {
  const AppSidebar({
    super.key,
    required this.selectedIndex,
    required this.connected,
    required this.onSelect,
  });

  final int selectedIndex;
  final bool connected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return Container(
      width: 224,
      decoration: BoxDecoration(
        color: p.sidebarBg,
        border: Border(right: BorderSide(color: p.line)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 20, 14, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                const _BrandMark(size: 34),
                const SizedBox(width: 9),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        'music·fetch',
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: p.ink,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: p.pinkSoft3,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'v1.6',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: p.pinkText,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          for (var i = 0; i < _sidebarDestinations.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: _SidebarButton(
                destination: _sidebarDestinations[i],
                selected: selectedIndex == i,
                onTap: () => onSelect(i),
              ),
            ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.line)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: connected ? const Color(0xFF22C55E) : p.danger,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      connected ? '本地服务已连接' : '本地服务已断开',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.ink2),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  '127.0.0.1 · sidecar · v1.6',
                  style: TextStyle(fontFamily: 'Consolas', fontSize: 11, color: p.ink3),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 2),
            child: Text('仅供个人学习研究使用', style: TextStyle(fontSize: 11, color: p.ink3)),
          ),
        ],
      ),
    );
  }
}

class _SidebarButton extends StatelessWidget {
  const _SidebarButton({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final _SidebarDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final color = selected ? p.blueText : p.ink2;
    return Material(
      color: selected ? p.blueSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: selected ? p.blueSoft : p.panel,
        onTap: onTap,
        child: SizedBox(
          height: 42,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(
                  selected ? destination.selectedIcon : destination.icon,
                  size: 18,
                  color: selected ? p.blueText : p.ink3,
                ),
                const SizedBox(width: 11),
                Text(
                  destination.label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: p.blue,
        borderRadius: BorderRadius.circular(size * 0.29),
      ),
      child: Icon(Icons.graphic_eq_rounded, color: Colors.white, size: size * 0.52),
    );
  }
}

class _StatusScaffold extends StatelessWidget {
  const _StatusScaffold({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(padding: const EdgeInsets.all(24), child: child),
      ),
    );
  }
}

class _DisconnectedBanner extends StatelessWidget {
  const _DisconnectedBanner({required this.message, required this.onRestart});

  final String message;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, size: 18, color: scheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(message, style: TextStyle(color: scheme.onErrorContainer, fontSize: 13)),
            ),
            TextButton(
              onPressed: onRestart,
              style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
              child: const Text('重启服务'),
            ),
          ],
        ),
      ),
    );
  }
}

class _FailedView extends StatelessWidget {
  const _FailedView({
    required this.message,
    required this.logTail,
    required this.onRetry,
  });

  final String message;
  final List<String> logTail;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 640),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: p.dangerSoft,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.error_outline_rounded, size: 34, color: p.danger),
          ),
          const SizedBox(height: 16),
          Text('本地服务启动失败', style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center, style: TextStyle(color: p.ink3, fontSize: 13)),
          if (logTail.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 220),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.panel,
                borderRadius: BorderRadius.circular(12),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  logTail.join('\n'),
                  style: TextStyle(fontFamily: 'Consolas', fontSize: 12, color: p.ink2),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}
