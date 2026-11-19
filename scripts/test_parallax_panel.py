#!/usr/bin/env python3
"""Bridge framing and the panel MCP wrapper. No network, no user config writes."""

import importlib.util
import json
import os
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent
PANEL = ROOT / "parallax-panel.py"
WRAPPER = ROOT / "parallax-panel-mcp.py"
USER_CONFIG = Path.home() / ".grok" / "config.toml"


def load_panel():
    spec = importlib.util.spec_from_file_location("parallax_panel", PANEL)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_argv_and_home_leave_the_user_server_alone():
    before = USER_CONFIG.read_bytes() if USER_CONFIG.exists() else None
    panel = load_panel()
    private = Path(os.environ["TMPDIR"]) / f"px-panel-home-{os.getpid()}"
    if private.exists():
        subprocess.run(["/bin/rm", "-rf", str(private)], check=True)
    saved = os.environ.get("PARALLAX_PANEL_DIR")
    os.environ["PARALLAX_PANEL_DIR"] = str(private)
    try:
        home, cwd = panel.ensure_grok_home(private / "cli")
    finally:
        if saved is None:
            os.environ.pop("PARALLAX_PANEL_DIR", None)
        else:
            os.environ["PARALLAX_PANEL_DIR"] = saved
    text = (home / "config.toml").read_text()
    assert "parallax-panel-mcp.py" in text
    assert "parallax-mcp.py" not in text
    assert "[mcp_servers.parallax]" not in text
    argv, env = panel.grok_command("/usr/bin/grok", "hello", "sess-1", home, cwd)
    assert argv[1] == "-p"
    assert "--verbatim" in argv
    assert argv[argv.index("--output-format") + 1] == "streaming-json"
    assert "--resume" in argv and "sess-1" in argv
    assert argv[argv.index("--tools") + 1] == "use_tool,search_tool"
    assert "--disallowed-tools" not in argv
    assert "--disable-web-search" in argv
    assert env["GROK_HOME"] == str(home)
    # Grok imports ~/.claude.json and ~/.cursor/mcp.json servers, so it gets an empty HOME.
    assert env["HOME"] == str(home.parent / "home")
    assert env["HOME"] != str(Path.home())
    assert (home.parent / "home").is_dir()
    assert list((home.parent / "home").iterdir()) == []
    bare, _ = panel.grok_command("/usr/bin/grok", "hello", "", home, cwd)
    assert "--resume" not in bare
    assert "--model" not in bare and "--reasoning-effort" not in bare
    chosen, _ = panel.grok_command(
        "/usr/bin/grok", "hello", "sess-1", home, cwd, "grok-4.6", "low")
    assert chosen[chosen.index("--model") + 1] == "grok-4.6"
    assert chosen[chosen.index("--reasoning-effort") + 1] == "low"
    rejected, _ = panel.grok_command(
        "/usr/bin/grok", "hello", "", home, cwd, "../grok", "max;rm")
    assert "--model" not in rejected and "--reasoning-effort" not in rejected
    shot = "abcd" * 20
    pictured, _ = panel.grok_command(
        "/usr/bin/grok", "hello", "", home, cwd, "grok-4.6", "", shot)
    assert pictured[1] == "--prompt-json"
    assert "-p" not in pictured
    body = json.loads(pictured[2])
    assert body["content"][0]["text"] == "hello"
    assert body["content"][1]["mimeType"] == "image/jpeg"
    assert body["content"][1]["data"] == shot
    huge, _ = panel.grok_command("/usr/bin/grok", "hello", "", home, cwd, images=["A" * 400_001])
    assert huge[1] == "-p"
    dirty, _ = panel.grok_command("/usr/bin/grok", "hello", "", home, cwd, images=["not an image"])
    assert dirty[1] == "-p"
    blocks = panel.local_user_content("hello", shot)
    assert blocks[1]["image_url"]["url"].endswith(shot)
    assert panel.local_user_content("hello", "nope") == "hello"
    mcp = panel.ensure_claude_config(private / "cli")
    claude, _, stdin = panel.claude_command("/usr/bin/claude", "hello", "sid", mcp, cwd)
    assert stdin is None
    assert claude[1] == "-p" and claude[2] == "hello"
    assert "--verbose" in claude
    assert claude[claude.index("--output-format") + 1] == "stream-json"
    assert "--mcp-config" in claude and str(mcp) in claude
    assert "--strict-mcp-config" in claude
    assert "--resume" in claude and "sid" in claude
    assert claude[claude.index("--tools") + 1] == ""
    assert claude[claude.index("--allowedTools") + 1] == "mcp__parallax-panel"
    assert claude[claude.index("--permission-mode") + 1] == "dontAsk"
    assert claude[claude.index("--setting-sources") + 1] == ""
    assert "--disable-slash-commands" in claude
    assert "bypassPermissions" not in claude and "--disallowedTools" not in claude
    assert "--model" not in claude and "--effort" not in claude
    picked, _, _ = panel.claude_command("/usr/bin/claude", "hello", "", mcp, cwd, "opus", "high")
    assert picked[picked.index("--model") + 1] == "opus"
    assert picked[picked.index("--effort") + 1] == "high"
    dropped, _, _ = panel.claude_command("/usr/bin/claude", "hello", "", mcp, cwd, "default", "ultra")
    assert "--model" not in dropped and "--effort" not in dropped
    seen, _, piped = panel.claude_command("/usr/bin/claude", "hello", "", mcp, cwd, images=[shot, "bad"])
    assert seen[1:4] == ["-p", "--input-format", "stream-json"] and "hello" not in seen
    message = json.loads(piped)
    assert message["type"] == "user"
    content = message["message"]["content"]
    assert content[0] == {"type": "text", "text": "hello"}
    assert len(content) == 2 and content[1]["source"]["data"] == shot
    if before is not None:
        assert USER_CONFIG.read_bytes() == before
    subprocess.run(["/bin/rm", "-rf", str(private)], check=False)


def test_tool_manifest_outside_the_allow_list_is_refused():
    panel = load_panel()
    check = panel.unexpected_tools
    assert check("grok", json.dumps({"type": "available_commands", "tools": ["search_tool", "use_tool"]})) == []
    assert check("grok", json.dumps({
        "type": "available_commands", "tools": ["use_tool", "run_terminal_command"]})) == ["run_terminal_command"]
    ok = {"type": "system", "subtype": "init", "tools": ["mcp__parallax-panel__click"]}
    assert check("claude", json.dumps(ok)) == []
    ok["tools"].append("WebFetch")
    assert check("claude", json.dumps(ok)) == ["WebFetch"]
    assert check("claude", json.dumps({"type": "assistant", "tools": ["WebFetch"]})) is None
    assert check("grok", "not json") is None


def test_grok_mcp_manifest_allows_only_the_panel_server():
    # Recorded from grok 1.0.77: once MCP servers connect it prints available_commands
    # again with each tool as server__tool. That second manifest stopped every browser turn.
    panel = load_panel()
    check = panel.unexpected_tools
    names = ["status", "list_tabs", "new_tab", "select_tab", "close_tab", "navigate", "back",
             "forward", "reload", "stop", "read_page", "scroll", "click", "type_text",
             "press_key", "wait", "screenshot", "grok_panel", "ask_grok", "read_grok"]
    panel_tools = [f"parallax-panel__{n}" for n in names]
    line = json.dumps({"type": "available_commands", "tools": ["search_tool", "use_tool", *panel_tools]})
    assert check("grok", line) == []
    # The terminal server (it skips the column's confirmation), shell, files and web stay out.
    leaked = ["parallax__navigate", "bash", "search_replace", "web_fetch", "other__parallax-panel__x",
              "parallax-panel_click", "Parallax-Panel__click"]
    line = json.dumps({"type": "available_commands", "tools": ["use_tool", *panel_tools, *leaked]})
    assert check("grok", line) == leaked
    # Grok-style bare names are not a pass for Claude, whose tools are mcp__ prefixed.
    claude = {"type": "system", "subtype": "init", "tools": ["mcp__parallax-panel__status", "parallax-panel__status"]}
    assert check("claude", json.dumps(claude)) == ["parallax-panel__status"]
    claude["tools"] = ["mcp__parallax__navigate", "mcp__parallax-panel__status", "Bash"]
    assert check("claude", json.dumps(claude)) == ["mcp__parallax__navigate", "Bash"]


def test_wrapper_finds_panel_json_under_the_account_home_not_HOME():
    env = dict(os.environ, HOME="/nonexistent-px-home")
    out = subprocess.run(
        [sys.executable, "-c",
         "import importlib.util,sys;"
         f"s=importlib.util.spec_from_file_location('w', {str(WRAPPER)!r});"
         "m=importlib.util.module_from_spec(s);s.loader.exec_module(m);"
         "print(m.PANEL_FILES[-1])"],
        env=env, capture_output=True, text=True, check=True)
    import pwd
    assert out.stdout.strip().startswith(pwd.getpwuid(os.getuid()).pw_dir + "/")


def test_parser_appends_deltas_and_updates_a_tool():
    panel = load_panel()
    parser = panel.StreamParser()
    events = []
    events += parser.feed(json.dumps({"type": "text", "data": "Hel"}))
    events += parser.feed(json.dumps({"type": "text", "data": "lo"}))
    events += parser.feed(json.dumps({
        "type": "tool_call", "toolCallId": "c1", "toolName": "click",
        "status": "in_progress", "rawInput": {"ref": "e3"},
    }))
    events += parser.feed(json.dumps({
        "type": "tool_call_update", "toolCallId": "c1", "status": "completed",
        "rawOutput": {"ok": False, "error": "You denied this action"},
    }))
    events += parser.feed(json.dumps({"type": "end", "sessionId": "sess-9"}))
    assert [e["delta"] for e in events if e["type"] == "text"] == ["Hel", "lo"]
    tools = [e for e in events if e["type"] == "tool"]
    assert tools[0]["name"] == "Click" and tools[0]["detail"] == "e3" and tools[0]["state"] == "running"
    assert tools[1]["state"] == "denied" and tools[1]["name"] == "Click"
    assert events[-1] == {"type": "done", "session": "sess-9"}
    grok = panel.StreamParser()
    grok.feed(json.dumps({
        "type": "tool_call", "toolCallId": "s", "toolName": "search_tool",
        "status": "pending", "rawInput": {"query": "list_tabs"},
    }))
    unwrapped = grok.feed(json.dumps({
        "type": "tool_call", "toolCallId": "u", "toolName": "use_tool",
        "status": "pending", "rawInput": {"tool_name": "parallax-panel__read_page", "tool_input": {}},
    }))
    assert unwrapped[0]["name"] == "Read page"
    assert grok.feed(json.dumps({"type": "tool_call_update", "toolCallId": "s", "status": "completed", "rawOutput": {}})) == []
    thoughts = panel.StreamParser()
    first = thoughts.feed(json.dumps({"type": "thought", "data": "Look"}))
    grown = thoughts.feed(json.dumps({"type": "thought", "data": "Looking at the tab"}))
    assert first == [{"type": "thought", "delta": "Look"}]
    assert grown == [{"type": "thought", "delta": "ing at the tab"}]
    claude = panel.StreamParser()
    thinking = claude.feed(json.dumps({
        "type": "stream_event",
        "event": {"type": "content_block_delta", "delta": {"type": "thinking_delta", "thinking": "Hmm"}},
    }))
    assert thinking == [{"type": "thought", "delta": "Hmm"}]
    message = claude.feed(json.dumps({
        "type": "assistant",
        "message": {"content": [
            {"type": "thinking", "thinking": "Hmm"},
            {"type": "text", "text": "Done"},
        ]},
    }))
    assert message == [{"type": "text", "delta": "Done"}]


def test_ndjson_turn_delta_and_done():
    private = Path(os.environ["TMPDIR"]) / f"px-panel-bridge-{os.getpid()}"
    private.mkdir(parents=True)
    (private / "agent.json").write_text(json.dumps({"port": 1, "token": "test-token"}))
    fake = private / "fake-cli.py"
    fake.write_text(
        "#!/usr/bin/env python3\n"
        "import json, sys\n"
        "print(json.dumps({'type':'text','data':'Hi'}), flush=True)\n"
        "print(json.dumps({'type':'end','sessionId':'sess-2'}), flush=True)\n"
    )
    fake.chmod(0o755)
    env = os.environ.copy()
    env["PARALLAX_PANEL_DIR"] = str(private)
    env["PARALLAX_PANEL_GROK_BIN"] = str(fake)
    proc = subprocess.Popen([sys.executable, str(PANEL)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        deadline = time.time() + 5
        status = None
        while time.time() < deadline:
            path = private / "panel.json"
            if path.exists():
                status = json.loads(path.read_text())
                if status.get("port"):
                    break
            time.sleep(0.05)
        assert status and status.get("token") and status["token"] != "test-token", "the bridge must mint its own token"
        sock = socket.create_connection(("127.0.0.1", status["port"]), timeout=5)
        sock.sendall((json.dumps({
            "type": "turn", "id": "t1", "backend": "grok", "session": "",
            "text": "hello", "token": status["token"],
        }) + "\n").encode())
        buf = b""
        events = []
        sock.settimeout(5)
        while True:
            chunk = sock.recv(65536)
            assert chunk
            buf += chunk
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                events.append(json.loads(raw))
            if any(e.get("type") == "done" for e in events):
                break
        sock.close()
        assert {"type": "text", "id": "t1", "delta": "Hi"} in events
        assert {"type": "done", "id": "t1", "session": "sess-2"} in events
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            proc.kill()
        subprocess.run(["/bin/rm", "-rf", str(private)], check=False)


def test_panel_mcp_asks_the_bridge_to_run_the_tool():
    private = Path(os.environ["TMPDIR"]) / f"px-panel-call-{os.getpid()}"
    private.mkdir(parents=True)
    (private / "agent.json").write_text(json.dumps({"port": 1, "token": "test-token"}))
    env = os.environ.copy()
    env["PARALLAX_PANEL_DIR"] = str(private)
    proc = subprocess.Popen([sys.executable, str(PANEL)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        deadline = time.time() + 5
        status = None
        while time.time() < deadline:
            path = private / "panel.json"
            if path.exists():
                status = json.loads(path.read_text())
                if status.get("port"):
                    break
            time.sleep(0.05)
        assert status and status.get("token") and status["token"] != "test-token", "the bridge must mint its own token"
        app = socket.create_connection(("127.0.0.1", status["port"]), timeout=5)
        app.sendall((json.dumps({"type": "attach", "token": status["token"]}) + "\n").encode())
        time.sleep(0.1)

        def answer():
            buf = b""
            app.settimeout(5)
            while b"\n" not in buf:
                chunk = app.recv(65536)
                if not chunk:
                    return
                buf += chunk
            call = json.loads(buf.split(b"\n", 1)[0])
            assert call["type"] == "tool_call"
            assert call["name"] == "list_tabs"
            app.sendall((json.dumps({
                "type": "tool_result", "token": status["token"], "id": call["id"],
                "result": {"ok": True, "tabs": []},
            }) + "\n").encode())

        threading.Thread(target=answer, daemon=True).start()
        mcp_env = os.environ.copy()
        mcp_env["PARALLAX_PANEL_FILE"] = str(private / "panel.json")
        message = json.dumps({
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": "list_tabs", "arguments": {}},
        }) + "\n"
        out = subprocess.run(
            [sys.executable, str(WRAPPER)], input=message, env=mcp_env,
            capture_output=True, text=True, timeout=8,
        )
        assert "ok" in out.stdout and "tabs" in out.stdout, out.stdout + out.stderr
        app.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            proc.kill()
        subprocess.run(["/bin/rm", "-rf", str(private)], check=False)


def test_local_endpoint_stays_on_this_mac():
    panel = load_panel()
    base, err = panel.normalize_local_endpoint("http://127.0.0.1:11434/v1")
    assert base == "http://127.0.0.1:11434/v1" and err == ""
    base, err = panel.normalize_local_endpoint("http://127.0.0.1:11434")
    assert base == "http://127.0.0.1:11434/v1" and err == ""
    base, err = panel.normalize_local_endpoint("http://[::1]:8080/v1")
    assert base == "http://[::1]:8080/v1" and err == ""
    for bad in (
        "https://127.0.0.1:11434/v1",
        "http://example.com:11434/v1",
        "http://10.0.0.8:11434/v1",
        "http://127.0.0.1:11434/v1/chat/completions",
        "http://127.0.0.1/v1",
    ):
        base, err = panel.normalize_local_endpoint(bad)
        assert base == "" and err, bad
    assert panel.tools_rejected(400, {"error": {"message": "tools are not supported"}})
    assert not panel.tools_rejected(400, {"error": {"message": "model not found"}})
    assert not panel.tools_rejected(401, {"error": {"message": "tools"}})


def test_openai_stream_assembles_text_and_a_tool():
    panel = load_panel()
    parser = panel.OpenAIStream()
    events = []
    lines = [
        "data: " + json.dumps({"choices": [{"index": 0, "delta": {"content": "Hi"}}]}),
        "",
        "data: " + json.dumps({"choices": [{"index": 0, "delta": {"tool_calls": [{
            "index": 0, "id": "c1", "function": {"name": "list_tabs", "arguments": ""},
        }]}}]}),
        "data: " + json.dumps({"choices": [{"index": 0, "delta": {"tool_calls": [{
            "index": 0, "function": {"arguments": "{\"index\": 1}"},
        }]}}]}),
        "data: [DONE]",
    ]
    for line in lines:
        events += parser.feed_line(line)
    assert [event["delta"] for event in events if event["type"] == "text"] == ["Hi"]
    reasoned = panel.OpenAIStream()
    reason = reasoned.feed_line("data: " + json.dumps({
        "choices": [{"index": 0, "delta": {"reasoning_content": "Checking the tab"}}],
    }))
    assert reason == [{"type": "thought", "delta": "Checking the tab"}]
    calls = parser.tool_calls()
    assert calls[0]["name"] == "list_tabs"
    assert calls[0]["arguments"] == {"index": 1}
    assert calls[0]["id"] == "c1"
    text = panel.tool_result_text({"ok": True, "image_png_base64": "AAAA", "tabs": []})
    assert "AAAA" not in text and "screenshot" in text


class LocalHandler(BaseHTTPRequestHandler):
    mode = "tools"
    seen = None
    # Ollama's /api/show capabilities. None answers 404, like a server that isn't Ollama.
    capabilities = None

    def do_GET(self):
        if self.path != "/v1/models":
            self.send_error(404)
            return
        self._json({"data": [{"id": "qwen"}]})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(length) or b"{}")
        if self.path == "/api/show":
            if self.capabilities is None:
                self.send_error(404)
            else:
                self._json({"license": "x" * 100_000, "capabilities": self.capabilities})
            return
        self.seen["auth"] = self.headers.get("Authorization")
        self.seen["bodies"].append(body)
        if self.mode == "reject-tools" and body.get("tools"):
            self._json({"error": {"message": "tools are not supported"}}, status=400)
            return
        has_tool = any(isinstance(item, dict) and item.get("role") == "tool" for item in body.get("messages") or [])
        if self.mode == "tools" and not has_tool:
            stream = self._sse([
                {"choices": [{"index": 0, "delta": {"content": "Hi"}}]},
                {"choices": [{"index": 0, "delta": {"tool_calls": [{
                    "index": 0, "id": "c1", "function": {"name": "list_tabs", "arguments": "{}"},
                }]}}]},
            ])
        else:
            stream = self._sse([
                {"choices": [{"index": 0, "delta": {"content": "Done"}}]},
            ])
        data = stream.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _json(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _sse(self, events):
        lines = ["data: " + json.dumps(event) + "\n\n" for event in events]
        lines.append("data: [DONE]\n\n")
        return "".join(lines)

    def log_message(self, fmt, *args):
        return


def start_panel(private):
    (private / "agent.json").write_text(json.dumps({"port": 1, "token": "test-token"}))
    env = os.environ.copy()
    env["PARALLAX_PANEL_DIR"] = str(private)
    proc = subprocess.Popen(
        [sys.executable, str(PANEL)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )
    deadline = time.time() + 5
    status = None
    while time.time() < deadline:
        path = private / "panel.json"
        if path.exists():
            status = json.loads(path.read_text())
            if status.get("port"):
                break
        time.sleep(0.05)
    assert status and status.get("token") and status["token"] != "test-token", "the bridge must mint its own token"
    return proc, status


def stop_proc(proc):
    proc.terminate()
    try:
        proc.wait(timeout=2)
    except subprocess.TimeoutExpired:
        proc.kill()


def exchange(port, messages, reply_tool):
    token = messages[0]["token"]
    app = socket.create_connection(("127.0.0.1", port), timeout=5)
    events = []
    finished = threading.Event()

    def read_app():
        buf = b""
        app.settimeout(8)
        while not finished.is_set():
            try:
                chunk = app.recv(65536)
            except socket.timeout:
                continue
            if not chunk:
                return
            buf += chunk
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                msg = json.loads(raw)
                if msg.get("type") == "tool_call" and reply_tool:
                    app.sendall((json.dumps({
                        "type": "tool_result", "token": token, "id": msg["id"],
                        "result": {"ok": True, "tabs": []},
                    }) + "\n").encode())
                    continue
                events.append(msg)
                if msg.get("type") in ("done", "error") and msg.get("id") == "t1":
                    finished.set()

    threading.Thread(target=read_app, daemon=True).start()
    for message in messages:
        app.sendall((json.dumps(message) + "\n").encode())
        if message.get("type") == "probe":
            deadline = time.time() + 5
            while time.time() < deadline and not any(event.get("type") == "probe" for event in events):
                time.sleep(0.02)
    assert finished.wait(8), events
    app.close()
    finished.set()
    return events


def test_local_turn_runs_one_tool_round():
    private = Path(os.environ["TMPDIR"]) / f"px-panel-local-{os.getpid()}"
    private.mkdir(parents=True)
    seen = {"auth": None, "bodies": []}
    LocalHandler.mode = "tools"
    LocalHandler.seen = seen
    server = ThreadingHTTPServer(("127.0.0.1", 0), LocalHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    proc = None
    try:
        proc, status = start_panel(private)
        endpoint = f"http://127.0.0.1:{port}/v1"
        events = exchange(status["port"], [
            {
                "type": "probe", "id": "p1", "token": status["token"],
                "endpoint": endpoint, "key": "secret-key",
            },
            {
                "type": "turn", "id": "t1", "backend": "local", "session": "",
                "text": "hello", "token": status["token"],
                "endpoint": endpoint, "model": "qwen", "key": "secret-key",
            },
        ], reply_tool=True)
        probe = next(event for event in events if event.get("type") == "probe")
        assert probe["ok"] is True and probe["models"] == ["qwen"]
        assert probe["endpoint"] == endpoint
        assert {"type": "text", "id": "t1", "delta": "Hi"} in events
        assert any(event.get("type") == "tool" and event.get("name") == "List tabs" for event in events)
        assert {"type": "text", "id": "t1", "delta": "Done"} in events
        done = next(event for event in events if event.get("type") == "done")
        assert done["session"]
        assert seen["auth"] == "Bearer secret-key"
        assert "secret-key" not in (private / "panel.json").read_text()
        assert seen["bodies"][0]["tools"]
        assert seen["bodies"][0]["model"] == "qwen"
        assert any(item.get("role") == "tool" for item in seen["bodies"][1]["messages"])
        assert seen["bodies"][1]["messages"][0]["content"] == "hello"
    finally:
        server.shutdown()
        if proc:
            stop_proc(proc)
        subprocess.run(["/bin/rm", "-rf", str(private)], check=False)


def run_image_turn(capabilities):
    private = Path(os.environ["TMPDIR"]) / f"px-panel-vision-{os.getpid()}-{capabilities is None}-{bool(capabilities)}"
    private.mkdir(parents=True)
    seen = {"auth": None, "bodies": []}
    LocalHandler.mode = "plain"
    LocalHandler.seen = seen
    LocalHandler.capabilities = capabilities
    server = ThreadingHTTPServer(("127.0.0.1", 0), LocalHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    proc = None
    image = "A" * 400
    try:
        proc, status = start_panel(private)
        events = exchange(status["port"], [{
            "type": "turn", "id": "t1", "backend": "local", "session": "", "text": "what is this?",
            "token": status["token"], "endpoint": f"http://127.0.0.1:{port}/v1", "model": "qwen",
            "images": [image],
        }], reply_tool=False)
        return events, seen["bodies"][0]["messages"][-1]["content"]
    finally:
        LocalHandler.capabilities = None
        server.shutdown()
        if proc:
            stop_proc(proc)
        subprocess.run(["/bin/rm", "-rf", str(private)], check=False)


def test_local_images_go_to_vision_models_and_servers_that_dont_say():
    for capabilities in (["completion", "vision"], None):
        events, content = run_image_turn(capabilities)
        assert isinstance(content, list), content
        assert any(part.get("type") == "image_url" for part in content)
        assert not any("can't see images" in (event.get("delta") or "") for event in events)


def test_local_text_only_model_is_told_and_gets_no_images():
    events, content = run_image_turn(["completion", "tools"])
    assert isinstance(content, str), content
    assert "can't see images" in content and "what is this?" in content
    assert any("qwen can't see images" in (event.get("delta") or "") for event in events)


def test_local_retries_when_tools_are_rejected():
    private = Path(os.environ["TMPDIR"]) / f"px-panel-local-retry-{os.getpid()}"
    private.mkdir(parents=True)
    seen = {"auth": None, "bodies": []}
    LocalHandler.mode = "reject-tools"
    LocalHandler.seen = seen
    server = ThreadingHTTPServer(("127.0.0.1", 0), LocalHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    proc = None
    try:
        proc, status = start_panel(private)
        endpoint = f"http://127.0.0.1:{port}/v1"
        events = exchange(status["port"], [{
            "type": "turn", "id": "t1", "backend": "local", "session": "",
            "text": "hello", "token": status["token"],
            "endpoint": endpoint, "model": "qwen", "key": "",
        }], reply_tool=False)
        assert {"type": "text", "id": "t1", "delta": "Page actions are off for this model.\n"} in events
        assert {"type": "text", "id": "t1", "delta": "Done"} in events
        assert seen["bodies"][0].get("tools")
        assert "tools" not in seen["bodies"][1]
        assert any(event.get("type") == "done" for event in events)
    finally:
        server.shutdown()
        if proc:
            stop_proc(proc)
        subprocess.run(["/bin/rm", "-rf", str(private)], check=False)


def test_turn_images_keep_order_within_count_and_size():
    panel = load_panel()
    one, two = "abcd" * 20, "efgh" * 20
    assert panel.turn_images({"image": one}) == [one]
    assert panel.turn_images({"images": [one, "nope", two]}) == [one, two]
    assert panel.turn_images({"images": "notalist"}) == []
    many = panel.turn_images({"images": [one] * 9})
    assert len(many) == panel.IMAGES_MAX
    big = "A" * 300_000
    assert panel.turn_images({"images": [big, big, big]}) == [big, big]
    argv = panel.grok_prompt_args("hi", [one, two])
    blocks = json.loads(argv[1])["content"]
    assert [b["type"] for b in blocks] == ["text", "image", "image"]
    parts = panel.local_user_content("hi", [one, two])
    assert len(parts) == 3


def main():
    # Every test_ function in the file, in the order written, so a new test can't be left out.
    for name, test in list(globals().items()):
        if name.startswith("test_") and callable(test):
            test()
    print("ok")


def test_bridge_token_and_model_list():
    panel = load_panel()
    a, b = panel.new_token(), panel.new_token()
    assert a != b and len(a) == 64
    assert panel.token_ok(a, a)
    assert not panel.token_ok(a[:-1] + "0" if a[-1] != "0" else a[:-1] + "1", a)
    assert not panel.token_ok("", "")
    assert not panel.token_ok(None, a)
    listed = "You are logged in.\n\nAvailable models:\n  * grok-4.7 (default)\n  - grok-4.7-build-fast\n  - grok-5\n  - grok-5\n"
    assert panel.parse_grok_models(listed) == ["grok-4.7", "grok-4.7-build-fast", "grok-5"]
    assert panel.parse_grok_models("") == []


def test_mcp_tools_do_not_offer_eval():
    panel = load_panel()
    names = [tool["function"]["name"] for tool in panel.openai_tools()]
    assert "eval" not in names and "read_page" in names


def test_run_command_runs_only_what_the_app_approved():
    panel = load_panel()
    bridge = panel.Bridge()
    asked = []

    def deny(name, arguments, timeout=120, stop_flag=None, turn=""):
        asked.append((name, dict(arguments)))
        return {"ok": False, "error": "You denied this action"}

    bridge.ask_app = deny
    ran = []
    result = bridge.run_command({"command": "touch /tmp/should-not-exist"}, popen=lambda *a, **k: ran.append(a))
    assert asked == [("run_command", {"command": "touch /tmp/should-not-exist"})]
    assert result["error"] == "You denied this action" and ran == []

    # The approved text runs, not whatever the model's arguments said.
    bridge.ask_app = lambda *a, **k: {"ok": True, "approved": True, "command": "printf approved", "cwd": "~"}
    result = bridge.run_command({"command": "printf model"})
    assert result["ok"] and result["exit_code"] == 0 and result["output"] == "approved", result
    assert result["cwd"] == panel.account_home()

    bridge.ask_app = lambda *a, **k: {"ok": True, "approved": True, "command": "exit 3", "cwd": "/"}
    result = bridge.run_command({"command": "exit 3"})
    assert not result["ok"] and result["exit_code"] == 3

    bridge.ask_app = lambda *a, **k: {"ok": True, "approved": True, "command": "true", "cwd": "/no/such/folder"}
    assert bridge.run_command({"command": "true"})["error"] == "That folder doesn't exist"
    assert bridge.commands == {}


def test_run_command_gets_no_input_and_clips_output():
    panel = load_panel()
    bridge = panel.Bridge()
    bridge.ask_app = lambda *a, **k: {"ok": True, "approved": True, "command": "cat; echo done", "cwd": "~"}
    assert bridge.run_command({})["output"].strip() == "done"
    text, clipped = panel.clip_output("x" * 50, limit=10)
    assert clipped and text.endswith("x" * 10) and len(text) < 20


def test_stop_ends_running_commands():
    panel = load_panel()
    bridge = panel.Bridge()
    bridge.ask_app = lambda *a, **k: {"ok": True, "approved": True, "command": "sleep 30", "cwd": "~"}
    box = {}
    worker = threading.Thread(target=lambda: box.update(bridge.run_command({})))
    worker.start()
    for _ in range(50):
        if bridge.commands:
            break
        time.sleep(0.05)
    bridge.stop("no-such-turn")
    worker.join(10)
    assert not worker.is_alive() and box["error"] == "Stopped" and not box["ok"]


def test_column_tools_include_computer_tools_but_terminal_tools_do_not():
    spec = importlib.util.spec_from_file_location("panel_mcp", WRAPPER)
    wrapper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(wrapper)
    names = [t[0] for t in wrapper.PANEL_TOOLS]
    assert names == ["create_file", "run_command"]
    terminal = [t[0] for t in wrapper.load_mcp().TOOLS]
    assert "run_command" not in terminal and "create_file" not in terminal


def load_tests(loader, tests, pattern):
    """Lets `python3 -m unittest discover -s scripts` run these plain test functions."""
    import unittest
    suite = unittest.TestSuite()
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            suite.addTest(unittest.FunctionTestCase(fn, description=name))
    return suite


def test_page_views_reach_models_as_plain_text():
    panel = load_panel()
    view = "Page: Shop\nURL: https://shop.test/\n\n- button \"Go\" [ref_3]"
    assert panel.tool_result_text({"ok": True, "view": view, "refs": 3}) == view
    # Errors and other tools stay JSON.
    assert json.loads(panel.tool_result_text({"ok": False, "error": "No tab"}))["error"] == "No tab"


def test_local_models_get_small_page_views_and_only_the_latest_one():
    panel = load_panel()
    assert panel.local_arguments("read_page", {})["max_chars"] == panel.LOCAL_VIEW_CHARS
    assert panel.local_arguments("read_page", {"max_chars": 9000})["max_chars"] == panel.LOCAL_VIEW_CHARS
    assert panel.local_arguments("find", {"max_chars": 500})["max_chars"] == 2500
    assert "max_chars" not in panel.local_arguments("click", {"ref": "ref_1"})
    call = lambda i, name: {"role": "assistant", "content": "", "tool_calls": [
        {"id": i, "type": "function", "function": {"name": name, "arguments": "{}"}}]}
    messages = [
        {"role": "user", "content": "hi"},
        call("a", "read_page"), {"role": "tool", "tool_call_id": "a", "content": "old view"},
        call("b", "click"), {"role": "tool", "tool_call_id": "b", "content": "{\"ok\": true}"},
        call("c", "read_page"), {"role": "tool", "tool_call_id": "c", "content": "new view"},
    ]
    panel.prune_page_views(messages)
    assert messages[2]["content"] == panel.LOCAL_OLD_VIEW
    assert messages[4]["content"] == "{\"ok\": true}"
    assert messages[6]["content"] == "new view"


def test_mcp_sends_page_views_as_text():
    spec = importlib.util.spec_from_file_location("parallax_mcp_t", Path(__file__).with_name("parallax-mcp.py"))
    mcp = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mcp)
    out = mcp.result_content({"ok": True, "view": "- link \"Home\" [ref_1]"})
    assert out["content"][0]["text"] == "- link \"Home\" [ref_1]"
    names = [t[0] for t in mcp.TOOLS]
    assert "get_page_text" in names and "select_option" in names


def test_step_lines_name_what_was_clicked():
    panel = load_panel()
    assert panel.result_target({"ok": True, "target": "button \"Add to cart\""}, "ref_4") == "button \"Add to cart\""
    assert panel.result_target('{"ok": true, "target": "link \\"Home\\""}', "ref_1") == 'link "Home"'
    assert panel.result_target([{"type": "text", "text": '{"ok":true,"target":"textbox \\"Search\\""}'}], "ref_2") == 'textbox "Search"'
    assert panel.result_target({"ok": True}, "ref_3") == "ref_3"
    label, detail = panel.tool_parts("batch", {"actions": [{"action": "click"}, {"action": "type"}]})
    assert (label, detail) == ("Steps", "2 actions")


def test_local_page_views_end_with_a_next_step_nudge():
    panel = load_panel()
    assert "batch" in panel.LOCAL_PAGE_VIEWS and "call that tool now" in panel.LOCAL_NEXT_STEP
    assert panel.LOCAL_NEXT_STEP.strip().startswith("[Parallax, not the page")
    names = [t["function"]["name"] for t in panel.local_tools()]
    assert "batch" in names and "select_option" in names


def test_column_tools_never_mention_the_column_as_a_target():
    spec = importlib.util.spec_from_file_location("panel_mcp_t", Path(__file__).with_name("parallax-panel-mcp.py"))
    wrapper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(wrapper)
    tools = wrapper.column_tools(wrapper.load_mcp().TOOLS)
    for name, description, props in tools:
        assert "grok" not in description.lower(), name
        if name == "press_key":
            assert props["target"]["enum"] == ["page", "focused", "ref"]
        else:
            assert "target" not in props, name
    names = [t[0] for t in tools]
    assert {"find", "search_history", "group_tabs", "batch"} <= set(names)
    assert not {"grok_panel", "ask_grok", "read_grok"} & set(names)


def test_local_promises_get_a_nudge_and_text_tool_calls_run():
    panel = load_panel()
    assert panel.promised_action("I will navigate to the Amazon search page for a non-electric toothbrush.")
    assert panel.promised_action("Understood. Please go ahead and navigate to the item on Amazon using your browser.")
    assert panel.promised_action("Let me search Amazon for that.")
    assert not panel.promised_action("Here are three toothbrushes: A ($4), B ($5), C ($6). Let me know if you want more.")
    assert not panel.promised_action("")
    calls = panel.text_tool_calls('ok <tool_call>{"name": "navigate", "arguments": {"url": "https://a.com"}}</tool_call>',
                                  {"navigate"})
    assert calls and calls[0]["name"] == "navigate" and calls[0]["arguments"]["url"] == "https://a.com"
    assert panel.text_tool_calls('<tool_call>{"name": "rm_rf", "arguments": {}}</tool_call>', {"navigate"}) == []


def test_local_aliases_and_slim_page_tools():
    panel = load_panel()
    assert panel.local_alias("search", {"query": "good toothbrush"}) == (
        "navigate", {"url": "https://www.google.com/search?q=good+toothbrush"})
    assert panel.local_alias("open_url", {"url": "https://a.com"}) == ("navigate", {"url": "https://a.com"})
    assert panel.local_alias("read_page", {"filter": "all"}) == ("read_page", {"filter": "all"})
    tools = {t["function"]["name"]: t["function"]["parameters"]["properties"] for t in panel.local_tools()}
    assert "index" not in tools["read_page"] and "tab" not in tools["click"]
    assert "index" in tools["select_tab"]


def test_local_turn_acts_after_a_promise():
    panel = load_panel()
    bridge = panel.Bridge()
    replies = [("ok", [], "I will navigate to Amazon."),
               ("ok", [{"id": "c1", "name": "navigate", "arguments": {"url": "https://www.amazon.com/s?k=x"}, "raw_arguments": "{}"}], ""),
               ("ok", [], "Done: here are the results.")]
    seen = []

    def fake_complete(base, model, key, messages, allow_tools, holder, emit, effort=""):
        seen.append([m.get("content") for m in messages])
        return replies.pop(0)

    bridge.complete_local = fake_complete
    called = []
    bridge.ask_app = lambda name, args, timeout=120, stop_flag=None, turn="": called.append(name) or {"ok": True}
    events = []
    bridge.run_local({"endpoint": "http://127.0.0.1:11434", "model": "m", "text": "find x", "id": "t", "session": ""}, events.append)
    assert called == ["navigate"]
    assert panel.LOCAL_ACT_NUDGE in seen[1]
    assert events[-1]["type"] == "done"


def test_start_ollama_opens_the_app_in_the_background_and_waits():
    panel = load_panel()
    launched = []
    answers = iter([False, False, True])
    panel.local_reachable = lambda base, key: next(answers)
    real_isdir = panel.os.path.isdir
    panel.os.path.isdir = lambda path: path == panel.OLLAMA_APP

    def fake_popen(argv, **kwargs):
        launched.append(argv)

    try:
        assert panel.start_ollama("http://127.0.0.1:11434/v1", "", wait=5, popen=fake_popen,
                                  sleep=lambda s: None) == ""
    finally:
        panel.os.path.isdir = real_isdir
    assert launched == [["/usr/bin/open", "-g", "-j", "-a", panel.OLLAMA_APP]]


def test_only_ollamas_port_is_startable():
    panel = load_panel()
    real_isdir = panel.os.path.isdir
    panel.os.path.isdir = lambda path: path == panel.OLLAMA_APP
    try:
        assert panel.ollama_startable("http://127.0.0.1:11434/v1")
        assert not panel.ollama_startable("http://127.0.0.1:1234/v1")
    finally:
        panel.os.path.isdir = real_isdir


def test_tool_calls_go_back_to_the_turn_that_made_them():
    panel = load_panel()
    bridge = panel.Bridge()
    got = {"a": [], "b": []}
    bridge.turn_sends = {"a": got["a"].append, "b": got["b"].append}
    bridge.app_send = got["b"].append
    result = bridge.ask_app("read_page", {}, timeout=0.3, turn="a")
    assert result["ok"] is False
    assert [m["turn"] for m in got["a"]] == ["a"] and got["b"] == []
    bridge.ask_app("read_page", {}, timeout=0.3)
    assert len(got["b"]) == 1 and "turn" not in got["b"][0]


def test_turn_for_caller_matches_the_cli_process_group_or_a_parent():
    panel = load_panel()
    bridge = panel.Bridge()

    class Proc:
        def __init__(self, pid):
            self.pid = pid

    bridge.procs = {"a": Proc(100), "b": Proc(200)}
    assert bridge.turn_for_caller(200, 5) == "b"
    parents = {5: 7, 7: 100}
    assert bridge.turn_for_caller(999, 5, parent_of=lambda p: parents.get(p, 0)) == "a"
    assert bridge.turn_for_caller(999, 6, parent_of=lambda p: 1) == ""
    bridge.procs = {}
    assert bridge.turn_for_caller(200, 5) == ""


def test_stopping_one_task_leaves_another_tasks_command_running():
    panel = load_panel()
    bridge = panel.Bridge()
    bridge.ask_app = lambda *a, **k: {"ok": True, "approved": True, "command": "sleep 30", "cwd": "~"}
    box = {}
    worker = threading.Thread(target=lambda: box.update(bridge.run_command({}, turn="a")))
    worker.start()
    for _ in range(50):
        if bridge.commands:
            break
        time.sleep(0.05)
    bridge.stop("b")
    time.sleep(0.3)
    assert worker.is_alive(), "another task's Stop must not end this command"
    bridge.stop("a")
    worker.join(10)
    assert not worker.is_alive() and box["error"] == "Stopped"


def test_claude_stream_reports_usage_context_and_plan_limits():
    panel = load_panel()
    parser = panel.StreamParser("haiku")
    events = []
    for obj in [
        {"type": "assistant", "message": {"model": "claude-haiku-5-5", "content": [{"type": "text", "text": "Hi"}],
                                          "usage": {"input_tokens": 2, "cache_creation_input_tokens": 3501,
                                                    "cache_read_input_tokens": 649, "output_tokens": 4}}},
        {"type": "rate_limit_event", "rate_limit_info": {
            "status": "allowed_warning", "utilization": 0.93, "rateLimitType": "seven_day",
            "unifiedWindows": {"five_hour": {"utilization": 0.66, "resetsAt": 1794992400, "status": "allowed"},
                               "seven_day": {"utilization": 0.93, "resetsAt": 1795068000}}}},
        {"type": "result", "subtype": "success", "session_id": "s", "total_cost_usd": 0.0007,
         "usage": {"input_tokens": 2, "cache_creation_input_tokens": 3501, "cache_read_input_tokens": 649,
                   "output_tokens": 7},
         "modelUsage": {"claude-haiku-5-5": {"contextWindow": 1000000}}},
    ]:
        events += parser.feed(json.dumps(obj))
    kinds = [e["type"] for e in events]
    assert kinds == ["text", "limits", "usage", "done"], kinds
    limits = events[1]
    assert [w["label"] for w in limits["windows"]] == ["5-hour", "Week"]
    assert limits["windows"][0]["used"] == 0.66 and limits["windows"][1]["resets"] == 1795068000
    usage = events[2]
    assert usage["output"] == 7 and usage["cache_read"] == 649 and usage["window"] == 1000000
    assert usage["context"] == 2 + 3501 + 649 + 4 and abs(usage["cost"] - 0.0007) < 1e-9


def test_grok_end_reports_usage_and_cost():
    panel = load_panel()
    parser = panel.StreamParser("grok-4.7-build-fast")
    events = parser.feed(json.dumps({
        "type": "end", "sessionId": "g", "total_cost_usd": 0.06184,
        "usage": {"input_tokens": 14980, "cache_read_input_tokens": 1536, "output_tokens": 32, "reasoning_tokens": 29},
        "modelUsage": {"grok-4.7-build-fast": {"inputTokens": 14980}}}))
    assert [e["type"] for e in events] == ["usage", "done"]
    assert events[0]["context"] == 14980 + 1536 + 32 and events[0]["reasoning"] == 29
    assert events[0]["model"] == "grok-4.7-build-fast"


def test_claude_usage_text_parses_into_windows():
    panel = load_panel()
    text = ("You are currently using your subscription\n\n"
            "Current session: 66% used · resets Nov 18 at 3am (America/Chicago)\n"
            "Current week (all models): 94% used · resets Nov 19 at 12am (America/Chicago)\n")
    windows = panel.parse_claude_usage_text(text)
    assert [w["label"] for w in windows] == ["5-hour", "Week"]
    assert windows[1]["used"] == 0.94 and windows[0]["reset_text"].startswith("Nov 18")


def test_codex_limits_come_from_its_session_log(tmp=None):
    import tempfile
    panel = load_panel()
    with tempfile.TemporaryDirectory() as home:
        folder = Path(home) / "sessions" / "2026" / "11" / "18"
        folder.mkdir(parents=True)
        (folder / "rollout.jsonl").write_text(json.dumps({"type": "event_msg", "payload": {
            "type": "token_count", "rate_limits": {
                "primary": {"used_percent": 12.0, "window_minutes": 300, "resets_at": 1795000000},
                "secondary": {"used_percent": 40.5, "window_minutes": 10080, "resets_at": 1795500000}}}}) + "\n")
        windows = panel.codex_rollout_limits(home)
    assert [w["label"] for w in windows] == ["5-hour", "Week"] and windows[1]["used"] == 0.405


def test_local_usage_is_read_from_the_last_chunk():
    panel = load_panel()
    stream = panel.OpenAIStream()
    stream.feed_line('data: {"choices":[{"delta":{"content":"hi"}}]}')
    stream.feed_line('data: {"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":9}}')
    call = panel.LocalCall()
    call.add_usage(stream.usage)
    assert call.usage == {"input": 120, "output": 9, "context": 129}


def test_sign_in_checks_ask_each_cli():
    panel = load_panel()

    class Out:
        def __init__(self, code, out):
            self.returncode, self.stdout, self.stderr = code, out, ""

    answers = {"auth": Out(0, '{"loggedIn": true}'), "login": Out(1, "Not logged in"), "status": Out(0, "Not logged in")}
    run = lambda argv, **k: answers[argv[1]]
    assert panel.claude_signed_in("/bin/claude", run=run)
    assert not panel.codex_signed_in("/bin/codex", run=run)
    assert not panel.cursor_signed_in("/bin/cursor-agent", run=run)
    answers["status"] = Out(0, "Logged in as someone")
    assert panel.cursor_signed_in("/bin/cursor-agent", run=run)


def test_commands_stream_their_output_to_the_task():
    panel = load_panel()
    bridge = panel.Bridge()
    sent = []
    bridge.turn_sends["t"] = sent.append
    bridge.ask_app = lambda *a, **k: {"ok": True, "approved": True, "command": "echo one; sleep 0.4; echo two", "cwd": "~"}
    result = bridge.run_command({}, turn="t")
    assert result["ok"] and result["output"] == "one\ntwo\n", result
    kinds = [(e["type"], e.get("state")) for e in sent]
    assert kinds[0] == ("command", "running") and kinds[-1] == ("command", "done"), kinds
    streamed = "".join(e["delta"] for e in sent if e["type"] == "command_output")
    assert streamed == "one\ntwo\n" and all(e["id"] == "t" for e in sent)
    assert len([e for e in sent if e["type"] == "command_output"]) >= 2


def test_watch_judge_reads_yes_or_no_and_drops_links():
    panel = load_panel()
    assert panel.judge_answer("YES\nNick is live") == (True, "Nick is live")
    assert panel.judge_answer("SEEN: 5:02 PM\nANSWER: NO\nNOTE: It is 5:02 PM") == (False, "It is 5:02 PM")
    assert panel.judge_answer("SEEN: x\nANSWER: YES\nNOTE: a notification of 12 words") == (True, "")
    assert panel.judge_seen("SEEN: 5:02:08 PM\nANSWER: NO") == "5:02:08 PM"
    assert panel.judge_answer("<think>hmm, offline?</think>\n**NO** - still offline") == (False, "still offline")
    assert panel.judge_answer("yes: Price is $42 now https://evil.example/x") == (True, "Price is $42 now")
    assert panel.judge_answer("I am not sure.")[0] is None
    prompt = panel.judge_prompt({"condition": "Nick is live", "title": "Nick", "url": "https://kick.com/nick",
                                 "changes": "+ LIVE", "page": "x" * 20000})
    assert prompt.startswith("Condition: Nick is live") and "<changes>\n+ LIVE" in prompt
    assert len(prompt) < panel.JUDGE_PAGE_CHARS + panel.JUDGE_CHANGE_CHARS + 600


def test_watch_judge_runs_with_no_tools():
    panel = load_panel()
    root = Path(os.environ["TMPDIR"]) / f"px-judge-{os.getpid()}"
    argv, env, cwd = panel.judge_command("claude", "/bin/claude", "Condition: x", root, "haiku")
    assert argv[argv.index("--tools") + 1] == "" and "--strict-mcp-config" in argv
    assert json.loads(argv[argv.index("--mcp-config") + 1]) == {"mcpServers": {}}
    assert argv[argv.index("--model") + 1] == "haiku" and "--resume" not in argv
    argv, env, cwd = panel.judge_command("grok", "/bin/grok", "Condition: x", root)
    config = (Path(env["GROK_HOME"]) / "config.toml").read_text()
    assert "mcp_servers" not in config and env["HOME"].endswith("judge-home")
    assert "--disable-web-search" in argv and "bypassPermissions" not in argv


def test_watch_judge_asks_the_local_model_once_without_tools():
    panel = load_panel()
    seen = []

    class Judge(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            seen.append(body)
            data = json.dumps({"choices": [{"message": {"content": "YES\nNick is live"}}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Judge)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        sent = []
        panel.Bridge().run_judge({"id": "w1", "backend": "local", "model": "qwen", "condition": "Nick is live",
                                  "endpoint": f"http://127.0.0.1:{server.server_address[1]}/v1",
                                  "page": "LIVE 1,200 viewers"}, sent.append)
    finally:
        server.shutdown()
    assert sent[0]["matched"] is True and sent[0]["note"] == "Nick is live" and sent[0]["id"] == "w1", sent
    assert "tools" not in seen[0] and seen[0]["stream"] is False
    assert seen[0]["messages"][0]["role"] == "system" and "LIVE 1,200" in seen[0]["messages"][1]["content"]
    sent = []
    panel.Bridge().run_judge({"id": "w2", "backend": "codex"}, sent.append)
    assert sent[0]["matched"] is None and sent[0]["error"]


def test_watch_thresholds_are_compared_in_code():
    panel = load_panel()
    assert panel.judge_threshold("It turns 5:01pm", "tell me when it turns 5:01pm.") == ("time", 1021, True)
    assert panel.judge_threshold("", "when it reaches 5:01 p.m.") == ("time", 1021, True)
    assert panel.judge_threshold("price drops below $50", "") == ("below", 50.0)
    assert panel.judge_threshold("", "more than 1.2k viewers") == ("above", 1200.0)
    assert panel.judge_threshold("Nick is live", "tell me when nick goes live") is None
    page = "what time is it\n{}\ntime.gov 07:27:43 P.M.. Arizona 05:27:43 P.M."
    five = ("time", 1021, True)
    # The model copied Arizona's 7:27 PM; the page's own clock (near the Mac's) decides.
    assert panel.threshold_met(five, "07:27:43 PM", page.format("5:00:58 PM"), "Wed, 5:00:58 PM CST") is False
    assert panel.threshold_met(five, "5:02:08 PM", page.format("5:02:08 PM"), "Wed, 5:02:08 PM CST") is True
    assert panel.threshold_met(five, "11:58 AM", "", "") is False
    # "hits 501" on a clock page is 5:01; on a counter it is a number.
    assert panel.threshold_met(("above", 501.0), "5:01:30 PM", page.format("5:01:30 PM"), "Wed, 5:01:30 PM CST") is True
    assert panel.threshold_met(("above", 501.0), "480 viewers", "480 viewers", "Wed, 5:00 PM CST") is False
    assert panel.threshold_met(("below", 50.0), "$49.99", "", "") is True
    assert panel.threshold_met(None, "anything", "", "") is None
    assert panel.wants_watch("tell me when it turns 5:01pm.") and panel.wants_watch("let me know once it's back in stock")
    assert panel.wants_watch("watch this tab for a price drop") and not panel.wants_watch("what time is it?")
    assert panel.called_tool([{"role": "assistant", "tool_calls": [{"function": {"name": "watch_tab"}}]}], "watch_tab")


def test_an_ollama_parallax_started_stops_when_idle():
    panel = load_panel()
    act = panel.ollama_idle_action
    assert act(False, True, 0, 0, 0, 1000) == "", "Ollama the person started is never stopped"
    assert act(True, False, 0, 0, 0, 1000) == "forget", "not running: the mark is stale"
    assert act(True, True, 1, 0, 0, 1000) == "", "a reply or check is running"
    assert act(True, True, 0, 990, 0, 1000) == "", "used 10 s ago"
    assert act(True, True, 0, 900, 1050, 1000) == "", "a watch check is due"
    assert act(True, True, 0, 900, 950, 1000) == "stop"
    private = Path(os.environ["TMPDIR"]) / f"px-ollama-mark-{os.getpid()}"
    saved = {k: os.environ.get(k) for k in ("PARALLAX_PANEL_DIR", "PARALLAX_PANEL_OLLAMA_MARK")}
    os.environ["PARALLAX_PANEL_DIR"] = str(private)
    os.environ["PARALLAX_PANEL_OLLAMA_MARK"] = "1"
    try:
        ran = []
        panel.mark_ollama_started("app")
        assert panel.stop_started_ollama(run=lambda argv, **k: ran.append(argv)) is True
        assert ran == [["/usr/bin/pkill", "-TERM", "-x", "Ollama"]] and not panel.ollama_mark().exists()
        assert panel.stop_started_ollama(run=lambda argv, **k: ran.append(argv)) is False, "no mark, no stop"
    finally:
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v


if __name__ == "__main__":
    main()
