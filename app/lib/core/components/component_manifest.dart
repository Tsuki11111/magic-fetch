/// 运行环境组件（ffmpeg 套件、sidecar）的清单模型、下载地址与镜像校验。
library;

class ComponentId {
  static const String ffmpeg = 'ffmpeg';
  static const String sidecar = 'sidecar';
}

/// 内置清单中的单个组件描述（编译期常量，由 `scripts/build_components.ps1` 生成）。
class ComponentSpec {
  const ComponentSpec({
    required this.id,
    required this.displayName,
    required this.version,
    required this.fileName,
    required this.sizeBytes,
    required this.installedBytes,
    required this.sha256,
    required this.urls,
    required this.requiredFiles,
    required this.exactMembers,
    required this.sourceLabel,
    required this.sourceUrl,
    required this.licenseLabel,
  }) : assert(sizeBytes > 0),
       assert(installedBytes > 0);

  final String id;
  final String displayName;
  final String version;
  final String fileName;

  /// zip 字节数：既是下载大小上限，也是完整性校验依据之一。
  final int sizeBytes;

  /// 解压后文件总字节：空间预检与解压上限。
  final int installedBytes;
  final String sha256;

  /// 主下载地址列表。
  final List<String> urls;

  /// 安装后必须存在的相对路径（`/` 分隔）。
  final List<String> requiredFiles;

  /// 精确成员白名单；null 表示不做精确集合限制（仅逐条路径安全校验）。
  final List<String>? exactMembers;

  final String sourceLabel;
  final String sourceUrl;
  final String licenseLabel;

  /// 候选下载地址：主地址在前；配置了合法镜像前缀时追加「前缀 + 原地址」。
  List<String> candidateUrls(String? mirrorPrefix) {
    final result = <String>[];
    for (final url in urls) {
      if (isAllowedDownloadUrl(url)) result.add(url);
    }
    final prefix = normalizeMirrorPrefix(mirrorPrefix ?? '');
    if (prefix.isNotEmpty && validateMirrorPrefix(prefix) == null) {
      for (final url in urls) {
        if (!isAllowedDownloadUrl(url)) continue;
        final mirrored = '$prefix$url';
        // 镜像前缀本身已校验为 https 或回环地址，拼接后仍是合法候选。
        if (isAllowedDownloadUrl(mirrored)) result.add(mirrored);
      }
    }
    return result;
  }
}

class ComponentManifest {
  const ComponentManifest(this.specs);

  final List<ComponentSpec> specs;

  ComponentSpec? lookup(String id) {
    for (final spec in specs) {
      if (spec.id == id) return spec;
    }
    return null;
  }

  bool contains(String id) => lookup(id) != null;
}

/// 规范化镜像前缀：去首尾空白，非空时确保以 `/` 结尾（与原始完整 URL 直接拼接）。
String normalizeMirrorPrefix(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return '';
  if (!value.endsWith('/')) value = '$value/';
  return value;
}

bool _isLoopbackHost(String host) => host == '127.0.0.1' || host == 'localhost';

/// 校验镜像前缀；通过返回 null，否则返回中文错误。
///
/// 仅允许 `https://`；开发/E2E 测试额外允许 `http://127.0.0.1`、`http://localhost`。
String? validateMirrorPrefix(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '镜像地址不能为空';
  if (trimmed.contains(RegExp(r'\s'))) return '镜像地址不能包含空白字符';
  final normalized = normalizeMirrorPrefix(trimmed);
  final uri = Uri.tryParse(normalized);
  if (uri == null || uri.host.isEmpty) return '镜像地址格式不正确';
  if (uri.scheme == 'https') return null;
  if (uri.scheme == 'http' && _isLoopbackHost(uri.host)) return null;
  return '镜像地址必须以 https:// 开头';
}

/// 下载地址白名单：仅 https；唯一例外是回环地址的 http（开发/E2E 测试用）。
bool isAllowedDownloadUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme == 'http' && _isLoopbackHost(uri.host)) return true;
  return false;
}
