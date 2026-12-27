"""构建运行环境组件包（ffmpeg 套件 + sidecar 修复包）并生成内置清单。

由 scripts/build_components.ps1 调用：
1. 从上游 ffmpeg 压缩包抽取 ffmpeg.exe / ffprobe.exe / 许可证文件，重打包为
   dist/magic-fetch-ffmpeg-windows-x64-<ffmpeg版本>.zip（根目录平铺三个文件）；
2. 打包 dist/magic-fetch-server/ 为 dist/magic-fetch-server-windows-x64-<app版本>.zip；
3. 计算两个 zip 的字节数、解压后总字节与 SHA-256，写入
   app/lib/core/components/component_manifest.g.dart。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

REPO = "Tsuki11111/magic-fetch"

FFMPEG_FIXED_TIME = (2026, 11, 30, 0, 0, 0)
FFMPEG_OUTPUT_MEMBERS = ("ffmpeg.exe", "ffprobe.exe", "LICENSE.txt")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def _find_member(names: list[str], target_suffix: str) -> str:
    normalized = {name: name.replace("\\", "/") for name in names}
    for name, path in normalized.items():
        lower = path.lower()
        if lower == target_suffix or lower.endswith("/" + target_suffix):
            return name
    raise SystemExit(f"上游压缩包缺少成员：{target_suffix}")


def _find_license_member(names: list[str]) -> str:
    candidates = []
    for name in names:
        path = name.replace("\\", "/")
        if path.endswith("/"):
            continue
        basename = path.rsplit("/", 1)[-1].upper()
        if basename.startswith("LICENSE"):
            depth = path.count("/")
            preferred = 0 if basename in ("LICENSE.TXT", "LICENSE") else 1
            candidates.append((depth, preferred, name))
    if not candidates:
        raise SystemExit("上游压缩包缺少许可证文件（LICENSE*）")
    candidates.sort()
    return candidates[0][2]


def build_ffmpeg_zip(upstream_zip: Path, output_zip: Path, ffmpeg_version: str) -> dict:
    with zipfile.ZipFile(upstream_zip) as source:
        names = source.namelist()
        ffmpeg_member = _find_member(names, "bin/ffmpeg.exe")
        ffprobe_member = _find_member(names, "bin/ffprobe.exe")
        license_member = _find_license_member(names)
        print(
            f"抽取上游成员：{ffmpeg_member} / {ffprobe_member} / {license_member}",
            flush=True,
        )
        with tempfile.TemporaryDirectory(prefix="mf-ffmpeg-") as work:
            work_dir = Path(work)
            members = {
                "ffmpeg.exe": ffmpeg_member,
                "ffprobe.exe": ffprobe_member,
                "LICENSE.txt": license_member,
            }
            sizes: dict[str, int] = {}
            for dest_name, member in members.items():
                dest = work_dir / dest_name
                with source.open(member) as src, open(dest, "wb") as out:
                    shutil.copyfileobj(src, out, 1024 * 1024)
                sizes[dest_name] = dest.stat().st_size
            installed_bytes = sum(sizes.values())
            if output_zip.exists():
                output_zip.unlink()
            with zipfile.ZipFile(
                output_zip, "w", zipfile.ZIP_DEFLATED, compresslevel=6
            ) as target:
                for name in FFMPEG_OUTPUT_MEMBERS:
                    info = zipfile.ZipInfo(name, date_time=FFMPEG_FIXED_TIME)
                    info.compress_type = zipfile.ZIP_DEFLATED
                    info.external_attr = 0o644 << 16
                    with open(work_dir / name, "rb") as src, target.open(
                        info, "w"
                    ) as out:
                        shutil.copyfileobj(src, out, 1024 * 1024)
    with zipfile.ZipFile(output_zip) as check:
        actual = sorted(info.filename for info in check.infolist() if not info.is_dir())
        if actual != sorted(FFMPEG_OUTPUT_MEMBERS):
            raise SystemExit(f"重打包结果成员不符合预期：{actual}")
    return {
        "fileName": output_zip.name,
        "version": ffmpeg_version,
        "sizeBytes": output_zip.stat().st_size,
        "installedBytes": installed_bytes,
        "sha256": sha256_file(output_zip),
    }


def build_sidecar_zip(source_dir: Path, output_zip: Path, app_version: str) -> dict:
    if not (source_dir / "magic-fetch-server.exe").is_file():
        raise SystemExit(
            f"未找到 sidecar 目录或 magic-fetch-server.exe：{source_dir}（请先运行 PyInstaller 构建）"
        )
    installed_bytes = 0
    if output_zip.exists():
        output_zip.unlink()
    files = sorted(path for path in source_dir.rglob("*") if path.is_file())
    with zipfile.ZipFile(output_zip, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as target:
        for path in files:
            arcname = path.relative_to(source_dir).as_posix()
            target.write(path, arcname)
            installed_bytes += path.stat().st_size
    return {
        "fileName": output_zip.name,
        "version": app_version,
        "sizeBytes": output_zip.stat().st_size,
        "installedBytes": installed_bytes,
        "sha256": sha256_file(output_zip),
        "fileCount": len(files),
    }


def _dart_str(value: str) -> str:
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"


def _dart_list(values: list[str]) -> str:
    return "[" + ", ".join(_dart_str(value) for value in values) + "]"


def render_manifest(
    *,
    app_version: str,
    ffmpeg_tag: str,
    ffmpeg: dict,
    sidecar: dict,
) -> str:
    release_base = f"https://github.com/{REPO}/releases/download/v{app_version}"
    ffmpeg_url = f"{release_base}/{ffmpeg['fileName']}"
    sidecar_url = f"{release_base}/{sidecar['fileName']}"
    lines = [
        "// 由 scripts/build_components.ps1 生成，请勿手工修改。",
        "import 'component_manifest.dart';",
        "",
        "const ComponentManifest componentManifest = ComponentManifest([",
        "  ComponentSpec(",
        "    id: ComponentId.ffmpeg,",
        "    displayName: 'ffmpeg 套件',",
        f"    version: {_dart_str(ffmpeg['version'])},",
        f"    fileName: {_dart_str(ffmpeg['fileName'])},",
        f"    sizeBytes: {ffmpeg['sizeBytes']},",
        f"    installedBytes: {ffmpeg['installedBytes']},",
        f"    sha256: {_dart_str(ffmpeg['sha256'])},",
        f"    urls: {_dart_list([ffmpeg_url])},",
        "    requiredFiles: ['ffmpeg.exe', 'ffprobe.exe'],",
        "    exactMembers: ['ffmpeg.exe', 'ffprobe.exe', 'LICENSE.txt'],",
        f"    sourceLabel: {_dart_str('BtbN/FFmpeg-Builds ' + ffmpeg_tag)},",
        f"    sourceUrl: {_dart_str('https://github.com/BtbN/FFmpeg-Builds/releases/tag/' + ffmpeg_tag)},",
        "    licenseLabel: 'GPL-3.0-or-later',",
        "  ),",
        "  ComponentSpec(",
        "    id: ComponentId.sidecar,",
        "    displayName: 'sidecar 本地服务',",
        f"    version: {_dart_str(sidecar['version'])},",
        f"    fileName: {_dart_str(sidecar['fileName'])},",
        f"    sizeBytes: {sidecar['sizeBytes']},",
        f"    installedBytes: {sidecar['installedBytes']},",
        f"    sha256: {_dart_str(sidecar['sha256'])},",
        f"    urls: {_dart_list([sidecar_url])},",
        "    requiredFiles: ['magic-fetch-server.exe'],",
        "    exactMembers: null,",
        "    sourceLabel: 'magic-fetch 发布产物',",
        f"    sourceUrl: {_dart_str('https://github.com/' + REPO + '/releases/tag/v' + app_version)},",
        "    licenseLabel: 'MIT',",
        "  ),",
        "]);",
        "",
    ]
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app-version", required=True)
    parser.add_argument("--ffmpeg-version", required=True)
    parser.add_argument("--ffmpeg-tag", required=True)
    parser.add_argument("--ffmpeg-zip", required=True, type=Path)
    parser.add_argument("--sidecar-dir", required=True, type=Path)
    parser.add_argument("--dist-dir", required=True, type=Path)
    parser.add_argument("--manifest", required=True, type=Path)
    args = parser.parse_args(argv)

    if not args.ffmpeg_zip.is_file():
        raise SystemExit(f"未找到上游 ffmpeg 压缩包：{args.ffmpeg_zip}")
    args.dist_dir.mkdir(parents=True, exist_ok=True)

    ffmpeg_output = (
        args.dist_dir
        / f"magic-fetch-ffmpeg-windows-x64-{args.ffmpeg_version}.zip"
    )
    sidecar_output = (
        args.dist_dir / f"magic-fetch-server-windows-x64-{args.app_version}.zip"
    )
    print(f"构建 ffmpeg 套件包：{ffmpeg_output.name}", flush=True)
    ffmpeg = build_ffmpeg_zip(args.ffmpeg_zip, ffmpeg_output, args.ffmpeg_version)
    print(f"构建 sidecar 修复包：{sidecar_output.name}", flush=True)
    sidecar = build_sidecar_zip(args.sidecar_dir, sidecar_output, args.app_version)

    manifest_text = render_manifest(
        app_version=args.app_version,
        ffmpeg_tag=args.ffmpeg_tag,
        ffmpeg=ffmpeg,
        sidecar=sidecar,
    )
    args.manifest.parent.mkdir(parents=True, exist_ok=True)
    tmp_manifest = args.manifest.with_suffix(".dart.tmp")
    tmp_manifest.write_text(manifest_text, encoding="utf-8")
    tmp_manifest.replace(args.manifest)

    print(
        json.dumps(
            {"ffmpeg": ffmpeg, "sidecar": sidecar, "manifest": str(args.manifest)},
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
