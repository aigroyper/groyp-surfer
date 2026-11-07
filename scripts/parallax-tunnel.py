#!/usr/bin/env python3
"""Public MCP SSE endpoint for the Grok panel's Custom Connector.

Serves the same tools as parallax-mcp.py on 127.0.0.1, then opens a
Cloudflare quick tunnel and writes the https URL next to agent.json.
The URL includes the bearer token. Grok's servers cannot see localhost.
"""

import json
import queue
import subprocess
import sys
import threading
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import importlib.util

_spec = importlib.util.spec_from_file_location(
    "parallax_mcp", Path(__file__).resolve().parent / "parallax-mcp.py"
)
mcp = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mcp)

CONTAINER = Path.home() / "Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax"
TUNNEL_FILE = CONTAINER / "tunnel.json"
SESSIONS = {}
LOCK = threading.Lock()


def token():
    info = mcp.status()
    return (info or {}).get("token") or ""


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        return

    def _authorized(self):
        query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        given = (query.get("token") or [""])[0]
        expected = token()
        return bool(expected) and given == expected

    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.end_headers()

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path != "/sse":
            self.send_error(404)
            return
        if not self._authorized():
            self.send_error(401)
            return
        session = uuid.uuid4().hex
        inbox = queue.Queue()
        with LOCK:
            SESSIONS[session] = inbox
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache, no-transform")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Connection", "keep-alive")
        self._cors()
        self.end_headers()
        endpoint = f"/message?sessionId={session}&token={urllib.parse.quote(token())}"

        def chunk(payload: bytes):
            self.wfile.write(f"{len(payload):X}\r\n".encode() + payload + b"\r\n")
            self.wfile.flush()

        try:
            chunk(b": " + (b"x" * 2048) + b"\n\n")
            chunk(f"event: endpoint\ndata: {endpoint}\n\n".encode())
            while True:
                item = inbox.get()
                if item is None:
                    break
                chunk(f"event: message\ndata: {item}\n\n".encode())
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            with LOCK:
                SESSIONS.pop(session, None)

    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path
        if path != "/message":
            self.send_error(404)
            return
        if not self._authorized():
            self.send_error(401)
            return
        query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        session = (query.get("sessionId") or [""])[0]
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            msg = json.loads(raw.decode() or "{}")
        except json.JSONDecodeError:
            self.send_error(400)
            return
        reply = mcp.handle(msg)
        with LOCK:
            inbox = SESSIONS.get(session)
        if reply is not None and inbox is not None:
            inbox.put(json.dumps(reply, separators=(",", ":")))
        body = b""
        self.send_response(202)
        self.send_header("Content-Length", "0")
        self._cors()
        self.end_headers()
        self.wfile.write(body)


def find_cloudflared():
    candidates = [
        Path("/opt/homebrew/bin/cloudflared"),
        Path("/usr/local/bin/cloudflared"),
        Path.home() / "Library/Application Support/Parallax/cloudflared",
    ]
    for path in candidates:
        if path.is_file():
            return str(path)
    return None


def open_tunnel(port):
    binary = find_cloudflared()
    if not binary:
        raise SystemExit("cloudflared is not installed")
    proc = subprocess.Popen(
        [binary, "tunnel", "--url", f"http://127.0.0.1:{port}", "--no-autoupdate", "--protocol", "http2"],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    public = None
    def watch():
        nonlocal public
        log = Path(__file__).resolve().parents[1] / "build" / "tunnel.log"
        for line in proc.stdout:
            try:
                with log.open("a") as fh:
                    fh.write(line)
            except OSError:
                pass
            if public is None and "trycloudflare.com" in line:
                for part in line.split():
                    if part.startswith("https://") and "trycloudflare.com" in part:
                        public = part.strip().rstrip("/")
    threading.Thread(target=watch, daemon=True).start()
    for _ in range(40):
        if public:
            break
        threading.Event().wait(0.25)
    if not public:
        raise SystemExit("cloudflared did not return a URL")
    info = mcp.status() or {}
    url = f"{public}/sse?token={urllib.parse.quote(info.get('token', ''))}"
    TUNNEL_FILE.parent.mkdir(parents=True, exist_ok=True)
    TUNNEL_FILE.write_text(json.dumps({"url": url}))
    TUNNEL_FILE.chmod(0o600)
    print(url, flush=True)
    return proc


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    proc = open_tunnel(port)
    proc.wait()


if __name__ == "__main__":
    main()
