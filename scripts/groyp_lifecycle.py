"""Stop a helper when Groyp Surfer quits.

The assistant bridge runs outside the sandbox (nohup from an Application
Scripts hook). Its parent is launchd, so closing the app does not signal it.
The helper watches the Groyp Surfer process and tears its children down when
that process is gone, including after a force quit.
"""

import os
import signal
import subprocess
import threading
import time
from pathlib import Path

_stop = threading.Event()


# The app's bundle id. Still "parallax": the sandbox container belongs to it. Matching by bundle id
# rather than process name finds the app under any name it was installed as, and never mistakes the
# Chromium Groyp Surfer (another app with the same name) for it.
APP_BUNDLE_ID = "local.personal.parallax"


def app_is_running():
    watched = os.environ.get("GROYP_WATCH_PID")
    if watched:
        try:
            os.kill(int(watched), 0)
        except (OSError, ValueError):
            return False
        return True
    try:
        result = subprocess.run(
            ["/usr/bin/lsappinfo", "find", f"bundleid={APP_BUNDLE_ID}"],
            capture_output=True,
            text=True,
        )
    except OSError:
        return True
    if result.returncode != 0:
        return True
    return bool(result.stdout.strip())


def descendant_pids(pid):
    """Process ids in the tree under `pid`, leaves first. Skips init and us."""
    if pid <= 1 or pid == os.getpid():
        return []
    found = []
    try:
        output = subprocess.run(
            ["/usr/bin/pgrep", "-P", str(pid)],
            capture_output=True,
            text=True,
        ).stdout
    except OSError:
        output = ""
    for line in output.split():
        try:
            child = int(line)
        except ValueError:
            continue
        found.extend(descendant_pids(child))
    found.append(pid)
    return found


def terminate_tree(pid):
    """SIGTERM the tree, then SIGKILL anything still alive."""
    pids = descendant_pids(pid)
    for child in pids:
        try:
            os.kill(child, signal.SIGTERM)
        except OSError:
            pass
    time.sleep(0.3)
    for child in pids:
        try:
            os.kill(child, 0)
        except OSError:
            continue
        try:
            os.kill(child, signal.SIGKILL)
        except OSError:
            pass


def clear_pidfile(path):
    path = Path(path)
    try:
        current = path.read_text().strip()
    except OSError:
        return
    if current == str(os.getpid()):
        try:
            path.unlink()
        except OSError:
            pass


def watch_until_quit(cleanup, exit_fn, interval=0.5):
    """Call `cleanup` then `exit_fn` once Groyp Surfer has been gone twice, or on stop.

    Two missed checks in a row avoid treating a single missed lookup as a quit.
    """
    missed = 0
    while not _stop.is_set():
        if app_is_running():
            missed = 0
        else:
            missed += 1
            if missed >= 2:
                break
        _stop.wait(interval)
    try:
        cleanup()
    finally:
        exit_fn(0)


def install(cleanup, interval=0.5):
    """Watch until Groyp Surfer quits or this process is signaled, then exit.

    The signal handler only sets a flag. The watcher thread runs cleanup.
    """

    def request_stop(signum, frame):
        _stop.set()

    signal.signal(signal.SIGTERM, request_stop)
    signal.signal(signal.SIGINT, request_stop)
    threading.Thread(
        target=watch_until_quit,
        args=(cleanup, os._exit, interval),
        name="groyp-lifetime",
        daemon=False,
    ).start()
