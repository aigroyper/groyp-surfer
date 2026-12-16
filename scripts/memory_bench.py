#!/usr/bin/env python3
"""Memory benchmark: the WebKit build of Groyp Surfer against the Chromium build.

Runs one workload on each browser and records the total physical footprint (the number
Activity Monitor shows as Memory) of the app plus every helper process at each step:

  cold     launched with one blank tab, after it settles
  loaded   the same public sites, each in its own tab, after the last one settles
  idle     after two minutes of nothing
  closed   after closing every tab but the first (leak check: does memory come back?)

Helpers are found by their *responsible* process, the way Activity Monitor and the kernel's
memory accounting do: WebKit's Web Content, Networking and GPU processes are XPC services whose
parent is launchd, but their responsible pid is the app. Chromium's helpers are its children
and also name it as responsible.

WebKit is driven by the DEBUG automation hook (`-NGAutomation`), so it needs a build that has
it: a Debug build, or Release built with SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG. Build it
with its own bundle id so it never shares a container with an installed copy. Chromium is a
separate instance of the installed app with its own --user-data-dir, driven over its local
DevTools HTTP endpoint (new tab, list, close). Neither touches an installed copy's profile.

    scripts/memory_bench.py --webkit "build/memaudit/Build/Products/Release/Groyp Surfer.app" \\
        --chromium "/Applications/Groyp Surfer Chromium.app" --runs 3 --out /tmp/membench

Each run is saved as JSON in --out; the table printed at the end is the median of the runs.
`--table DIR` prints the table again from saved runs.
"""

import argparse
import ctypes
import ctypes.util
import json
import os
import plistlib
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

STEPS = ["cold", "loaded", "idle", "closed"]

# A mix of public pages that need no sign-in: news, video, social, app-like, docs, shopping.
SITES = [
    "https://www.bbc.com/news",
    "https://www.theguardian.com/international",
    "https://www.youtube.com/watch?v=aqz-KE-bpKQ",
    "https://www.reddit.com/r/popular/",
    "https://github.com/apple/swift",
    "https://developer.mozilla.org/en-US/docs/Web/JavaScript",
    "https://en.wikipedia.org/wiki/Web_browser",
    "https://www.amazon.com/",
    "https://www.ebay.com/",
    "https://mastodon.social/explore",
]

# ---------------------------------------------------------------- process memory (libproc)

_libc = ctypes.CDLL(ctypes.util.find_library("System") or "/usr/lib/libSystem.B.dylib", use_errno=True)
_libc.proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
_libc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
_libc.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
_responsible = getattr(_libc, "responsibility_get_pid_responsible_for_pid", None)
if _responsible is not None:
    _responsible.argtypes = [ctypes.c_int]
    _responsible.restype = ctypes.c_int

RUSAGE_INFO_V0 = 0
# rusage_info_v0: uuid[16], then 7 uint64 counters, then ri_phys_footprint.
_FOOTPRINT_OFFSET = 16 + 7 * 8


def all_pids():
    count = _libc.proc_listallpids(None, 0)
    buf = (ctypes.c_int * (count + 64))()
    n = _libc.proc_listallpids(buf, ctypes.sizeof(buf))
    return [p for p in buf[: max(0, n)] if p > 0]


def pid_path(pid):
    buf = ctypes.create_string_buffer(4096)
    if _libc.proc_pidpath(pid, buf, ctypes.sizeof(buf)) <= 0:
        return ""
    return buf.value.decode("utf-8", "replace")


def footprint(pid):
    """Physical footprint in bytes (Activity Monitor's Memory column), or None."""
    buf = ctypes.create_string_buffer(512)
    if _libc.proc_pid_rusage(pid, RUSAGE_INFO_V0, buf) != 0:
        return None
    return int.from_bytes(buf.raw[_FOOTPRINT_OFFSET:_FOOTPRINT_OFFSET + 8], "little")


def responsible_pid(pid):
    return _responsible(pid) if _responsible is not None else -1


def parent_pid(pid):
    out = subprocess.run(["/bin/ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return int(out) if out.isdigit() else -1


def kind_of(path, app_pid, pid):
    """What a process is: the app, one of its engine's helpers, or a system service it uses."""
    name = os.path.basename(path)
    if pid == app_pid:
        return "App"
    for key, label in (("WebKit.WebContent", "WebContent"), ("WebKit.Networking", "Networking"),
                       ("WebKit.GPU", "GPU")):
        if key in path:
            return label
    if "Helper" in name and ".app/" in path and not path.startswith("/System/"):
        if "Renderer" in name:
            return "Renderer"
        return "Helper"
    # An Apple XPC service the app started (audio, Metal compiler, ...). Activity Monitor lists
    # these under their own names; they are kept out of `total` and counted in `total_all`.
    return "System"


def process_tree(app_pid):
    """The app and every process it is responsible for (or is the parent of)."""
    procs = []
    for pid in all_pids():
        if pid == app_pid or responsible_pid(pid) == app_pid:
            procs.append(pid)
    # Fallback when the responsibility call is missing: direct children.
    if _responsible is None:
        procs += [p for p in all_pids() if p != app_pid and parent_pid(p) == app_pid]
    return sorted(set(procs))


def sample(app_pid, samples=3, gap=1.0):
    """Median of a few readings of the tree, with the last per-process breakdown. `total` is the
    browser's own processes (the app and its engine's helpers); `total_all` adds system services."""
    totals, totals_all, last = [], [], []
    for i in range(samples):
        rows = []
        for pid in process_tree(app_pid):
            fp = footprint(pid)
            if fp is None:
                continue
            path = pid_path(pid)
            rows.append({"pid": pid, "kind": kind_of(path, app_pid, pid), "path": path, "footprint": fp})
        totals.append(sum(r["footprint"] for r in rows if r["kind"] != "System"))
        totals_all.append(sum(r["footprint"] for r in rows))
        last = rows
        if i + 1 < samples:
            time.sleep(gap)
    by_kind = {}
    for r in last:
        by_kind[r["kind"]] = by_kind.get(r["kind"], 0) + r["footprint"]
    return {"total": int(statistics.median(totals)), "total_all": int(statistics.median(totals_all)),
            "processes": sum(1 for r in last if r["kind"] != "System"), "by_kind": by_kind, "rows": last,
            "time": time.time()}


def launch(app, args, match):
    """Starts a new instance of `app` through LaunchServices (`open -n`), so it is its own
    responsible process, as when the person opens it. A process started straight from a shell
    would hand its helpers' responsibility to the shell's app instead. Returns the new pid:
    the one running the app's executable whose arguments contain `match`."""
    app = os.path.abspath(app)
    binary = os.path.realpath(next((Path(app) / "Contents/MacOS").iterdir()))
    before = set(all_pids())
    subprocess.run(["/usr/bin/open", "-n", "-a", str(app), "--args", *args], check=True)
    for _ in range(150):
        for pid in set(all_pids()) - before:
            if os.path.realpath(pid_path(pid)) != binary:
                continue
            argv = subprocess.run(["/bin/ps", "-ww", "-o", "args=", "-p", str(pid)],
                                  capture_output=True, text=True).stdout
            if match in argv and "--type=" not in argv:
                return pid
        time.sleep(0.2)
    sys.exit(f"{app} did not start")


def wait_for_exit(pid, timeout):
    end = time.time() + timeout
    while time.time() < end:
        try:
            os.kill(pid, 0)
        except OSError:
            return True
        time.sleep(0.2)
    return False


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def stop(pid):
    """Stops the instance this script started, by its own pid only."""
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return
    if not wait_for_exit(pid, 15):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
        wait_for_exit(pid, 5)


# ---------------------------------------------------------------- WebKit (automation hook)

def webkit_bundle_id(app):
    with open(Path(app) / "Contents/Info.plist", "rb") as f:
        return plistlib.load(f).get("CFBundleIdentifier", "")


HOLD = 5  # seconds the WebKit script waits after a mark while this script samples


def webkit_script(sites, settle, per_site, idle, memory_saver):
    cmds = [f"wait:{settle}", "mark:cold", f"wait:{HOLD}"]
    for i, url in enumerate(sites):
        if i:
            cmds.append("newtab")
        cmds += [f"type:{url}", f"wait:{per_site}"]
    cmds += ["muteall", "select:0", f"wait:{settle}", "live", "mark:loaded", f"wait:{HOLD}"]
    if memory_saver:
        # Memory Saver: every background tab goes to sleep, as the idle timer or low memory would.
        cmds.append("sleepall")
    cmds += [f"wait:{idle}", "mark:idle", f"wait:{HOLD}", "closeothers", f"wait:{settle}", "live",
             "mark:closed", f"wait:{HOLD}", "quit"]
    return "|".join(cmds)


def run_webkit(app, sites, settle, per_site, idle, memory_saver, log):
    bundle = webkit_bundle_id(app)
    if bundle in ("", "local.personal.parallax"):
        sys.exit(f"refusing to run {app}: build it with its own PRODUCT_BUNDLE_IDENTIFIER (got {bundle!r})")
    log_file = Path.home() / "Library/Containers" / bundle / "Data/tmp/ng-automation/automation.log"
    if log_file.exists():
        log_file.unlink()
    script = webkit_script(sites, settle, per_site, idle, memory_saver)
    pid = launch(app, ["-NGAutomation", script], "-NGAutomation")
    results, seen = {}, 0
    deadline = time.time() + settle * 6 + per_site * len(sites) + idle + 240
    try:
        while len([k for k in results if k in STEPS]) < len(STEPS) and time.time() < deadline and alive(pid):
            time.sleep(0.25)
            if not log_file.exists():
                continue
            lines = log_file.read_text(errors="replace").splitlines()
            for line in lines[seen:]:
                if line.strip().startswith("live "):
                    # Tabs, web views and windows still alive (the automation's `live` command).
                    live = dict(kv.split("=") for kv in line.split()[1:])
                    results.setdefault("_live", []).append({k: int(v) for k, v in live.items()})
                if line.startswith("MARK "):
                    step = line.split()[1]
                    results[step] = sample(pid)
                    log(f"  webkit{'+saver' if memory_saver else ''} {step}: {fmt(results[step]['total'])}"
                        f" in {results[step]['processes']} processes")
            seen = len(lines)
        wait_for_exit(pid, 30)
    finally:
        if alive(pid):
            stop(pid)
    return results


# ---------------------------------------------------------------- Chromium (DevTools HTTP)

def devtools(port, path, method="GET"):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", method=method)
    with urllib.request.urlopen(req, timeout=10) as r:
        body = r.read().decode()
    return json.loads(body) if body.strip().startswith(("{", "[")) else body


def run_chromium(app, sites, settle, per_site, idle, profile_root, log):
    data_dir = Path(tempfile.mkdtemp(prefix="chromium-bench-", dir=os.path.abspath(profile_root)))
    pid = launch(app, [f"--user-data-dir={data_dir}", "--no-first-run", "--no-default-browser-check",
                       "--use-mock-keychain", "--password-store=basic", "--remote-debugging-port=0",
                       "--mute-audio", "about:blank"], f"--user-data-dir={data_dir}")
    results = {}
    try:
        port_file = data_dir / "DevToolsActivePort"
        for _ in range(100):
            if port_file.exists() and port_file.read_text().strip():
                break
            time.sleep(0.2)
        port = int(port_file.read_text().split()[0])
        time.sleep(settle)
        results["cold"] = sample(pid)
        log(f"  chromium cold: {fmt(results['cold']['total'])} in {results['cold']['processes']} processes")
        first = [t for t in devtools(port, "/json/list") if t.get("type") == "page"]
        keep = first[0]["id"] if first else None
        for i, url in enumerate(sites):
            if i == 0 and keep:
                # The blank tab takes the first site, as the WebKit run's start page does.
                devtools(port, "/json/new?" + urllib.parse.quote(url, safe=":/?=&%"), method="PUT")
                devtools(port, f"/json/close/{keep}")
                keep = None
            else:
                devtools(port, "/json/new?" + urllib.parse.quote(url, safe=":/?=&%"), method="PUT")
            time.sleep(per_site)
        pages = [t for t in devtools(port, "/json/list") if t.get("type") == "page"]
        if pages:
            devtools(port, f"/json/activate/{pages[-1]['id']}")
        time.sleep(settle)
        results["loaded"] = sample(pid)
        log(f"  chromium loaded: {fmt(results['loaded']['total'])} in {results['loaded']['processes']} processes")
        time.sleep(idle)
        results["idle"] = sample(pid)
        log(f"  chromium idle: {fmt(results['idle']['total'])} in {results['idle']['processes']} processes")
        pages = [t for t in devtools(port, "/json/list") if t.get("type") == "page"]
        # /json/list is most recent first: keep the oldest tab, the first site.
        for t in pages[:-1]:
            devtools(port, f"/json/close/{t['id']}")
        time.sleep(settle)
        results["closed"] = sample(pid)
        log(f"  chromium closed: {fmt(results['closed']['total'])} in {results['closed']['processes']} processes")
    finally:
        stop(pid)
        shutil.rmtree(data_dir, ignore_errors=True)
    return results


# ---------------------------------------------------------------- reporting

def fmt(n):
    return f"{n / 1_048_576:,.0f} MB" if n is not None else "-"


def table(runs):
    """Median of each browser's runs at each step, as a text table."""
    by_browser = {}
    for run in runs:
        by_browser.setdefault(run["browser"], []).append(run)
    names = sorted(by_browser)
    head = f"{'step':<8}" + "".join(f"{n + f' (n={len(by_browser[n])})':>28}" for n in names)
    lines = [head, "-" * len(head)]
    for step in STEPS:
        row = f"{step:<8}"
        for n in names:
            vals = [r["steps"][step]["total"] for r in by_browser[n] if step in r["steps"]]
            procs = [r["steps"][step]["processes"] for r in by_browser[n] if step in r["steps"]]
            cell = f"{fmt(statistics.median(vals))} / {int(statistics.median(procs))} procs" if vals else "-"
            row += f"{cell:>28}"
        lines.append(row)
    return "\n".join(lines)


def say(line):
    print(line, flush=True)


def load_runs(directory):
    return [json.loads(p.read_text()) for p in sorted(Path(directory).glob("*.json"))]


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--webkit", help="a Groyp Surfer .app built with the automation hook and its own bundle id")
    ap.add_argument("--chromium", help="Groyp Surfer Chromium.app (a separate instance is started)")
    ap.add_argument("--runs", type=int, default=2)
    ap.add_argument("--memory-saver", action="store_true", help="also run WebKit with every background tab asleep")
    ap.add_argument("--settle", type=float, default=20, help="seconds to let each step settle")
    ap.add_argument("--per-site", type=float, default=8, help="seconds to give each site to load")
    ap.add_argument("--idle", type=float, default=120, help="seconds of idle before the idle reading")
    ap.add_argument("--sites", help="a file with one URL per line (default: the built-in list)")
    ap.add_argument("--label", default="", help="added to the browser name in results (e.g. 'after')")
    ap.add_argument("--out", default="membench-results")
    ap.add_argument("--table", metavar="DIR", help="print the table for saved runs and exit")
    args = ap.parse_args(argv)

    if args.table:
        print(table(load_runs(args.table)))
        return 0
    if not args.webkit and not args.chromium:
        ap.error("give --webkit and/or --chromium")
    sites = SITES
    if args.sites:
        sites = [l.strip() for l in Path(args.sites).read_text().splitlines() if l.strip() and not l.startswith("#")]
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    suffix = f"-{args.label}" if args.label else ""

    plan = []
    for i in range(args.runs):
        if args.webkit:
            plan.append(("webkit" + suffix, i, False))
            if args.memory_saver:
                plan.append(("webkit-saver" + suffix, i, True))
        if args.chromium:
            plan.append(("chromium" + suffix, i, None))

    for browser, i, saver in plan:
        print(f"run {i + 1}/{args.runs} {browser}", flush=True)
        if saver is None:
            steps = run_chromium(args.chromium, sites, args.settle, args.per_site, args.idle, out, say)
        else:
            steps = run_webkit(args.webkit, sites, args.settle, args.per_site, args.idle, saver, say)
        live = steps.pop("_live", None)
        record = {"browser": browser, "run": i + 1, "sites": sites, "settle": args.settle,
                  "per_site": args.per_site, "idle": args.idle, "steps": steps}
        if live:
            record["live"] = live
        (out / f"{browser}-{i + 1}-{int(time.time())}.json").write_text(json.dumps(record, indent=1))
        time.sleep(5)

    print()
    print(table(load_runs(out)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
