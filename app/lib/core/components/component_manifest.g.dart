// 由 scripts/build_components.ps1 生成，请勿手工修改。
import 'component_manifest.dart';

const ComponentManifest componentManifest = ComponentManifest([
  ComponentSpec(
    id: ComponentId.ffmpeg,
    displayName: 'ffmpeg 套件',
    version: 'N-129410-g7deb6639f9',
    fileName: 'magic-fetch-ffmpeg-windows-x64-N-129410-g7deb6639f9.zip',
    sizeBytes: 135627987,
    installedBytes: 345928523,
    sha256: '7ed620b1296ba4a49f1239ba0116bfa8711ec36ea4efb02ffeae8007c6998caf',
    urls: ['https://github.com/Tsuki11111/magic-fetch/releases/download/v1.7.2/magic-fetch-ffmpeg-windows-x64-N-129410-g7deb6639f9.zip'],
    requiredFiles: ['ffmpeg.exe', 'ffprobe.exe'],
    exactMembers: ['ffmpeg.exe', 'ffprobe.exe', 'LICENSE.txt'],
    sourceLabel: 'BtbN/FFmpeg-Builds autobuild-2026-11-30-12-45',
    sourceUrl: 'https://github.com/BtbN/FFmpeg-Builds/releases/tag/autobuild-2026-11-30-12-45',
    licenseLabel: 'GPL-3.0-or-later',
  ),
  ComponentSpec(
    id: ComponentId.sidecar,
    displayName: 'sidecar 本地服务',
    version: '1.7.2',
    fileName: 'magic-fetch-server-windows-x64-1.7.2.zip',
    sizeBytes: 23909942,
    installedBytes: 39619642,
    sha256: 'cc545264ebf5af5c327eaa549d529028285adc81b711bcc741f7499bbb92ca83',
    urls: ['https://github.com/Tsuki11111/magic-fetch/releases/download/v1.7.2/magic-fetch-server-windows-x64-1.7.2.zip'],
    requiredFiles: ['magic-fetch-server.exe'],
    exactMembers: null,
    sourceLabel: 'magic-fetch 发布产物',
    sourceUrl: 'https://github.com/Tsuki11111/magic-fetch/releases/tag/v1.7.2',
    licenseLabel: 'MIT',
  ),
]);
