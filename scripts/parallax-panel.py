#!/usr/bin/env python3
"""Localhost bridge between the Parallax assistant column and a headless CLI.

The sandboxed app cannot exec grok or claude. scripts/install.sh installs
start-panel-bridge, and that hook runs this process outside the sandbox.
It binds 127.0.0.1, writes panel.json (port and the agent bearer token) next
to agent.json, and speaks newline-delimited JSON.

App to bridge: turn (id, backend, session, text, token), stop (id, token).
Bridge to app: text (id, delta), tool (id, name, detail, state),
done (id, session), error (id, text).

Grok has no per-invocation MCP flag. This process gives that one CLI a
GROK_HOME whose config.toml names only parallax-panel-mcp.py. The user's
~/.grok/config.toml server named parallax is not rewritten.
Claude is pointed at the same wrapper with --mcp-config and --strict-mcp-config.

Argv that worked against grok 1.0.77 and claude 2.1.319 is recorded in
scripts/panel-cli-spike.md.
"""

import json
import os
import signal
import socket
import subprocess
import sys
import threading
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import parallax_lifecycle as lifecycle

CONTAINER = Path.home() / "Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax"
FALLBACK = Path.home() / "Library/Application Support/Parallax"
CLI_ROOT_DEFAULT = FALLBACK / "panel-cli"
WRAPPER = Path(__file__).resolve().with_name("parallax-panel-mcp.py")
PIDFILE = Path(__file__).resolve().parents[1] / "build" / "panel.pid"

GROK_REMOVED = ",".join([
    "run_terminal_cmd", "run_terminal_command", "write", "search_replace", "StrReplace",
    "EditNotebook", "Delete", "read_file", "hashline_read", "grep", "hashline_grep",
    "list_dir", "web_search", "web_fetch", "task", "spawn_subagent", "Agent",
])
CLAUDE_REMOVED = "Bash,PowerShell,Edit,Write,NotebookEdit,MultiEdit,Read,Glob,Grep"

# Recorded from the spike. Grok attaches MCP through GROK_HOME, not a flag.
GROK_ARGV_FLAGS = ["--verbatim", "--output-format", "streaming-json"]
CLAUDE_ARGV_FLAGS = ["--output-format", "stream-json"]


def status_dir():
    override = os.environ.get("PARALLAX_PANEL_DIR")
    if override:
        return Path(override)
    agent = CONTAINER / "agent.json"
    if agent.exists():
        return CONTAINER
    if (FALLBACK / "agent.json").exists():
        return FALLBACK
    return CONTAINER


def cli_root():
    override = os.environ.get("PARALLAX_PANEL_DIR")
    if override:
        return Path(override) / "cli"
    return CLI_ROOT_DEFAULT


def load_token(directory):
    try:
        return json.loads((directory / "agent.json").read_text()).get("token") or ""
    except (OSError, json.JSONDecodeError):
        return ""


def executable(path):
    return bool(path) and os.path.isfile(path) and os.access(path, os.X_OK)


def discover(override_env, names, candidates):
    override = os.environ.get(override_env)
    if override:
        return override if executable(override) or os.environ.get("PARALLAX_PANEL_DIR") else ""
    for candidate in candidates:
        expanded = str(Path(candidate).expanduser())
        if executable(expanded):
            return expanded
    path = os.environ.get("PATH", "")
    for directory in path.split(":"):
        for name in names:
            found = str(Path(directory) / name)
            if executable(found):
                return found
    return ""


def grok_bin():
    return discover("PARALLAX_PANEL_GROK_BIN", ["grok"], ["~/.grok/bin/grok"])


def claude_bin():
    return discover("PARALLAX_PANEL_CLAUDE_BIN", ["claude"], ["~/.local/bin/claude"])


def toml_string(value):
    return json.dumps(str(value))


def ensure_grok_home(root):
    """A config directory used only by the column's Grok process."""
    home = root / "grok-home"
    home.mkdir(parents=True, exist_ok=True)
    cwd = root / "cwd"
    cwd.mkdir(parents=True, exist_ok=True)
    auth = Path.home() / ".grok" / "auth.json"
    link = home / "auth.json"
    if auth.exists() and not link.exists() and not os.environ.get("PARALLAX_PANEL_DIR"):
        try:
            link.symlink_to(auth)
        except OSError:
            pass
    # trusted_folders.toml is separate. config.toml only names the panel server.
    (home / "config.toml").write_text(
        "\n".join([
            "[cli]",
            "auto_update = false",
            "",
            "[mcp_servers.parallax-panel]",
            'command = "/usr/bin/python3"',
            f"args = [{toml_string(WRAPPER)}]",
            "enabled = true",
            "",
        ])
    )
    folder = json.dumps(str(cwd))
    (home / "trusted_folders.toml").write_text(
        f"[folders.{folder}]\ntrusted = true\n"
    )
    return home, cwd


def ensure_claude_config(root):
    directory = root / "claude"
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / "mcp.json"
    path.write_text(json.dumps({
        "mcpServers": {
            "parallax-panel": {
                "command": "/usr/bin/python3",
                "args": [str(WRAPPER)],
            }
        }
    }))
    return path


def grok_command(binary, prompt, session, home, cwd):
    argv = [binary, "-p", prompt, *GROK_ARGV_FLAGS,
            "--disallowed-tools", GROK_REMOVED,
            "--permission-mode", "bypassPermissions",
            "--always-approve",
            "--no-subagents",
            "--cwd", str(cwd)]
    if session:
        argv.extend(["--resume", session])
    env = os.environ.copy()
    env["GROK_HOME"] = str(home)
    env.pop("PARALLAX_VIA", None)
    return argv, env


def claude_command(binary, prompt, session, mcp_config, cwd):
    # cwd is the process working directory (Popen). Claude has no --cwd flag.
    del cwd
    # stream-json with -p requires --verbose on Claude Code 2.1.319.
    argv = [binary, "-p", prompt, "--verbose", *CLAUDE_ARGV_FLAGS,
            "--include-partial-messages",
            "--mcp-config", str(mcp_config),
            "--strict-mcp-config",
            "--disallowedTools", CLAUDE_REMOVED,
            "--permission-mode", "bypassPermissions"]
    if session:
        argv.extend(["--resume", session])
    env = os.environ.copy()
    env.pop("PARALLAX_VIA", None)
    return argv, env


def tool_parts(tool_name, raw):
    name = tool_name or "tool"
    if "__" in name:
        name = name.split("__")[-1] or name
    labels = {
        "read_page": "Read page",
        "click": "Click",
        "type_text": "Type",
        "press_key": "Press",
        "navigate": "Open",
        "new_tab": "New tab",
        "close_tab": "Close tab",
        "screenshot": "Screenshot",
        "eval": "Run script",
        "list_tabs": "List tabs",
        "back": "Back",
        "forward": "Forward",
        "reload": "Reload",
        "select_tab": "Select tab",
        "ask_grok": "Draft",
        "read_grok": "Read column",
        "grok_panel": "Column",
        "status": "Status",
        "stop": "Stop",
    }
    label = labels.get(name, name.replace("_", " ").strip().capitalize() or "Tool")
    detail = ""
    if isinstance(raw, dict):
        for key in ("ref", "url", "key", "text", "selector"):
            value = raw.get(key)
            if isinstance(value, str) and value.strip():
                detail = value.strip()[:80]
                break
    return label, detail


def is_denied(payload):
    if payload is None:
        return False
    text = payload if isinstance(payload, str) else json.dumps(payload, ensure_ascii=False)
    lowered = text.lower()
    return "you denied this action" in lowered or "denied this action" in lowered


def map_state(status, payload):
    if is_denied(payload):
        return "denied"
    name = (status or "").lower()
    if name in ("in_progress", "running", "pending", "started"):
        return "running"
    if not name:
        return None
    return "done"


class StreamParser:
    """Turns one CLI's stdout into bridge events. Text chunks append."""

    def __init__(self):
        self.tools = {}
        self.session = ""
        self.saw_terminal = False
        self.text_acc = ""

    def text_delta(self, chunk):
        if not chunk:
            return ""
        if self.text_acc and chunk.startswith(self.text_acc):
            delta = chunk[len(self.text_acc):]
            self.text_acc = chunk
            return delta
        self.text_acc += chunk
        return chunk

    def reset_text(self):
        self.text_acc = ""

    def feed(self, line):
        line = line.strip()
        if not line:
            return []
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            return []
        if not isinstance(obj, dict):
            return []
        kind = obj.get("type")
        events = []
        if kind == "text":
            delta = self.text_delta(obj.get("data") or obj.get("delta") or "")
            if delta:
                events.append({"type": "text", "delta": delta})
        elif kind == "tool_call":
            self.reset_text()
            call_id = obj.get("toolCallId") or obj.get("id") or ""
            tool_name = obj.get("toolName") or obj.get("name") or ""
            if tool_name == "search_tool":
                if call_id:
                    self.tools[call_id] = None
            else:
                raw = obj.get("rawInput") or obj.get("input") or {}
                if tool_name == "use_tool" and isinstance(raw, dict):
                    label, detail = tool_parts(raw.get("tool_name"), raw.get("tool_input") if isinstance(raw.get("tool_input"), dict) else {})
                else:
                    label, detail = tool_parts(tool_name, raw)
                if call_id:
                    self.tools[call_id] = (label, detail)
                events.append({"type": "tool", "name": label, "detail": detail, "state": map_state(obj.get("status") or "in_progress", obj.get("rawOutput"))})
        elif kind == "tool_call_update":
            call_id = obj.get("toolCallId") or obj.get("id")
            stored = self.tools.get(call_id, ("Tool", ""))
            if stored is not None:
                label, detail = stored
                payload = obj.get("rawOutput")
                if payload is None:
                    payload = obj.get("content")
                state = map_state(obj.get("status"), payload)
                if state:
                    events.append({"type": "tool", "name": label, "detail": detail, "state": state})
        elif kind == "end":
            self.session = obj.get("sessionId") or obj.get("session_id") or self.session
            self.saw_terminal = True
            events.append({"type": "done", "session": self.session})
        elif kind == "error":
            self.saw_terminal = True
            events.append({"type": "error", "text": str(obj.get("message") or obj.get("error") or "The assistant stopped")[:500]})
        elif kind == "stream_event":
            delta = stream_event_text(obj.get("event") or {})
            if delta:
                piece = self.text_delta(delta)
                if piece:
                    events.append({"type": "text", "delta": piece})
        elif kind == "assistant":
            message = obj.get("message") or {}
            self.session = obj.get("session_id") or self.session
            content = message.get("content")
            if isinstance(content, str):
                delta = self.text_delta(content)
                if delta:
                    events.append({"type": "text", "delta": delta})
            elif isinstance(content, list):
                for block in content:
                    if not isinstance(block, dict):
                        continue
                    if block.get("type") == "text":
                        delta = self.text_delta(block.get("text") or "")
                        if delta:
                            events.append({"type": "text", "delta": delta})
                    elif block.get("type") == "tool_use":
                        self.reset_text()
                        label, detail = tool_parts(block.get("name"), block.get("input"))
                        call_id = block.get("id") or label
                        self.tools[call_id] = (label, detail)
                        events.append({"type": "tool", "name": label, "detail": detail, "state": "running"})
        elif kind == "user":
            message = obj.get("message") or {}
            content = message.get("content")
            blocks = content if isinstance(content, list) else []
            for block in blocks:
                if not isinstance(block, dict) or block.get("type") != "tool_result":
                    continue
                call_id = block.get("tool_use_id")
                label, detail = self.tools.get(call_id, ("Tool", ""))
                payload = block.get("content")
                state = "denied" if block.get("is_error") and is_denied(payload) else map_state("completed", payload)
                if is_denied(payload):
                    state = "denied"
                events.append({"type": "tool", "name": label, "detail": detail, "state": state})
        elif kind == "system" and obj.get("subtype") == "init":
            self.session = obj.get("session_id") or self.session
        elif kind == "result":
            self.session = obj.get("session_id") or self.session
            self.saw_terminal = True
            if obj.get("is_error") or obj.get("subtype") not in (None, "success"):
                events.append({"type": "error", "text": str(obj.get("result") or obj.get("error") or "The assistant stopped")[:500]})
            else:
                # The final result repeats text already streamed. Don't append it again.
                events.append({"type": "done", "session": self.session})
        return events

    def finish(self, code, stderr, stopped):
        if self.saw_terminal:
            return []
        if stopped or code == 0:
            self.saw_terminal = True
            return [{"type": "done", "session": self.session}]
        text = ""
        for line in (stderr or "").splitlines():
            line = line.strip()
            if line:
                text = line
        if not text:
            text = f"The assistant stopped ({code})"
        self.saw_terminal = True
        return [{"type": "error", "text": text[:500]}]


def stream_event_text(event):
    if not isinstance(event, dict):
        return ""
    delta = event.get("delta") or {}
    if isinstance(delta, dict):
        if delta.get("type") in ("text_delta", "input_json_delta"):
            if delta.get("type") == "text_delta":
                return delta.get("text") or ""
        return ""
    return ""


class Bridge:
    def __init__(self):
        self.procs = {}
        self.lock = threading.Lock()
        self.token = ""
        self.app_send = None
        self.pending = {}
        self.app_lock = threading.Lock()

    def write_status(self, directory, port):
        body = {
            "port": port,
            "token": self.token,
            "grok": grok_bin(),
            "claude": claude_bin(),
        }
        path = directory / "panel.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(body, indent=2) + "\n")
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass

    def _stop_children(self):
        try:
            procs = list(self.procs.values())
        except RuntimeError:
            procs = []
        for proc in procs:
            kill_proc(proc)
            lifecycle.terminate_tree(proc.pid)
        lifecycle.clear_pidfile(PIDFILE)

    def serve(self):
        lifecycle.install(self._stop_children)
        directory = status_dir()
        directory.mkdir(parents=True, exist_ok=True)
        self.token = load_token(directory)
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("127.0.0.1", 0))
        sock.listen(8)
        port = sock.getsockname()[1]
        self.write_status(directory, port)
        while True:
            conn, _ = sock.accept()
            threading.Thread(target=self.client, args=(conn,), daemon=True).start()

    def client(self, conn):
        send_lock = threading.Lock()

        def send(obj):
            data = (json.dumps(obj, ensure_ascii=False) + "\n").encode()
            with send_lock:
                try:
                    conn.sendall(data)
                except OSError:
                    pass

        buf = b""
        try:
            while True:
                chunk = conn.recv(256 * 1024)
                if not chunk:
                    break
                buf += chunk
                while b"\n" in buf:
                    raw, buf = buf.split(b"\n", 1)
                    line = raw.strip()
                    if not line:
                        continue
                    try:
                        msg = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if not isinstance(msg, dict):
                        continue
                    if msg.get("token") != self.token or not self.token:
                        send({"type": "error", "id": msg.get("id") or "", "text": "Unauthorized"})
                        continue
                    kind = msg.get("type")
                    if kind in ("turn", "attach", "tool_result", "stop"):
                        self.note_app(send)
                    if kind == "turn":
                        threading.Thread(target=self.run_turn, args=(msg, send), daemon=True).start()
                    elif kind == "stop":
                        self.stop(msg.get("id") or "")
                    elif kind == "tool_result":
                        self.finish_call(msg)
                    elif kind == "call":
                        threading.Thread(target=self.relay_call, args=(msg, send), daemon=True).start()
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def note_app(self, send):
        with self.app_lock:
            self.app_send = send

    def finish_call(self, msg):
        call_id = str(msg.get("id") or "")
        with self.app_lock:
            pending = self.pending.pop(call_id, None)
        if not pending:
            return
        event, box = pending
        box["result"] = msg.get("result") if isinstance(msg.get("result"), dict) else {
            "ok": False, "error": "No result",
        }
        event.set()

    def relay_call(self, msg, reply):
        call_id = str(msg.get("id") or "")
        name = msg.get("name") or ""
        arguments = msg.get("arguments") if isinstance(msg.get("arguments"), dict) else {}
        event = threading.Event()
        box = {}
        with self.app_lock:
            send = self.app_send
            self.pending[call_id] = (event, box)
        if send is None:
            with self.app_lock:
                self.pending.pop(call_id, None)
            reply({"type": "tool_result", "id": call_id, "result": {
                "ok": False, "error": "The assistant column isn't connected.",
            }})
            return
        send({
            "type": "tool_call", "id": call_id, "name": name, "arguments": arguments,
        })
        if not event.wait(120):
            with self.app_lock:
                self.pending.pop(call_id, None)
            result = {"ok": False, "error": "You denied this action"}
        else:
            result = box.get("result") or {"ok": False, "error": "No result"}
        reply({"type": "tool_result", "id": call_id, "result": result})

    def stop(self, turn_id):
        with self.lock:
            proc = self.procs.get(turn_id)
        if not proc:
            return
        proc.stopped = True
        kill_proc(proc)

    def run_turn(self, msg, send):
        turn_id = str(msg.get("id") or "")
        backend = msg.get("backend") or ""
        session = msg.get("session") or ""
        text = msg.get("text") or ""

        def emit(event):
            event = dict(event)
            event["id"] = turn_id
            send(event)

        if backend not in ("grok", "claude"):
            emit({"type": "error", "text": "Choose Grok or Claude in the column."})
            return
        if not text.strip():
            emit({"type": "error", "text": "Need prompt"})
            return
        root = cli_root()
        root.mkdir(parents=True, exist_ok=True)
        try:
            if backend == "grok":
                binary = grok_bin()
                if not binary:
                    emit({"type": "error", "text": "Grok Build was not found."})
                    return
                home, cwd = ensure_grok_home(root)
                argv, env = grok_command(binary, text, session, home, cwd)
            else:
                binary = claude_bin()
                if not binary:
                    emit({"type": "error", "text": "Claude Code was not found."})
                    return
                mcp_config = ensure_claude_config(root)
                cwd = root / "cwd"
                cwd.mkdir(parents=True, exist_ok=True)
                argv, env = claude_command(binary, text, session, mcp_config, cwd)
        except OSError as exc:
            emit({"type": "error", "text": str(exc)[:500]})
            return

        try:
            proc = subprocess.Popen(
                argv,
                cwd=str(cwd),
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                start_new_session=True,
                text=True,
            )
        except OSError as exc:
            emit({"type": "error", "text": str(exc)[:500]})
            return
        proc.stopped = False
        with self.lock:
            self.procs[turn_id] = proc
        stderr_parts = []

        def read_stderr():
            if proc.stderr:
                stderr_parts.append(proc.stderr.read() or "")

        stderr_thread = threading.Thread(target=read_stderr, daemon=True)
        stderr_thread.start()
        parser = StreamParser()
        if proc.stdout:
            for line in proc.stdout:
                for event in parser.feed(line):
                    emit(event)
        code = proc.wait()
        stderr_thread.join(timeout=2)
        with self.lock:
            self.procs.pop(turn_id, None)
        for event in parser.finish(code, "".join(stderr_parts), getattr(proc, "stopped", False)):
            emit(event)


def kill_proc(proc):
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError, OSError):
        try:
            proc.terminate()
        except OSError:
            pass


def main():
    Bridge().serve()


if __name__ == "__main__":
    main()
