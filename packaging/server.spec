# -*- mode: python ; coding: utf-8 -*-
"""PyInstaller 打包配置：onedir + windowed 生成 magic-fetch-server。"""

import os

from PyInstaller.utils.hooks import collect_submodules

ROOT = os.path.abspath(os.path.join(SPECPATH, ".."))

# uvicorn 通过字符串动态导入协议/事件循环实现，必须显式收集；
# yt-dlp 的提取器按模块名动态加载，整包收集确保冻结版能解析 B 站
hiddenimports = collect_submodules("uvicorn") + collect_submodules("yt_dlp") + [
    "uvicorn.logging",
    "uvicorn.loops.auto",
    "uvicorn.protocols.http.auto",
    "uvicorn.protocols.websockets.auto",
    "uvicorn.lifespan.on",
]

a = Analysis(
    [os.path.join(ROOT, "music_fetch", "__main__.py")],
    pathex=[ROOT],
    binaries=[],
    datas=[
        (
            os.path.join(ROOT, "music_fetch", "library", "migrations"),
            os.path.join("music_fetch", "library", "migrations"),
        )
    ],
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=[],
    noarchive=False,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="magic-fetch-server",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
)

coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name="magic-fetch-server",
)
