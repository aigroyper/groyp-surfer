#!/usr/bin/env python3
"""MCP server for the running Parallax browser.

Cursor launches this over stdio. It forwards each tool call to Parallax's
localhost agent (see agent.json in the app container). If Parallax isn't
running, tools return that error instead of failing the protocol.
"""

import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

STATUS_FILES = [
    Path.home() / "Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax/agent.json",
    Path.home() / "Library/Application Support/Parallax/agent.json",
]

TOOLS = [
    ("status", "Whether Parallax is running, how many tabs are open, and if the Grok panel is open.", {}),
    ("list_tabs", "List open tabs: 1-based index, id, title, url, loading, selected.", {}),
    ("new_tab", "Open a tab. Pass url to load it, or omit url for the start page.", {"url": {"type": "string"}}),
    ("select_tab", "Focus a tab by 1-based index or id prefix.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("close_tab", "Close a tab by index or id. Defaults to the selected tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("navigate", "Load an http(s) URL in a tab (selected tab if index/tab omitted).", {"url": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("back", "Go back in a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("forward", "Go forward in a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("reload", "Reload a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("stop", "Stop loading a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("read_page", "Title, URL, visible text, and numbered controls (e1, e2, …). Use those ids with click, type_text, and press_key. The assistant column is not a page; target grok returns an error.", {"index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("click", "Click a control. Pass ref from read_page. selector or visible text are fallbacks. target grok returns an error: the assistant column is not a web page.", {"ref": {"type": "string"}, "selector": {"type": "string"}, "text": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("type_text", "Type into a control. Pass ref from read_page, or selector. submit presses Enter / submits the form. target grok returns an error: the assistant column is not a web page.", {"text": {"type": "string"}, "ref": {"type": "string"}, "selector": {"type": "string"}, "submit": {"type": "boolean"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("press_key", "Dispatch a key (Enter, Escape, Tab, ArrowDown, …). Pass ref to focus that control first. target grok returns an error: the assistant column is not a web page.", {"key": {"type": "string"}, "ref": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("eval", "Run a JavaScript expression in the page and return its value. target grok returns an error: the assistant column is not a web page.", {"script": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("screenshot", "PNG screenshot of a tab. target grok returns an error: the assistant column is not a web page.", {"index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("grok_panel", "Open, collapse, or toggle the assistant column.", {"state": {"type": "string", "enum": ["open", "collapse", "toggle"]}}),
    ("ask_grok", "Open the Parallax assistant column and draft a prompt there. Does not press Send.", {"prompt": {"type": "string"}}),
    ("read_grok", "Open the Parallax assistant column and return its transcript.", {}),
]


def status():
    override = os.environ.get("PARALLAX_AGENT_FILE")
    paths = ([Path(override)] if override else []) + STATUS_FILES
    for path in paths:
        try:
            return json.loads(path.read_text())
        except (OSError, json.JSONDecodeError):
            continue
    return None


def call(name, arguments):
    info = status()
    if not info:
        return {"ok": False, "error": "Parallax isn't running. Launch the app, then try again."}
    body = json.dumps({"tool": name, "arguments": arguments or {}}).encode()
    headers = {"Authorization": f"Bearer {info['token']}", "Content-Type": "application/json"}
    via = os.environ.get("PARALLAX_VIA")
    if via in ("tunnel", "panel"):
        headers["X-Parallax-Via"] = via
    req = urllib.request.Request(
        f"http://127.0.0.1:{info['port']}/v1/call",
        data=body,
        headers=headers,
    )
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            return json.loads(resp.read().decode())
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        return {"ok": False, "error": f"Parallax didn't answer: {exc}"}


def tool_schema(name, description, props):
    return {
        "name": name,
        "description": description,
        "inputSchema": {"type": "object", "properties": props, "additionalProperties": False},
    }


def result_content(payload):
    content = []
    image = payload.pop("image_png_base64", None) if isinstance(payload, dict) else None
    text = json.dumps(payload, ensure_ascii=False)
    content.append({"type": "text", "text": text})
    if image:
        content.append({"type": "image", "data": image, "mimeType": "image/png"})
    return {"content": content}


def handle(msg):
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        supported = {"2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25", "2026-07-28"}
        requested = ((msg.get("params") or {}).get("protocolVersion"))
        version = requested if requested in supported else "2025-03-26"
        return {"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": version,
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "parallax", "version": "0.1"},
        }}
    if method and method.startswith("notifications/"):
        return None
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": mid, "result": {"tools": [tool_schema(*t) for t in TOOLS]}}
    if method == "tools/call":
        params = msg.get("params") or {}
        payload = call(params.get("name"), params.get("arguments") or {})
        return {"jsonrpc": "2.0", "id": mid, "result": result_content(payload)}
    if method == "ping":
        return {"jsonrpc": "2.0", "id": mid, "result": {}}
    if mid is not None:
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"Unknown method {method}"}}
    return None


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            continue
        reply = handle(msg)
        if reply is not None:
            sys.stdout.write(json.dumps(reply) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
