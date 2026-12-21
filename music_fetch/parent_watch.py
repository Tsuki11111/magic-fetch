"""父进程看门狗：Flutter 退出/崩溃后让 sidecar 自动退出，避免孤儿进程。"""

from __future__ import annotations

import os
import sys
import threading
import time


def is_process_alive(pid: int) -> bool:
    """检查进程是否存活。Windows 用 OpenProcess + WaitForSingleObject（绝不用 os.kill(pid, 0)）。"""
    if pid <= 0:
        return False
    if sys.platform == "win32":
        import ctypes

        synchronize = 0x00100000
        wait_timeout = 0x00000102
        kernel32 = ctypes.windll.kernel32
        handle = kernel32.OpenProcess(synchronize, False, pid)
        if not handle:
            return False
        try:
            return kernel32.WaitForSingleObject(handle, 0) == wait_timeout
        finally:
            kernel32.CloseHandle(handle)
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def start_parent_watchdog(parent_pid: int, *, interval: float = 0.5) -> threading.Thread:
    """后台线程轮询父进程；父进程消失时立即退出当前进程。"""

    def _watch() -> None:
        while True:
            time.sleep(interval)
            if not is_process_alive(parent_pid):
                os._exit(0)

    thread = threading.Thread(target=_watch, name="parent-watchdog", daemon=True)
    thread.start()
    return thread
