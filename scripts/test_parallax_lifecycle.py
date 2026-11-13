#!/usr/bin/env python3
"""Helpers must exit when Parallax does, and must take their children with them."""

import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))

import parallax_lifecycle as life


def test_watch_pid_reports_a_live_and_a_dead_process():
    previous = os.environ.get("PARALLAX_WATCH_PID")
    proc = subprocess.Popen(["/bin/sleep", "30"])
    try:
        os.environ["PARALLAX_WATCH_PID"] = str(proc.pid)
        assert life.app_is_running()
        proc.kill()
        proc.wait(timeout=2)
        assert not life.app_is_running()
    finally:
        if proc.poll() is None:
            proc.kill()
        if previous is None:
            os.environ.pop("PARALLAX_WATCH_PID", None)
        else:
            os.environ["PARALLAX_WATCH_PID"] = previous


def test_terminate_tree_kills_a_grandchild():
    # A shell owns a sleep. Killing the shell's tree must take the sleep too.
    proc = subprocess.Popen(["/bin/bash", "-c", "sleep 60 & wait"])
    grandchild = None
    for _ in range(30):
        out = subprocess.run(
            ["/usr/bin/pgrep", "-P", str(proc.pid)],
            capture_output=True,
            text=True,
        ).stdout.split()
        if out:
            grandchild = int(out[0])
            break
        time.sleep(0.05)
    assert grandchild, "worker did not start a child"
    life.terminate_tree(proc.pid)
    assert proc.wait(timeout=2) is not None
    try:
        os.kill(grandchild, 0)
        alive = True
    except OSError:
        alive = False
    assert not alive


def test_watch_loop_cleans_up_after_the_app_exits():
    app = subprocess.Popen(["/bin/sleep", "60"])
    cleaned = []
    exited = []
    previous = os.environ.get("PARALLAX_WATCH_PID")
    os.environ["PARALLAX_WATCH_PID"] = str(app.pid)
    life._stop.clear()

    def cleanup():
        cleaned.append(True)

    def exit_fn(code):
        exited.append(code)

    import threading
    thread = threading.Thread(target=life.watch_until_quit, args=(cleanup, exit_fn, 0.05))
    thread.start()
    time.sleep(0.12)
    assert cleaned == []
    app.kill()
    app.wait(timeout=2)
    thread.join(timeout=2)
    try:
        assert cleaned == [True]
        assert exited == [0]
        assert not thread.is_alive()
    finally:
        if previous is None:
            os.environ.pop("PARALLAX_WATCH_PID", None)
        else:
            os.environ["PARALLAX_WATCH_PID"] = previous
        life._stop.clear()


def test_clear_pidfile_removes_only_our_pid():
    path = Path(__file__).resolve().parent / "build-lifecycle-test.pid"
    try:
        path.write_text(str(os.getpid()))
        life.clear_pidfile(path)
        assert not path.exists()
        path.write_text("999999")
        life.clear_pidfile(path)
        assert path.read_text() == "999999"
    finally:
        path.unlink(missing_ok=True)


def main():
    test_watch_pid_reports_a_live_and_a_dead_process()
    test_terminate_tree_kills_a_grandchild()
    test_watch_loop_cleans_up_after_the_app_exits()
    test_clear_pidfile_removes_only_our_pid()
    print("ok")


def load_tests(loader, tests, pattern):
    """Lets `python3 -m unittest discover -s scripts` run these plain test functions."""
    import unittest
    suite = unittest.TestSuite()
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            suite.addTest(unittest.FunctionTestCase(fn, description=name))
    return suite


if __name__ == "__main__":
    main()
