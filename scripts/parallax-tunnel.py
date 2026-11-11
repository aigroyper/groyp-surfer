#!/usr/bin/env python3
"""Public MCP SSE endpoint for the Grok panel's Custom Connector.

Serves the same tools as parallax-mcp.py on 127.0.0.1, then opens a
Cloudflare tunnel and writes the https URL next to agent.json.
The URL includes the bearer token. Grok's servers cannot see localhost.

A named tunnel is used when ~/Library/Application Support/Parallax/cloudflared/config.yml
contains `tunnel`, `credentials-file`, and `hostname`. That hostname stays put.
Otherwise a quick tunnel is used and the address changes every start.
"""

import json
import os
import queue
import subprocess
import sys
import threading
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import parallax_lifecycle as lifecycle

os.environ["PARALLAX_VIA"] = "tunnel"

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
        # Streamable HTTP has no standalone event stream. A GET here is how the
        # old client opened one, and Cloudflare was canceling that stream
        # before any reply could be written.
        if path == "/mcp":
            self.send_response(405)
            self.send_header("Allow", "POST, OPTIONS")
            self._cors()
            self.end_headers()
            return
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
        if path not in ("/mcp", "/message", "/sse"):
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
        encoded = json.dumps(reply, separators=(",", ":")).encode() if reply is not None else b""
        with LOCK:
            inbox = SESSIONS.get(session)
        if encoded and inbox is not None:
            inbox.put(encoded.decode())
        # The reply is the POST body. Grok reads that. The old event stream
        # never delivered it through the tunnel.
        if reply is None:
            self.send_response(202)
            self.send_header("Content-Length", "0")
            self._cors()
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(encoded)))
        self._cors()
        self.end_headers()
        self.wfile.write(encoded)


NAMED_CONFIG = Path.home() / "Library/Application Support/Parallax/cloudflared/config.yml"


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


def parse_named_config(text):
    """Pull tunnel id, credentials path, and hostname out of a cloudflared config."""
    tunnel = creds = hostname = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("-"):
            line = line.lstrip("-").strip()
        key, sep, value = line.partition(":")
        if not sep:
            continue
        value = value.strip().strip("'\"")
        if key == "tunnel" and tunnel is None:
            tunnel = value
        elif key == "credentials-file" and creds is None:
            creds = value
        elif key == "hostname" and hostname is None:
            hostname = value
    if not tunnel or not hostname:
        return None
    return tunnel, creds, hostname


def publish(public, stable):
    info = mcp.status() or {}
    url = f"{public}/mcp?token={urllib.parse.quote(info.get('token', ''))}"
    TUNNEL_FILE.parent.mkdir(parents=True, exist_ok=True)
    TUNNEL_FILE.write_text(json.dumps({"url": url, "stable": stable}, indent=2))
    TUNNEL_FILE.chmod(0o600)
    print(url, flush=True)


def watch_log(proc, ready):
    log = Path(__file__).resolve().parents[1] / "build" / "tunnel.log"
    for line in proc.stdout:
        try:
            with log.open("a") as fh:
                fh.write(line)
        except OSError:
            pass
        lowered = line.lower()
        if ready["url"] is None and "trycloudflare.com" in line:
            for part in line.split():
                if part.startswith("https://") and "trycloudflare.com" in part:
                    ready["url"] = part.strip().rstrip("/")
        if "registered tunnel connection" in lowered or "connection registered" in lowered:
            ready["registered"] = True


# The cloudflared process the lifetime watcher kills when Parallax quits.
_child = {"proc": None}
_PIDFILE = Path(__file__).resolve().parents[1] / "build" / "tunnel.pid"


def start_process(binary, args):
    proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    _child["proc"] = proc
    ready = {"url": None, "registered": False}
    threading.Thread(target=watch_log, args=(proc, ready), daemon=True).start()
    return proc, ready


def open_named(binary, port):
    parsed = parse_named_config(NAMED_CONFIG.read_text()) if NAMED_CONFIG.is_file() else None
    if not parsed:
        return None
    tunnel, creds, hostname = parsed
    if creds and not Path(creds).is_absolute():
        creds = str((NAMED_CONFIG.parent / creds).resolve())
    generated = Path(__file__).resolve().parents[1] / "build" / "cloudflared.yml"
    generated.parent.mkdir(parents=True, exist_ok=True)
    lines = [f"tunnel: {tunnel}"]
    if creds:
        lines.append(f"credentials-file: {creds}")
    lines += [
        "ingress:",
        f"  - hostname: {hostname}",
        f"    service: http://127.0.0.1:{port}",
        "  - service: http_status:404",
        "",
    ]
    generated.write_text("\n".join(lines))
    proc, ready = start_process(binary, [binary, "tunnel", "--config", str(generated), "--no-autoupdate", "run"])
    for _ in range(80):
        if ready["registered"]:
            publish(f"https://{hostname}", stable=True)
            return proc
        if proc.poll() is not None:
            break
        threading.Event().wait(0.25)
    proc.terminate()
    return None


def open_quick(binary, port):
    proc, ready = start_process(
        binary,
        [binary, "tunnel", "--url", f"http://127.0.0.1:{port}", "--no-autoupdate", "--protocol", "http2"],
    )
    for _ in range(40):
        if ready["url"]:
            publish(ready["url"], stable=False)
            return proc
        if proc.poll() is not None:
            break
        threading.Event().wait(0.25)
    raise SystemExit("cloudflared did not return a URL")


def open_tunnel(port):
    binary = find_cloudflared()
    if not binary:
        raise SystemExit("cloudflared is not installed")
    named = open_named(binary, port)
    if named is not None:
        return named
    return open_quick(binary, port)


def _stop_children():
    proc = _child.get("proc")
    if proc is not None and proc.poll() is None:
        lifecycle.terminate_tree(proc.pid)
    lifecycle.clear_pidfile(_PIDFILE)


def main():
    lifecycle.install(_stop_children)
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    proc = open_tunnel(port)
    proc.wait()


if __name__ == "__main__":
    main()
