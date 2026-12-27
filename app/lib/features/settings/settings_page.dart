import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/api_client.dart';
import '../../core/app_controller.dart';
import '../../core/models.dart';
import '../../theme/app_theme.dart';
import '../components/runtime_section.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  SettingsDto? _settings;
  String? _error;
  bool _loading = true;
  bool _saving = false;
  bool _requested = false;
  AppStatus? _lastStatus;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final status = context.read<AppController>().status;
    final becameReady = status == AppStatus.ready && _lastStatus != AppStatus.ready;
    _lastStatus = status;
    // 启动期页面已构建但服务未就绪时，就绪后再加载一次。
    if (!_requested || (becameReady && _settings == null && !_loading)) {
      _requested = true;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final app = context.read<AppController>();
    final api = app.client;
    if (api == null) {
      setState(() {
        _loading = false;
        _error = '本地服务未就绪';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final settings = await api.getSettings();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _loading = false;
      });
      if (app.sources.isEmpty) unawaited(app.loadSources());
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  Future<void> _pickDownloadDir() async {
    final app = context.read<AppController>();
    final api = app.client;
    if (api == null) return;
    final String? path = await getDirectoryPath(confirmButtonText: '选择此目录');
    if (path == null || !mounted) return;
    setState(() => _saving = true);
    try {
      final updated = await api.updateSettings(path);
      if (!mounted) return;
      setState(() {
        _settings = updated;
        _saving = false;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('下载目录已更新')));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('设置失败：${e.message}')));
    }
  }

  Future<void> _openDownloadDir() async {
    final path = _settings?.downloadDir;
    if (path == null) return;
    final app = context.read<AppController>();
    final ok = await app.folderOpener.openDirectory(path);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法打开本地目录，请检查下载目录是否存在')),
    );
  }

  Future<void> _openDataDir() async {
    final path = _settings?.dataDir;
    if (path == null) return;
    final app = context.read<AppController>();
    final ok = await app.folderOpener.openDirectory(path);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法打开数据目录，请检查目录是否存在')),
    );
  }

  Future<void> _toggleSource(String name, bool enabled) async {
    final app = context.read<AppController>();
    final ok = await app.setSourceEnabled(name, enabled);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(app.sourcesError ?? '保存失败')),
      );
    }
  }

  Widget _sectionTitle(AppPalette p, String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8, left: 4),
      child: Text(
        title,
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ink2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final p = AppPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 28),
          children: [
            Text('设置', style: theme.textTheme.headlineSmall?.copyWith(color: p.ink)),
            const SizedBox(height: 6),
            Text(
              '下载目录、内置音源与使用说明',
              style: TextStyle(fontSize: 13, color: p.ink3, height: 1.5),
            ),
            _sectionTitle(p, '存储'),
            Card(
              child: Column(
                children: [
                  ListTile(
                    contentPadding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    leading: const _TileIcon(icon: Icons.folder_rounded),
                    title: Text(
                      '下载目录',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink),
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        _loading ? '加载中…' : (_settings?.downloadDir ?? _error ?? '未知'),
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
                          fontSize: 12,
                          color: p.ink3,
                        ),
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_saving)
                          const Padding(
                            padding: EdgeInsets.only(right: 8),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        OutlinedButton.icon(
                          onPressed: (_saving || _loading) ? null : _pickDownloadDir,
                          icon: const Icon(Icons.drive_folder_upload_outlined, size: 16),
                          label: const Text('选择目录'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: (_loading || _settings == null) ? null : _openDownloadDir,
                          icon: const Icon(Icons.folder_open_rounded, size: 16),
                          label: const Text('打开本地目录'),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, indent: 16, endIndent: 16),
                  ListTile(
                    contentPadding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    leading: const _TileIcon(icon: Icons.storage_rounded),
                    title: Text(
                      '数据目录（数据库与日志）',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink),
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        _settings?.dataDir ?? '-',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
                          fontSize: 12,
                          color: p.ink3,
                        ),
                      ),
                    ),
                    trailing: OutlinedButton.icon(
                      onPressed: (_loading || _settings == null) ? null : _openDataDir,
                      icon: const Icon(Icons.folder_open_rounded, size: 16),
                      label: const Text('打开本地目录'),
                    ),
                  ),
                  if (_error != null) ...[
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                      leading: Icon(Icons.error_outline_rounded, color: scheme.error),
                      title: Text(_error!, style: TextStyle(color: scheme.error)),
                      trailing: TextButton(onPressed: _load, child: const Text('重试')),
                    ),
                  ],
                ],
              ),
            ),
            const RuntimeSection(),
            _sectionTitle(p, '音源'),
            Card(
              child: Column(
                children: [
                  if (app.sources.isEmpty)
                    ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                      leading: const _TileIcon(icon: Icons.music_off_rounded, size: 28),
                      title: Text(app.sourcesError ?? '暂无音源数据'),
                      trailing: TextButton(
                        onPressed: () => app.loadSources(),
                        child: const Text('刷新'),
                      ),
                    ),
                  for (var i = 0; i < app.sources.length; i++) ...[
                    if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                      secondary: _TileIcon(
                        icon: app.sources[i].isPublicLicensed
                            ? Icons.public_rounded
                            : Icons.music_note_rounded,
                        size: 28,
                        pink: !app.sources[i].isPublicLicensed,
                      ),
                      title: Text(
                        app.sources[i].displayName,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: p.ink),
                      ),
                      subtitle: Text(
                        '${app.sources[i].isPublicLicensed ? '公开授权源' : '平台适配器'} · ${app.sources[i].name}',
                        style: TextStyle(fontSize: 11.5, color: p.ink3),
                      ),
                      value: app.sources[i].enabled,
                      onChanged: (value) => _toggleSource(app.sources[i].name, value),
                    ),
                  ],
                ],
              ),
            ),
            _sectionTitle(p, '说明与免责声明'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.shield_outlined, size: 18, color: p.blueText),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        '本软件仅限个人学习研究使用；请遵守所在地法律与音乐平台条款，下载内容不得传播、商用或公开分享。\n\n'
                        'VIP/付费、仅试听片段等内容会标记为不可试听/不可下载，本软件不做任何绕过。'
                        '公开授权源（Audius、ccMixter）的曲目请遵守其 CC 等授权条款。',
                        style: TextStyle(fontSize: 12.5, color: p.ink2, height: 1.7),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TileIcon extends StatelessWidget {
  const _TileIcon({required this.icon, this.size = 36, this.pink = false});

  final IconData icon;
  final double size;
  final bool pink;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: pink ? p.pinkSoft3 : p.blueSoft,
        borderRadius: BorderRadius.circular(size * 0.26),
      ),
      child: Icon(icon, size: size * 0.5, color: pink ? p.pinkText : p.blueText),
    );
  }
}
