#!/usr/bin/env python3
"""MCP server for the assistant column only, started over stdio by the CLI the column runs.

Tool calls go to the panel bridge on 127.0.0.1 (port and token from panel.json). The bridge
asks Groyp Surfer to run the tool and returns that result. This process does not open a port.
The bridge also reads BROWSER_TOOLS from here for local models (openai_tools).
"""

import json
import re
import os
import pwd
import socket
import sys
import uuid
from pathlib import Path

# The account's home, not $HOME: the bridge gives Grok an empty HOME of its own,
# and this process inherits it.
USER_HOME = Path(pwd.getpwuid(os.getuid()).pw_dir)
# The bridge sets PARALLAX_PANEL_FILE; this is where a bridge without PARALLAX_ASSISTANT_HOME writes it.
PANEL_FILES = [
    USER_HOME / "Library/Application Support/Parallax/panel.json",
]


def panel_status():
    override = os.environ.get("PARALLAX_PANEL_FILE")
    paths = ([Path(override)] if override else []) + PANEL_FILES
    for path in paths:
        try:
            return json.loads(path.read_text())
        except (OSError, json.JSONDecodeError):
            continue
    return None


def call(name, arguments):
    info = panel_status()
    if not info or not info.get("port") or not info.get("token"):
        return {"ok": False, "error": "The assistant bridge isn't running."}
    payload = {
        "type": "call",
        "token": info["token"],
        "id": uuid.uuid4().hex,
        "name": name,
        "arguments": arguments or {},
        # The bridge finds which column task this call belongs to from the CLI process it started.
        "pgid": os.getpgrp(),
        "pid": os.getpid(),
    }
    try:
        sock = socket.create_connection(("127.0.0.1", int(info["port"])), timeout=5)
        # A command may run 10 minutes after the person approves it.
        # A page read may wait on the prompt-injection card (up to 10 minutes).
        sock.settimeout(780 if name in ("run_command", "read_page", "get_page_text", "find", "batch", "upload_file", "create_file") else 120)
        sock.sendall((json.dumps(payload) + "\n").encode())
        buf = b""
        while b"\n" not in buf:
            chunk = sock.recv(256 * 1024)
            if not chunk:
                break
            buf += chunk
        sock.close()
        if not buf:
            return {"ok": False, "error": "The assistant bridge closed the connection."}
        msg = json.loads(buf.split(b"\n", 1)[0].decode())
    except (OSError, TimeoutError, json.JSONDecodeError, TypeError, ValueError) as exc:
        return {"ok": False, "error": f"The assistant bridge didn't answer: {exc}"}
    result = msg.get("result")
    if isinstance(result, dict):
        return result
    return {"ok": False, "error": msg.get("text") or "No result"}


BROWSER_TOOLS = [
    ("list_tabs", "List open tabs: 1-based index, id, title, url, loading, selected.", {}),
    ("search_history", "Search the person's browsing history in this window's profile. Every word must appear in the page title or address. Returns title, address, last visit, and visit count, newest first. Use it for \"that page I was on yesterday\". Private windows have no history.", {"query": {"type": "string"}, "limit": {"type": "integer"}}),
    ("group_tabs", "Put tabs in a new named tab group, for example the tabs opened for one research task. tabs is a list of tab ids or 1-based indexes from list_tabs.", {"tabs": {"type": "array", "items": {"type": "string"}}, "title": {"type": "string"}}),
    ("new_tab", "Open a tab and work in it: tools without index/tab act on the tab you work in. Pass url to load it, or omit url for the start page. Use separate tabs to compare several pages; the person's own tab stays as it was. It shows on screen only if the person is watching your tab; they may be reading another tab, so never switch them back. Research tabs you open close by themselves when you finish. When the person asked to go to or open a page, finish in that tab and it stays.", {"url": {"type": "string"}}),
    ("select_tab", "Work in a tab by 1-based index or id prefix. It shows on screen only if the person is watching your tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("close_tab", "Close a tab by index or id. Defaults to the tab you work in.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("navigate", "Load an http(s) URL in a tab (the tab you work in if index/tab omitted).", {"url": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("back", "Go back in a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("forward", "Go forward in a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("reload", "Reload a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("stop", "Stop loading a tab.", {"index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("read_page", "Read a tab as an accessibility tree: one line per element, indented by structure, like - button \"Add to cart\" [ref_12]. Lines show role, name in quotes, a [ref_N] on every control, states (checked, expanded, disabled, focused, value=...) and where links go (-> /path). On-screen parts come first; … marks skipped parts. Act with click, type_text, select_option, press_key, or scroll by ref. Refs stay the same while the page stays loaded. filter interactive lists only controls and headings. ref reads just that part. max_chars caps the size (default 12000). The assistant column is not a page; target grok returns an error.", {"filter": {"type": "string", "enum": ["all", "interactive"]}, "ref": {"type": "string"}, "max_chars": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("get_page_text", "The page's readable text as Markdown (headings, lists, tables), without controls or refs. Use it to read an article or long page; use read_page to act. Reads the main content unless all is true. links true adds link addresses. ref limits it to one part. max_chars caps the size (default 12000).", {"all": {"type": "boolean"}, "links": {"type": "boolean"}, "ref": {"type": "string"}, "max_chars": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("find", "Search the whole page (not just what read_page fit) for lines that mention some words, with refs and the few lines after each match, such as a product's price. Cheaper than reading a long page. query is the words to look for.", {"query": {"type": "string"}, "max_chars": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("scroll", "Scroll the feed by setting scrollTop on the scrollable column. Does not send PageDown. direction down and amount page moves one viewport. amount into_view with ref centers that control and does not activate it. to top or bottom jumps. Returns before, after, atTop, atBottom, and scroller.", {"direction": {"type": "string", "enum": ["down", "up", "left", "right"]}, "amount": {"type": "string", "enum": ["page", "half", "into_view", "pixels"]}, "pixels": {"type": "number"}, "ref": {"type": "string"}, "to": {"type": "string", "enum": ["top", "bottom"]}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("click", "Click a control by its ref from read_page, such as ref_12. selector or visible text are fallbacks only. mode activate is the default. mode focus does not activate the control. mode scroll_into_view centers it and does not open it. clicks 2 double-clicks and 3 triple-clicks (selects a paragraph); button right right-clicks (the page's own menu, if it has one); modifiers such as cmd or shift+cmd hold keys during the click; coordinate [x, y] clicks a point in the last screenshot's pixels instead of a ref (for canvas, maps, unlabeled spots). Those use real mouse events, as a person's would. Don't click file fields; use upload_file. After a click that changes the page, read_page again. target grok returns an error: the assistant column is not a web page.", {"ref": {"type": "string"}, "selector": {"type": "string"}, "text": {"type": "string"}, "mode": {"type": "string", "enum": ["activate", "focus", "scroll_into_view"]}, "clicks": {"type": "integer", "minimum": 1, "maximum": 3}, "button": {"type": "string", "enum": ["left", "right"]}, "modifiers": {"type": "string", "description": "Keys held during the click, joined with +: cmd, ctrl, alt, shift."}, "coordinate": {"type": "array", "items": {"type": "number"}, "description": "[x, y] in the last screenshot's pixels."}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("type_text", "Type into a textbox, searchbox, or combobox by its ref from read_page. Replaces what is there unless clear is false. submit true presses Enter and submits the form. Password, card, and one-time-code fields are refused. target grok returns an error: the assistant column is not a web page.", {"ref": {"type": "string"}, "text": {"type": "string"}, "submit": {"type": "boolean"}, "clear": {"type": "boolean"}, "selector": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("select_option", "Choose an option in a dropdown (combobox or listbox) by its ref from read_page. value is the option's text as shown in options=[...], or its start.", {"ref": {"type": "string"}, "value": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("batch", "Do several page actions in order in one call, then get the page's new tree back (so you don't need read_page after). Stops at the first action that fails. Use it when you already know the next steps, such as filling a form: [{\"action\": \"type\", \"ref\": \"ref_4\", \"text\": \"Ada\"}, {\"action\": \"select\", \"ref\": \"ref_7\", \"value\": \"Texas\"}, {\"action\": \"click\", \"ref\": \"ref_9\"}]. Actions: click (ref), double_click (ref), right_click (ref), hover (ref), drag (from_ref, to_ref), type (ref, text, submit), select (ref, value), press (key, ref), scroll (direction or to), wait (text). At most 10. The person approves the whole list at once.", {"actions": {"type": "array", "items": {"type": "object", "properties": {"action": {"type": "string", "enum": ["click", "double_click", "right_click", "hover", "drag", "type", "select", "press", "scroll", "wait"]}, "ref": {"type": "string"}, "from_ref": {"type": "string"}, "to_ref": {"type": "string"}, "text": {"type": "string"}, "value": {"type": "string"}, "key": {"type": "string"}, "submit": {"type": "boolean"}, "direction": {"type": "string", "enum": ["down", "up"]}, "to": {"type": "string", "enum": ["top", "bottom"]}}, "required": ["action"]}}, "max_chars": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("press_key", "Press a key as a person would, into the focused field (or ref, focused first): Enter, Tab, Escape, Backspace, Delete, arrows, Home, End, PageUp, PageDown, a single character, or a combo like cmd+a, shift+Tab, cmd+z, cmd+shift+z. Real key presses edit text and move the caret. Other cmd combos reach only the page (browser shortcuts never run) and clipboard keys (cmd+c, cmd+x, cmd+v) are refused: use type_text to enter text. target page blurs text fields first, then sends the key, and scrolls for PageDown, PageUp, Space, Home, End, and arrows. repeat is 1 to 20. target grok returns an error.", {"key": {"type": "string"}, "ref": {"type": "string"}, "target": {"type": "string", "enum": ["page", "focused", "ref", "grok"]}, "repeat": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("hover", "Move the pointer onto a control (ref) or a point (coordinate [x, y] in the last screenshot's pixels) without clicking, with real mouse events: hover menus open, tooltips and previews show. Then read_page or screenshot to see what appeared. dwell_ms waits that long after (default 400).", {"ref": {"type": "string"}, "coordinate": {"type": "array", "items": {"type": "number"}}, "dwell_ms": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("drag", "Drag with the mouse, as a person would: a slider handle, a card to another list, an item to reorder, a map or canvas. From from_ref or start_coordinate, to to_ref or coordinate (screenshot pixels), or by dx/dy pixels from the start (for a slider). HTML drag-and-drop (draggable items, links, images) is sent as the page's drag events.", {"from_ref": {"type": "string"}, "to_ref": {"type": "string"}, "start_coordinate": {"type": "array", "items": {"type": "number"}}, "coordinate": {"type": "array", "items": {"type": "number"}}, "dx": {"type": "number"}, "dy": {"type": "number"}, "steps": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("upload_file", "Upload into a file field or upload button (ref from read_page). Groyp Surfer shows the person a Mac file panel naming the site; they pick the file or cancel. You can't choose files yourself. reason, in a few words, says what file is needed (\"your resume as a PDF\"). Returns the file names put in the field. Up to 25 MB.", {"ref": {"type": "string"}, "reason": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("handle_dialog", "Answer a page pop-up (alert, confirm, prompt, or \"Leave this page?\") that a tool result reported. The page is paused until it is answered and other page tools wait. accept true is OK (or Leave), false is Cancel (or Stay). text answers a prompt. Ask the person first if OK would buy, delete, send, or throw away their work.", {"accept": {"type": "boolean"}, "text": {"type": "string"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("watch_tab", "Watch a tab and notify the person when something happens on it, such as \"tell me when Nick goes live\" or \"when the price drops below $50\". Open the page first (navigate or new_tab), then call this once: Groyp Surfer shows the person a card with a Start watching button, and once they press it it reloads the tab on a timer, compares the text, and asks a model only when the page changed. condition is what must be true, in plain words with the names from the page (\"Nick is live streaming on kick.com/nick\"). title is the notification, under 6 words (\"Nick is live\"). every_minutes defaults to the person's setting (usually 1); use what they asked for. open_tab true also switches to the tab when it happens. The watched tab stays open.", {"condition": {"type": "string"}, "title": {"type": "string"}, "every_minutes": {"type": "number"}, "open_tab": {"type": "boolean"}, "index": {"type": "integer"}, "tab": {"type": "string"}}),
    ("list_watches", "The tab watches in this browser: id, condition, site, how often, state, and the latest check.", {}),
    ("stop_watch", "Stop a tab watch by its id from list_watches, or all true to stop every watch.", {"id": {"type": "string"}, "all": {"type": "boolean"}}),
    ("downloads", "This window's recent downloads, newest first: file name, site, and state (waiting for the person to choose where to save, downloading with percent, done, failed). Clicking a download link starts one; the person always chooses where to save it.", {"limit": {"type": "integer"}}),
    ("wait", "Wait until the page is ready, its text contains a string, a ref from read_page is connected, or the URL contains a string. timeoutMs defaults to 10000 and is capped at 20000. seconds (up to 10) just pauses, for animations.", {"for": {"type": "string", "enum": ["ready", "text", "ref", "url", "time"]}, "seconds": {"type": "number"}, "text": {"type": "string"}, "ref": {"type": "string"}, "url": {"type": "string"}, "timeoutMs": {"type": "integer"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
    ("screenshot", "PNG screenshot of what is on screen in a tab. Use it when read_page is not enough: unlabeled icons (marked no label), images, charts, canvas, or layout. marks true draws each control's box with its ref number (12 means ref_12), so you can click what you see. Returns width and height; click, hover and drag take coordinates in this image's pixels. target grok returns an error: the assistant column is not a web page.", {"marks": {"type": "boolean"}, "index": {"type": "integer"}, "tab": {"type": "string"}, "target": {"type": "string", "enum": ["page", "grok"]}}),
]


# Tools the column answers itself (Computer mode).
PANEL_TOOLS = [
    ("create_file", "Computer mode only. Create a new text file on the person's Mac. Groyp Surfer shows them a save panel with a preview; they choose the folder and name, or cancel. Returns path when saved. Executable types (.command, .sh, .app, .pkg, ...) and files over 1 MB are refused.", {"name": {"type": "string", "description": "File name with extension, such as notes.md. No folders."}, "content": {"type": "string", "description": "The file's full text."}}),
    ("run_command", "Computer mode only. Run one zsh command in the person's login shell on their Mac. Groyp Surfer shows them the exact command in the chat and waits for Run or Skip. No input (stdin is empty), so use non-interactive flags such as -y. Stops after 10 minutes. Returns exit_code, output (the last 30,000 characters), and seconds.", {"command": {"type": "string", "description": "The command line, exactly as it should run."}, "cwd": {"type": "string", "description": "Folder to run in: an absolute path or one starting with ~. Defaults to ~."}, "description": {"type": "string", "description": "One short plain sentence for the person on what this does and why, such as: Counts the PDFs in Downloads. Shown above the command."}}),
]


def column_tools(tools):
    """The browser tools without the column as a target. Inside the column there is nothing to
    target but tabs, so no model needs to hear about it. press_key keeps its own target
    (focused, page, ref) minus grok."""
    out = []
    for name, description, props in tools:
        text = re.sub(r"\s*(The assistant column is not a page; target grok returns an error\.|"
                      r"target grok returns an error(: the assistant column is not a web page)?\.)", "", description)
        kept = {}
        for key, value in props.items():
            if key == "target" and name != "press_key":
                continue
            if key == "target":
                value = dict(value, enum=[v for v in value.get("enum", []) if v != "grok"])
            kept[key] = value
        out.append((name, text.strip(), kept))
    return out


def served_tools():
    return column_tools(BROWSER_TOOLS) + PANEL_TOOLS


def tool_schema(name, description, props):
    return {
        "name": name,
        "description": description,
        "inputSchema": {"type": "object", "properties": props, "additionalProperties": False},
    }


def result_text(payload):
    """Page views go out as their plain text, so newlines stay newlines instead of JSON escapes."""
    if isinstance(payload, dict) and isinstance(payload.get("view"), str):
        return payload["view"]
    return json.dumps(payload, ensure_ascii=False)


def result_content(payload):
    content = []
    image = payload.pop("image_png_base64", None) if isinstance(payload, dict) else None
    content.append({"type": "text", "text": result_text(payload)})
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
        return {"jsonrpc": "2.0", "id": mid, "result": {"tools": [tool_schema(*t) for t in served_tools()]}}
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
        except json.JSONDecodeError as exc:
            print(f"assistant MCP server: unreadable request: {exc}", file=sys.stderr, flush=True)
            continue
        if not isinstance(msg, dict):
            continue
        reply = handle(msg)
        if reply is not None:
            sys.stdout.write(json.dumps(reply) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
