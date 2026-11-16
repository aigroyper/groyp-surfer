#!/usr/bin/env python3
"""MCP entry for the assistant column only.

Tool calls go to the panel bridge on 127.0.0.1. The bridge asks Parallax to
run the tool and returns that result. This process does not call AgentServer
and does not open a public port. The terminal server named parallax is unchanged.
"""

import importlib.util
import json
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
    path = ROOT / "parallax-mcp.py"
    spec = importlib.util.spec_from_file_location("parallax_mcp", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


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
    }
    try:
        sock = socket.create_connection(("127.0.0.1", int(info["port"])), timeout=5)
        sock.settimeout(120)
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


def main():
    mcp = load_mcp()
    mcp.call = call
    mcp.main()


if __name__ == "__main__":
    main()
