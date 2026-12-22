import os

from magic_fetch.parent_watch import is_process_alive, start_parent_watchdog


def test_is_process_alive_for_current_process() -> None:
    assert is_process_alive(os.getpid()) is True


def test_is_process_alive_for_missing_process() -> None:
    assert is_process_alive(0) is False
    assert is_process_alive(-1) is False
    # 一个几乎不可能存在的 PID
    assert is_process_alive(999_999_999) is False


def test_start_parent_watchdog_returns_daemon_thread() -> None:
    thread = start_parent_watchdog(os.getpid(), interval=0.05)
    assert thread.daemon is True
    assert thread.is_alive()
