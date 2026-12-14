# Copyright 2026 The Groyp Surfer Authors
# Licensed under the MIT license; see the LICENSE file.
"""Tests for the assistant bridge's pure logic (assistant/bridge). No CLI or model server runs.

Run from the repository root: python3 -m unittest discover -s assistant/tests
"""

import contextlib
import importlib.util
import io
import json
import os
import re
import sys
import tempfile
import unittest
import urllib.parse
from pathlib import Path

# Keep __pycache__ out of assistant/bridge, which is copied into the app.
sys.dont_write_bytecode = True

ASSISTANT = Path(__file__).resolve().parents[1]
BRIDGE_DIR = ASSISTANT / "bridge"


def load(filename, name):
    spec = importlib.util.spec_from_file_location(name, BRIDGE_DIR / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


panel = load("parallax-panel.py", "parallax_panel_under_test")
mcp = load("parallax-panel-mcp.py", "parallax_panel_mcp_under_test")

JPEG = "A" * 64  # Valid base64 of the minimum length the bridge accepts.


class SearchFallbackTest(unittest.TestCase):
    def test_invented_search_tools_go_to_duckduckgo(self):
        for name in ("search", "web_search", "google", "google_search", "search_web"):
            tool, args = panel.local_alias(name, {"query": " cheap usb-c charger "})
            self.assertEqual(tool, "navigate", name)
            parsed = urllib.parse.urlsplit(args["url"])
            self.assertEqual(parsed.scheme, "https")
            self.assertEqual(parsed.hostname, "duckduckgo.com")
            self.assertEqual(urllib.parse.parse_qs(parsed.query)["q"], ["cheap usb-c charger"])

    def test_query_words_from_other_argument_names(self):
        self.assertEqual(panel.local_alias("search", {"q": "a&b"})[1]["url"], "https://duckduckgo.com/?q=a%26b")
        self.assertEqual(panel.local_alias("search", {"text": "x y"})[1]["url"], "https://duckduckgo.com/?q=x+y")

    def test_empty_search_is_left_alone(self):
        self.assertEqual(panel.local_alias("search", {"query": "  "}), ("search", {"query": "  "}))
        self.assertEqual(panel.local_alias("search", {"query": 5}), ("search", {"query": 5}))

    def test_open_aliases_become_navigate(self):
        for name in ("open", "open_url", "goto", "go_to", "visit", "browse"):
            self.assertEqual(panel.local_alias(name, {"url": "https://example.com"}),
                             ("navigate", {"url": "https://example.com"}))
        self.assertEqual(panel.local_alias("open", {"link": "example.com"}), ("navigate", {"url": "example.com"}))

    def test_known_tools_pass_through(self):
        self.assertEqual(panel.local_alias("read_page", {"filter": "all"}), ("read_page", {"filter": "all"}))
        self.assertEqual(panel.local_alias("navigate", None), ("navigate", {}))

    def test_unknown_tools_pass_through(self):
        self.assertEqual(panel.local_alias("teleport", {"x": 1}), ("teleport", {"x": 1}))

    def test_no_google_endpoint_anywhere_in_the_assistant(self):
        pattern = re.compile(r"(?:[a-z0-9-]+\.)*(?:google|googleapis|gstatic)\.[a-z]{2,}(?:\.[a-z]{2})?", re.I)
        hits = []
        for path in ASSISTANT.rglob("*"):
            if path.is_dir() or "tests" in path.parts or path.suffix not in (".py", ".js", ".html", ".css", ".json"):
                continue
            for number, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
                if pattern.search(line):
                    hits.append(f"{path.relative_to(ASSISTANT)}:{number}: {line.strip()[:100]}")
        self.assertEqual(hits, [])


class GrokArgvTest(unittest.TestCase):
    def test_flags_allow_list_and_env(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "grok-home"
            os.environ["PARALLAX_VIA"] = "terminal"
            try:
                argv, env = panel.grok_command("/bin/grok", "hi", "", home, Path(tmp) / "cwd")
            finally:
                os.environ.pop("PARALLAX_VIA", None)
        self.assertEqual(argv[:3], ["/bin/grok", "-p", "hi"])
        self.assertEqual(argv[argv.index("--tools") + 1], "use_tool,search_tool")
        for flag in ("--disable-web-search", "--no-subagents", "--verbatim", "--always-approve"):
            self.assertIn(flag, argv)
        self.assertNotIn("--resume", argv)
        self.assertNotIn("--model", argv)
        self.assertEqual(env["GROK_HOME"], str(home))
        self.assertEqual(env["HOME"], str(Path(tmp) / "home"))
        self.assertNotIn("PARALLAX_VIA", env)

    def test_model_effort_and_session(self):
        argv, _ = panel.grok_command("g", "hi", "sess-1", Path("/h/x"), Path("/c"), model="grok-4.7", effort="high")
        self.assertEqual(argv[argv.index("--model") + 1], "grok-4.7")
        self.assertEqual(argv[argv.index("--reasoning-effort") + 1], "high")
        self.assertEqual(argv[argv.index("--resume") + 1], "sess-1")

    def test_unknown_model_and_effort_dropped(self):
        argv, _ = panel.grok_command("g", "hi", "", Path("/h/x"), Path("/c"), model="evil --flag", effort="turbo")
        self.assertNotIn("--model", argv)
        self.assertNotIn("--reasoning-effort", argv)

    def test_images_become_acp_blocks(self):
        args = panel.grok_prompt_args("look", [JPEG, "not base64!"])
        self.assertEqual(args[0], "--prompt-json")
        payload = json.loads(args[1])
        self.assertEqual(payload["content"][0], {"type": "text", "text": "look"})
        self.assertEqual(len(payload["content"]), 2)
        self.assertEqual(payload["content"][1]["mimeType"], "image/jpeg")


class ClaudeArgvTest(unittest.TestCase):
    def test_locked_down_flags(self):
        argv, env, stdin = panel.claude_command("/bin/claude", "hi", "", "/m.json", "/cwd")
        self.assertEqual(argv[:3], ["/bin/claude", "-p", "hi"])
        self.assertEqual(argv[argv.index("--tools") + 1], "")
        self.assertEqual(argv[argv.index("--allowedTools") + 1], "mcp__parallax-panel")
        self.assertEqual(argv[argv.index("--permission-mode") + 1], "dontAsk")
        self.assertEqual(argv[argv.index("--setting-sources") + 1], "")
        self.assertEqual(argv[argv.index("--mcp-config") + 1], "/m.json")
        self.assertIn("--strict-mcp-config", argv)
        self.assertIn("--disable-slash-commands", argv)
        self.assertIsNone(stdin)

    def test_model_effort_session(self):
        argv, _, _ = panel.claude_command("c", "hi", "s1", "/m", "/w", model="sonnet", effort="max")
        self.assertEqual(argv[argv.index("--model") + 1], "sonnet")
        self.assertEqual(argv[argv.index("--effort") + 1], "max")
        self.assertEqual(argv[argv.index("--resume") + 1], "s1")
        argv, _, _ = panel.claude_command("c", "hi", "", "/m", "/w", model="gpt-5", effort="ultra")
        self.assertNotIn("--model", argv)
        self.assertNotIn("--effort", argv)

    def test_images_go_over_stdin(self):
        argv, _, stdin = panel.claude_command("c", "what is this", "", "/m", "/w", images=[JPEG])
        self.assertEqual(argv[1:4], ["-p", "--input-format", "stream-json"])
        self.assertNotIn("what is this", argv)
        message = json.loads(stdin)
        self.assertEqual(message["type"], "user")
        kinds = [part["type"] for part in message["message"]["content"]]
        self.assertEqual(kinds, ["text", "image"])


class CodexCursorArgvTest(unittest.TestCase):
    def test_codex(self):
        os.environ["OPENAI_API_KEY"] = "test-not-a-key"
        try:
            argv, env = panel.codex_command("/n/codex", "-rm me", "s", Path("/r/codex-home"), Path("/c"),
                                            model="gpt-5", effort="low", image_paths=["/i/0.jpg"])
        finally:
            os.environ.pop("OPENAI_API_KEY", None)
        self.assertEqual(argv[-2:], ["--", "-rm me"])
        self.assertIn("--sandbox", argv)
        self.assertEqual(argv[argv.index("--sandbox") + 1], "read-only")
        self.assertLess(argv.index("resume"), argv.index("--image=/i/0.jpg"))
        self.assertEqual(env["CODEX_HOME"], "/r/codex-home")
        self.assertNotIn("OPENAI_API_KEY", env)
        self.assertTrue(env["PATH"].startswith("/n:"))

    def test_cursor(self):
        argv, env = panel.cursor_command("/x/cursor-agent", "hi", "", Path("/w"), model="bad model")
        self.assertEqual(argv[-1], "hi")
        self.assertNotIn("--model", argv)
        self.assertEqual(env["NO_COLOR"], "1")

    def test_cli_model_ids(self):
        self.assertTrue(panel.cli_model_ok("gpt-5.1-codex"))
        self.assertFalse(panel.cli_model_ok("default"))
        self.assertFalse(panel.cli_model_ok("--help"))
        self.assertFalse(panel.cli_model_ok("a b"))


class ImagesTest(unittest.TestCase):
    def test_limits(self):
        self.assertEqual(panel.image_list(JPEG), [JPEG])
        self.assertEqual(panel.image_list([JPEG] * 9), [JPEG] * panel.IMAGES_MAX)
        self.assertEqual(panel.image_list(["short", "A" * 65, None, JPEG]), [JPEG])
        self.assertEqual(panel.image_list({"a": 1}), [])
        big = "A" * panel.GROK_IMAGE_LIMIT
        self.assertEqual(len(panel.image_list([big, big, big])), 2)  # The third passes the total.

    def test_turn_images_reads_old_single_image(self):
        self.assertEqual(panel.turn_images({"image": JPEG}), [JPEG])
        self.assertEqual(panel.turn_images({"images": [JPEG], "image": "x"}), [JPEG])


class SmallHelpersTest(unittest.TestCase):
    def test_token(self):
        self.assertTrue(panel.token_ok("abc", "abc"))
        self.assertFalse(panel.token_ok("abc", ""))
        self.assertFalse(panel.token_ok(None, "abc"))
        self.assertFalse(panel.token_ok("abd", "abc"))
        self.assertEqual(len(panel.new_token()), 64)

    def test_parse_grok_models(self):
        text = "Models:\n  * grok-4.7 (default)\n  - grok-4.6\n  * grok-4.7\nnot a model\n"
        self.assertEqual(panel.parse_grok_models(text), ["grok-4.7", "grok-4.6"])

    def test_local_endpoint(self):
        self.assertEqual(panel.normalize_local_endpoint("http://127.0.0.1:11434"), ("http://127.0.0.1:11434/v1", ""))
        self.assertEqual(panel.normalize_local_endpoint("http://[::1]:8080/v1/")[0], "http://[::1]:8080/v1")
        for bad in ("", "https://127.0.0.1:1/v1", "http://example.com:80/v1", "http://localhost/v1",
                    "http://u:p@localhost:1/v1", "http://localhost:1/other"):
            self.assertEqual(panel.normalize_local_endpoint(bad)[0], "", bad)

    def test_app_timeout(self):
        self.assertEqual(panel.app_timeout("read_page"), 660)
        self.assertEqual(panel.app_timeout("create_file"), 660)
        self.assertEqual(panel.app_timeout("click"), 120)

    def test_status_dir_override(self):
        os.environ["PARALLAX_PANEL_DIR"] = "/tmp/panel-test"
        try:
            self.assertEqual(panel.status_dir(), Path("/tmp/panel-test"))
            self.assertEqual(panel.cli_root(), Path("/tmp/panel-test/cli"))
        finally:
            os.environ.pop("PARALLAX_PANEL_DIR")

    def test_log_goes_to_stderr(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()) as out:
            panel.log("something broke", OSError("disk full"))
        self.assertIn("something broke: OSError: disk full", err.getvalue())
        self.assertEqual(out.getvalue(), "")


class LocalModelTest(unittest.TestCase):
    def test_local_tools_are_short_and_have_no_column_target(self):
        tools = panel.local_tools()
        names = [t["function"]["name"] for t in tools]
        self.assertEqual(set(names), set(panel.LOCAL_TOOL_NAMES))
        for tool in tools:
            props = tool["function"]["parameters"]["properties"]
            self.assertNotIn("target", props)
            if tool["function"]["name"] not in ("select_tab", "close_tab"):
                self.assertNotIn("index", props)

    def test_text_tool_calls(self):
        text = ('<tool_call>{"name": "navigate", "arguments": {"url": "https://a.example"}}</tool_call>'
                '<tool_call>{"name": "rm", "arguments": {}}</tool_call><tool_call>{bad}</tool_call>'
                '<tool_call>{"name": "click", "arguments": "{\\"ref\\": \\"ref_2\\"}"}</tool_call>')
        calls = panel.text_tool_calls(text, {"navigate", "click"})
        self.assertEqual([c["name"] for c in calls], ["navigate", "click"])
        self.assertEqual(calls[1]["arguments"], {"ref": "ref_2"})

    def test_promises_and_watches(self):
        self.assertTrue(panel.promised_action("Sure. I will navigate to Amazon now."))
        self.assertTrue(panel.promised_action("You can open the page yourself."))
        self.assertFalse(panel.promised_action("The price is $5."))
        self.assertTrue(panel.wants_watch("tell me when Nick goes live"))
        self.assertFalse(panel.wants_watch("what time is it"))

    def test_local_arguments_clamp_views(self):
        self.assertEqual(panel.local_arguments("read_page", {"max_chars": 500})["max_chars"], 2500)
        self.assertEqual(panel.local_arguments("read_page", {"max_chars": "x"})["max_chars"], panel.LOCAL_VIEW_CHARS)
        self.assertEqual(panel.local_arguments("click", {"ref": "ref_1"}), {"ref": "ref_1"})

    def test_prune_page_views(self):
        messages = [
            {"role": "assistant", "tool_calls": [{"id": "a", "function": {"name": "read_page"}}]},
            {"role": "tool", "tool_call_id": "a", "content": "old"},
            {"role": "assistant", "tool_calls": [{"id": "b", "function": {"name": "click"}}]},
            {"role": "tool", "tool_call_id": "b", "content": "clicked"},
            {"role": "assistant", "tool_calls": [{"id": "c", "function": {"name": "find"}}]},
            {"role": "tool", "tool_call_id": "c", "content": "new"},
        ]
        out = panel.prune_page_views(messages)
        self.assertEqual([m.get("content") for m in out if m["role"] == "tool"],
                         [panel.LOCAL_OLD_VIEW, "clicked", "new"])

    def test_tool_result_text(self):
        self.assertEqual(panel.tool_result_text({"view": "- link [ref_1]"}), "- link [ref_1]")
        shot = json.loads(panel.tool_result_text({"ok": True, "image_png_base64": "xx"}))
        self.assertNotIn("image_png_base64", shot)
        self.assertIn("screenshot", shot)
        self.assertTrue(panel.tool_result_text({"view": "x" * 10000}).endswith("…"))
        self.assertIn("No result", panel.tool_result_text(None))

    def test_openai_stream_assembles_calls(self):
        stream = panel.OpenAIStream()
        events = []
        for line in [
            'data: {"choices":[{"delta":{"content":"Hi"}}]}',
            ": keep-alive",
            "data: not json",
            'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"nav","arguments":"{\\"url\\""}}]}}]}',
            'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"igate","arguments":":\\"x\\"}"}}]}}]}',
            'data: {"choices":[],"usage":{"prompt_tokens":3}}',
            "data: [DONE]",
        ]:
            events += stream.feed_line(line)
        self.assertEqual(events, [{"type": "text", "delta": "Hi"}])
        self.assertEqual(stream.tool_calls()[0]["name"], "navigate")
        self.assertEqual(stream.tool_calls()[0]["arguments"], {"url": "x"})
        self.assertEqual(stream.usage, {"prompt_tokens": 3})

    def test_ollama_idle(self):
        self.assertEqual(panel.ollama_idle_action(False, True, False, 0, 0, 1000), "")
        self.assertEqual(panel.ollama_idle_action(True, False, False, 0, 0, 1000), "forget")
        self.assertEqual(panel.ollama_idle_action(True, True, True, 0, 0, 1000), "")
        self.assertEqual(panel.ollama_idle_action(True, True, False, 990, 0, 1000), "")
        self.assertEqual(panel.ollama_idle_action(True, True, False, 0, 2000, 1000), "")
        self.assertEqual(panel.ollama_idle_action(True, True, False, 0, 0, 1000), "stop")


class JudgeTest(unittest.TestCase):
    def test_judge_answer(self):
        self.assertEqual(panel.judge_answer("ANSWER: YES\nNOTE: Nick is live")[0], True)
        self.assertEqual(panel.judge_answer("<think>yes yes</think>NO, still offline")[0], False)
        self.assertEqual(panel.judge_answer("maybe")[0], None)


class McpServerTest(unittest.TestCase):
    def test_served_tools_have_no_column_target(self):
        names = [name for name, _, _ in mcp.served_tools()]
        self.assertIn("navigate", names)
        self.assertIn("run_command", names)
        for removed in ("grok_panel", "ask_grok", "read_grok", "status"):
            self.assertNotIn(removed, names)
        for name, description, props in mcp.served_tools():
            if name != "press_key":
                self.assertNotIn("target", props, name)
            else:
                self.assertNotIn("grok", props["target"]["enum"])
            self.assertNotIn("target grok", description, name)

    def test_protocol(self):
        init = mcp.handle({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "1999"}})
        self.assertEqual(init["result"]["protocolVersion"], "2025-03-26")
        listed = mcp.handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        self.assertEqual(len(listed["result"]["tools"]), len(mcp.served_tools()))
        self.assertIsNone(mcp.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}))
        self.assertEqual(mcp.handle({"jsonrpc": "2.0", "id": 3, "method": "nope"})["error"]["code"], -32601)

    def test_result_content_splits_image(self):
        content = mcp.result_content({"ok": True, "image_png_base64": "iVBOR"})["content"]
        self.assertEqual([c["type"] for c in content], ["text", "image"])
        self.assertEqual(mcp.result_content({"view": "a\nb"})["content"][0]["text"], "a\nb")

    def test_call_without_bridge(self):
        os.environ["PARALLAX_PANEL_FILE"] = "/nonexistent/panel.json"
        saved = mcp.PANEL_FILES
        mcp.PANEL_FILES = []
        try:
            self.assertEqual(mcp.call("list_tabs", {})["ok"], False)
        finally:
            mcp.PANEL_FILES = saved
            os.environ.pop("PARALLAX_PANEL_FILE")


if __name__ == "__main__":
    unittest.main()
