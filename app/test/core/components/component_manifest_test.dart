import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/components/component_manifest.dart';

import 'component_test_helpers.dart';

void main() {
  final spec = testSpec(
    archiveBytes: const [1, 2, 3],
    urls: const [
      'https://github.com/Tsuki11111/magic-fetch/releases/download/v1.7.0/ffmpeg.zip',
    ],
  );

  test('候选地址：无镜像只有主地址；有镜像时追加前缀拼接地址', () {
    expect(spec.candidateUrls(null), [spec.urls.first]);
    expect(spec.candidateUrls(''), [spec.urls.first]);
    expect(
      spec.candidateUrls('https://mirror.example'),
      [
        spec.urls.first,
        'https://mirror.example/https://github.com/Tsuki11111/magic-fetch/releases/download/v1.7.0/ffmpeg.zip',
      ],
    );
    expect(
      spec.candidateUrls('  http://127.0.0.1:9000/  '),
      [spec.urls.first, 'http://127.0.0.1:9000/${spec.urls.first}'],
    );
  });

  test('镜像前缀规范化：去空白并补尾部斜杠', () {
    expect(normalizeMirrorPrefix('  '), '');
    expect(normalizeMirrorPrefix('https://mirror.example'), 'https://mirror.example/');
    expect(normalizeMirrorPrefix('https://mirror.example/'), 'https://mirror.example/');
  });

  test('镜像前缀校验只允许 https 与回环 http', () {
    expect(validateMirrorPrefix(''), '镜像地址不能为空');
    expect(validateMirrorPrefix('http://mirror.example/'), '镜像地址必须以 https:// 开头');
    expect(validateMirrorPrefix('ftp://mirror.example/'), '镜像地址必须以 https:// 开头');
    expect(validateMirrorPrefix('not a url'), '镜像地址不能包含空白字符');
    expect(validateMirrorPrefix('https://mirror.example/'), isNull);
    expect(validateMirrorPrefix('http://127.0.0.1:9000/'), isNull);
    expect(validateMirrorPrefix('http://localhost:9000/'), isNull);
    expect(validateMirrorPrefix('http://localhost:9000'), isNull);
  });

  test('下载地址白名单', () {
    expect(isAllowedDownloadUrl('https://github.com/a.zip'), isTrue);
    expect(isAllowedDownloadUrl('http://127.0.0.1:8080/a.zip'), isTrue);
    expect(isAllowedDownloadUrl('http://localhost:8080/a.zip'), isTrue);
    expect(isAllowedDownloadUrl('http://github.com/a.zip'), isFalse);
    expect(isAllowedDownloadUrl('file:///C:/a.zip'), isFalse);
    expect(isAllowedDownloadUrl('not-a-url'), isFalse);
  });

  test('非法镜像前缀不会进入候选地址', () {
    expect(spec.candidateUrls('http://evil.example/'), [spec.urls.first]);
  });

  test('清单查找与占位空清单', () {
    final manifest = ComponentManifest([spec]);
    expect(manifest.contains('ffmpeg'), isTrue);
    expect(manifest.lookup('ffmpeg'), same(spec));
    expect(manifest.contains('sidecar'), isFalse);
    expect(const ComponentManifest([]).specs, isEmpty);
  });
}
