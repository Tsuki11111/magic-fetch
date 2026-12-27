"""进程级共享 SSLContext：避免每个 httpx.AsyncClient 各自加载一遍 CA 证书。

Windows 上创建一次默认 SSLContext 约 0.3s；侧车启动会构造 7 个音源 + 流代理 +
下载管理 + 视频下载器 + 视频链接规范化共 11 个客户端，各自新建会拖慢启动约 3s。
"""

from __future__ import annotations

import functools
import os
import ssl

import certifi


@functools.lru_cache(maxsize=1)
def shared_ssl_context() -> ssl.SSLContext:
    """返回进程内复用的 SSLContext，校验策略与 httpx 默认一致（支持 SSL_CERT_FILE/DIR）。"""
    cert_file = os.environ.get("SSL_CERT_FILE")
    cert_dir = os.environ.get("SSL_CERT_DIR")
    if cert_file:
        return ssl.create_default_context(cafile=cert_file)
    if cert_dir:
        return ssl.create_default_context(capath=cert_dir)
    return ssl.create_default_context(cafile=certifi.where())
