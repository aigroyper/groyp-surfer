#!/usr/bin/env python3
"""Codex and Cursor in the panel bridge: argv, private config, allow-lists, and stream parsing.
No network and no writes outside a temporary folder."""

import importlib.util
import json
import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent
PANEL = ROOT / "groyp-panel.py"


def load_panel():
    spec = importlib.util.spec_from_file_location("groyp_panel_cli", PANEL)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def private_dir(name):
    path = Path(os.environ.get("TMPDIR", "/tmp")) / f"px-cli-{name}-{os.getpid()}"
    subprocess.run(["/bin/rm", "-rf", str(path)], check=False)
    path.mkdir(parents=True)
    return path


def feed_all(parser, lines):
    events = []
    for line in lines:
        events += parser.feed(json.dumps(line) if not isinstance(line, str) else line)
    return events


def test_codex_home_names_only_the_panel_server_and_turns_built_ins_off():
    panel = load_panel()
    root = private_dir("codex-home")
    os.environ["GROYP_PANEL_DIR"] = str(root)
    try:
        home, cwd = panel.ensure_codex_home(root)
        config = (home / "config.toml").read_text()
        assert "[mcp_servers.groyp-panel]" in config
        assert config.count("[mcp_servers.") == 1
        assert "shell_tool = false" in config and 'web_search = "disabled"' in config
        assert 'sandbox_mode = "read-only"' in config and 'approval_policy = "never"' in config
        assert str(panel.WRAPPER) in config
        assert cwd.is_dir()
        # With GROYP_PANEL_DIR set (tests), the real auth.json is not linked.
        assert not (home / "auth.json").exists()
    finally:
        os.environ.pop("GROYP_PANEL_DIR", None)
        subprocess.run(["/bin/rm", "-rf", str(root)], check=False)


def test_codex_argv_resume_model_effort_and_images():
    panel = load_panel()
    home, cwd = Path("/tmp/h/codex-home"), Path("/tmp/h/cwd")
    argv, env = panel.codex_command("/usr/bin/codex", "hello", "", home, cwd)
    assert argv[:3] == ["/usr/bin/codex", "exec", "--json"]
    assert argv[argv.index("--sandbox") + 1] == "read-only"
    assert argv[-2:] == ["--", "hello"]
    assert "resume" not in argv and "--model" not in argv
    assert env["CODEX_HOME"] == str(home) and env["HOME"] == "/tmp/h/home"
    assert "OPENAI_API_KEY" not in env
    argv, _ = panel.codex_command("/usr/bin/codex", "next", "019a-thread", home, cwd, "gpt-6-astra", "high",
                                  ["/tmp/a.jpg", "/tmp/b.jpg"])
    assert argv[argv.index("--model") + 1] == "gpt-6-astra"
    assert 'model_reasoning_effort="high"' in argv
    assert "--image=/tmp/a.jpg" in argv and "--image=/tmp/b.jpg" in argv
    resume = argv.index("resume")
    assert argv[resume + 1] == "019a-thread" and argv[-2:] == ["--", "next"]
    assert min(i for i, a in enumerate(argv) if a.startswith("--image=")) > resume + 1
    # Unknown values are dropped, not passed through.
    argv, _ = panel.codex_command("/usr/bin/codex", "x", "", home, cwd, "bad model; rm", "turbo")
    assert "--model" not in argv and not any("reasoning" in a for a in argv)
    argv, _ = panel.codex_command("/usr/bin/codex", "x", "", home, cwd, "default", "")
    assert "--model" not in argv


def test_codex_models_come_from_the_model_cache():
    panel = load_panel()
    root = private_dir("codex-models")
    try:
        cache = root / "models_cache.json"
        cache.write_text(json.dumps({"fetched_at": "2026-11-01T00:00:00Z", "models": [
            {"slug": "gpt-6-astra", "display_name": "GPT-6-Astra", "visibility": "list",
             "default_reasoning_level": "low",
             "supported_reasoning_levels": [{"effort": "low"}, {"effort": "high"}, {"effort": "warp"}]},
            {"slug": "codex-auto-review", "display_name": "Hidden", "visibility": "hide"},
            {"slug": "evil; rm -rf", "visibility": "list"},
        ]}))
        models = panel.codex_models([cache, root / "missing.json"])
        assert models == [{"id": "gpt-6-astra", "label": "GPT-6-Astra", "efforts": ["low", "high"], "default": "low"}]
    finally:
        subprocess.run(["/bin/rm", "-rf", str(root)], check=False)


def test_codex_items_outside_the_allow_list_stop_the_turn():
    panel = load_panel()
    check = panel.codex_unexpected
    ok = {"type": "item.started", "item": {"id": "1", "type": "mcp_tool_call", "server": "groyp-panel", "tool": "read_page"}}
    assert check(json.dumps(ok)) is None
    assert check(json.dumps({"type": "item.completed", "item": {"type": "agent_message", "text": "hi"}})) is None
    assert check(json.dumps({"type": "item.completed", "item": {"type": "reasoning", "text": "hm"}})) is None
    assert check(json.dumps({"type": "thread.started", "thread_id": "t"})) is None
    shell = {"type": "item.started", "item": {"type": "command_execution", "command": "cat ~/.ssh/id_rsa"}}
    assert check(json.dumps(shell)) == ["command_execution"]
    assert check(json.dumps({"type": "item.started", "item": {"type": "file_change"}})) == ["file_change"]
    assert check(json.dumps({"type": "item.started", "item": {"type": "web_search"}})) == ["web_search"]
    other = {"type": "item.started", "item": {"type": "mcp_tool_call", "server": "groyp-surfer", "tool": "navigate"}}
    assert check(json.dumps(other)) == ["groyp-surfer__navigate"]
    other["item"]["server"] = "parallax"
    assert check(json.dumps(other)) == ["parallax__navigate"]
    assert check(json.dumps({"type": "item.started", "item": {"type": "brand_new_tool"}})) == ["brand_new_tool"]
    assert check("not json") is None


def test_codex_stream_becomes_text_tools_and_done():
    panel = load_panel()
    parser = panel.CodexParser()
    events = feed_all(parser, [
        {"type": "thread.started", "thread_id": "019a-thread"},
        {"type": "turn.started"},
        {"type": "item.completed", "item": {"id": "r0", "type": "reasoning", "text": "**Opening the page**"}},
        {"type": "item.started", "item": {"id": "m1", "type": "mcp_tool_call", "server": "groyp-panel",
                                          "tool": "navigate", "arguments": {"url": "https://example.com"},
                                          "status": "in_progress"}},
        {"type": "item.completed", "item": {"id": "m1", "type": "mcp_tool_call", "server": "groyp-panel",
                                            "tool": "navigate", "arguments": {"url": "https://example.com"},
                                            "result": {"content": [{"type": "text", "text": "{\"ok\": true}"}]},
                                            "status": "completed"}},
        {"type": "item.completed", "item": {"id": "m2", "type": "mcp_tool_call", "server": "groyp-panel",
                                            "tool": "click", "arguments": {"ref": "ref_3"},
                                            "result": {"content": [{"type": "text", "text": "You denied this action"}]},
                                            "status": "completed"}},
        {"type": "error", "message": "Reconnecting... 1/5"},
        {"type": "item.completed", "item": {"id": "a1", "type": "agent_message", "text": "Example Domain is open."}},
        {"type": "item.completed", "item": {"id": "a2", "type": "agent_message", "text": "Done."}},
        {"type": "turn.completed", "usage": {"input_tokens": 10}},
    ])
    kinds = [e["type"] for e in events]
    assert kinds == ["thought", "tool", "tool", "tool", "text", "text", "usage", "done"], kinds
    assert events[1] == {"type": "tool", "name": "Open", "detail": "https://example.com", "state": "running"}
    assert events[2]["state"] == "done" and events[3]["state"] == "denied"
    assert events[4]["delta"] == "Example Domain is open." and events[5]["delta"] == "\n\nDone."
    assert events[-1] == {"type": "done", "session": "019a-thread"}
    assert parser.finish(0, "", False) == []


def test_codex_failure_and_sign_in_errors_read_plainly():
    panel = load_panel()
    parser = panel.CodexParser()
    events = feed_all(parser, [{"type": "turn.failed", "error": {"message": "unexpected status 401 Unauthorized"}}])
    assert events[0]["type"] == "error" and "codex login" in events[0]["text"]
    parser = panel.CodexParser()
    feed_all(parser, [{"type": "error", "message": "stream disconnected"}])
    assert parser.finish(1, "", False) == [{"type": "error", "text": "stream disconnected"}]
    assert panel.CodexParser().finish(0, "", True)[0]["type"] == "done"


def test_cursor_workspace_config_and_argv():
    panel = load_panel()
    root = private_dir("cursor")
    try:
        cwd = panel.ensure_cursor_workspace(root)
        mcp = json.loads((cwd / ".cursor" / "mcp.json").read_text())
        assert list(mcp["mcpServers"]) == ["groyp-panel"]
        perms = json.loads((cwd / ".cursor" / "cli.json").read_text())["permissions"]
        assert "Shell(*)" in perms["deny"] and "Mcp(groyp-surfer:*)" in perms["deny"]
        # The terminal server's name before the rename, still in older ~/.cursor/mcp.json files.
        assert "Mcp(parallax:*)" in perms["deny"]
        assert perms["allow"] == ["Mcp(groyp-panel:*)"]
    finally:
        subprocess.run(["/bin/rm", "-rf", str(root)], check=False)
    argv, env = panel.cursor_command("/x/cursor-agent", "hello", "", Path("/tmp/ws"))
    assert argv[:4] == ["/x/cursor-agent", "-p", "--output-format", "stream-json"]
    assert argv[-1] == "hello" and "--resume" not in argv and "--model" not in argv
    assert "--force" not in argv and "CURSOR_API_KEY" not in env
    argv, _ = panel.cursor_command("/x/cursor-agent", "next", "chat-1", Path("/tmp/ws"), "sonnet-4.5-thinking")
    assert argv[argv.index("--resume") + 1] == "chat-1"
    assert argv[argv.index("--model") + 1] == "sonnet-4.5-thinking"


def test_cursor_models_parse_from_the_cli_list():
    panel = load_panel()
    text = "Available models\n\nauto - Auto  (current)\ngpt-5 - GPT-5\nsonnet-4.5-thinking - Claude 4.5 Sonnet (Thinking)\n" \
           "\x1b[2mTip: use --model <id>\x1b[0m\n"
    assert panel.parse_cursor_models(text) == [
        {"id": "auto", "label": "Auto"},
        {"id": "gpt-5", "label": "GPT-5"},
        {"id": "sonnet-4.5-thinking", "label": "Claude 4.5 Sonnet (Thinking)"},
    ]


def test_cursor_tools_outside_the_allow_list_stop_the_turn():
    panel = load_panel()
    check = panel.cursor_unexpected
    mcp = {"type": "tool_call", "subtype": "started", "call_id": "c1",
           "tool_call": {"mcpToolCall": {"args": {"name": "groyp-panel-read_page", "args": {},
                                                  "toolName": "read_page", "providerIdentifier": "groyp-panel"}}}}
    assert check(json.dumps(mcp)) is None
    terminal = json.loads(json.dumps(mcp))
    terminal["tool_call"]["mcpToolCall"]["args"]["providerIdentifier"] = "groyp-surfer"
    assert check(json.dumps(terminal)) == ["groyp-surfer__read_page"]
    terminal["tool_call"]["mcpToolCall"]["args"]["providerIdentifier"] = "parallax"
    assert check(json.dumps(terminal)) == ["parallax__read_page"]
    shell = {"type": "tool_call", "subtype": "started", "tool_call": {"shellToolCall": {"args": {"command": "ls"}}}}
    assert check(json.dumps(shell)) == ["shellToolCall"]
    read = {"type": "tool_call", "subtype": "started", "tool_call": {"readToolCall": {"args": {"path": "/etc/hosts"}}}}
    assert check(json.dumps(read)) == ["readToolCall"]
    todo = {"type": "tool_call", "subtype": "started", "tool_call": {"updateTodosToolCall": {"args": {}}}}
    assert check(json.dumps(todo)) is None
    assert check(json.dumps({"type": "assistant", "message": {}})) is None


def test_cursor_stream_becomes_text_tools_and_done():
    panel = load_panel()
    parser = panel.CursorParser()
    started = {"type": "tool_call", "subtype": "started", "call_id": "c1", "session_id": "chat-1",
               "tool_call": {"mcpToolCall": {"args": {"toolName": "navigate", "providerIdentifier": "groyp-panel",
                                                      "args": {"url": "https://example.com"}}}}}
    done = json.loads(json.dumps(started))
    done["subtype"] = "completed"
    done["tool_call"]["mcpToolCall"]["result"] = {"success": {"content": [{"text": {"text": "{\"ok\": true}"}}]}}
    events = feed_all(parser, [
        {"type": "system", "subtype": "init", "session_id": "chat-1", "model": "Auto"},
        {"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": "open example"}]}},
        {"type": "thinking", "subtype": "delta", "text": "Opening"},
        started, done,
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "Example "}]}},
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "is open."}]}},
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "Example is open."}]}},
        {"type": "result", "subtype": "success", "is_error": False, "result": "Example is open.", "session_id": "chat-1"},
    ])
    kinds = [e["type"] for e in events]
    assert kinds == ["thought", "tool", "tool", "text", "text", "done"], events
    assert events[1]["name"] == "Open" and events[1]["state"] == "running" and events[2]["state"] == "done"
    assert "".join(e["delta"] for e in events if e["type"] == "text") == "Example is open."
    assert events[-1] == {"type": "done", "session": "chat-1"}
    failed = panel.CursorParser()
    assert "cursor-agent login" in failed.finish(1, "Error: Not authenticated. Run cursor-agent login", False)[0]["text"]


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
