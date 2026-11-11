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
    assert "run_terminal_cmd" in argv[argv.index("--disallowed-tools") + 1]
    assert env["GROK_HOME"] == str(home)
    bare, _ = panel.grok_command("/usr/bin/grok", "hello", "", home, cwd)
    assert "--resume" not in bare
    mcp = panel.ensure_claude_config(private / "cli")
    claude, _ = panel.claude_command("/usr/bin/claude", "hello", "sid", mcp, cwd)
    assert claude[1] == "-p"
    assert "--verbose" in claude
    assert claude[claude.index("--output-format") + 1] == "stream-json"
    assert "--mcp-config" in claude and str(mcp) in claude
    assert "--strict-mcp-config" in claude
    assert "--resume" in claude and "sid" in claude
    assert "Bash" in claude[claude.index("--disallowedTools") + 1]
    assert "Edit" in claude[claude.index("--disallowedTools") + 1]
    if before is not None:
        assert USER_CONFIG.read_bytes() == before
    subprocess.run(["/bin/rm", "-rf", str(private)], check=False)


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
        assert status and status["token"] == "test-token"
        sock = socket.create_connection(("127.0.0.1", status["port"]), timeout=5)
        sock.sendall((json.dumps({
            "type": "turn", "id": "t1", "backend": "grok", "session": "",
            "text": "hello", "token": "test-token",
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
        assert status and status["token"] == "test-token"
        app = socket.create_connection(("127.0.0.1", status["port"]), timeout=5)
        app.sendall((json.dumps({"type": "attach", "token": "test-token"}) + "\n").encode())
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
                "type": "tool_result", "token": "test-token", "id": call["id"],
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


def main():
    test_argv_and_home_leave_the_user_server_alone()
    test_parser_appends_deltas_and_updates_a_tool()
    test_ndjson_turn_delta_and_done()
    test_panel_mcp_asks_the_bridge_to_run_the_tool()
    print("ok")


if __name__ == "__main__":
    main()
