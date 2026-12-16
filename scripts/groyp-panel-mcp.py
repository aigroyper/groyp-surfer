#!/usr/bin/env python3
"""MCP entry for the assistant column only.

Tool calls go to the panel bridge on 127.0.0.1. The bridge asks Groyp Surfer to
run the tool and returns that result. This process does not call AgentServer
and does not open a public port. The terminal server (groyp-mcp.py) is separate.
"""

import importlib.util
import json
import re
import os
import pwd
import socket
import sys
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent
# The account's home, not $HOME: the bridge gives Grok an empty HOME of its own,
# and this process inherits it.
USER_HOME = Path(pwd.getpwuid(os.getuid()).pw_dir)
PANEL_FILES = [
    USER_HOME / "Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax/panel.json",
    USER_HOME / "Library/Application Support/Parallax/panel.json",
]


def load_mcp():
    path = ROOT / "groyp-mcp.py"
    spec = importlib.util.spec_from_file_location("groyp_mcp", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def panel_status():
    override = os.environ.get("GROYP_PANEL_FILE")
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
        sock.settimeout(780 if name in ("run_command", "read_page", "get_page_text", "find", "batch", "upload_file") else 120)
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


# Column-only tools. The terminal server (groyp-mcp.py) never lists these.
PANEL_TOOLS = [
    ("create_file", "Computer mode only. Create a new text file on the person's Mac. Groyp Surfer shows them a save panel with a preview; they choose the folder and name, or cancel. Returns path when saved. Executable types (.command, .sh, .app, .pkg, ...) and files over 1 MB are refused.", {"name": {"type": "string", "description": "File name with extension, such as notes.md. No folders."}, "content": {"type": "string", "description": "The file's full text."}}),
    ("run_command", "Computer mode only. Run one zsh command in the person's login shell on their Mac. Groyp Surfer shows them the exact command in the chat and waits for Run or Skip. No input (stdin is empty), so use non-interactive flags such as -y. Stops after 10 minutes. Returns exit_code, output (the last 30,000 characters), and seconds.", {"command": {"type": "string", "description": "The command line, exactly as it should run."}, "cwd": {"type": "string", "description": "Folder to run in: an absolute path or one starting with ~. Defaults to ~."}, "description": {"type": "string", "description": "One short plain sentence for the person on what this does and why, such as: Counts the PDFs in Downloads. Shown above the command."}}),
]


def column_tools(tools):
    """The terminal server's tools without the column as a target. Inside the column there is
    nothing to target but tabs, so no model needs to hear about it. press_key keeps its own
    target (focused, page, ref) minus grok."""
    out = []
    for name, description, props in tools:
        # Tools about the column itself (open it, draft in it, read it) are for terminal clients.
        if name in ("grok_panel", "ask_grok", "read_grok", "status"):
            continue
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


def main():
    mcp = load_mcp()
    mcp.call = call
    mcp.TOOLS = column_tools(mcp.TOOLS) + PANEL_TOOLS
    mcp.main()


if __name__ == "__main__":
    main()
