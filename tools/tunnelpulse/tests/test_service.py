"""Integration smoke: exercise bounded native HTTP readiness against ephemeral local fixtures."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import subprocess
import sys
import threading

binary = sys.argv[1]


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/ready")
            self.end_headers()
            return
        body = {
            "/ready": "Studio · Pausio".encode(),
            "/wrong": b"unrelated service",
            "/large": b"x" * 70_000 + b"Studio",
        }.get(self.path, b"")
        self.send_response(200 if body else 503)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass  # client intentionally stops reading at the marker or bound


with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
    base = f"http://127.0.0.1:{server.server_port}"
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        for path, marker, expected in [
            ("/ready", "Studio · Pausio", "ready"),
            ("/wrong", "Studio", "unexpected"),
            ("/redirect", "Studio", "unexpected"),
            ("/large", "Studio", "unexpected"),
            ("/error", "Studio", "unexpected"),
        ]:
            subprocess.run([binary, "--service-probe", base + path, marker, expected], check=True, timeout=9)
    finally:
        server.shutdown()
        thread.join(timeout=3)
# The fixture has stopped listening; lack of a listener alone permits launch.
subprocess.run([binary, "--service-probe", base + "/ready", "Studio", "unavailable"], check=True, timeout=9)
print("Local HTTP readiness: identity, redirect refusal, size cap, error and connection refusal passed.")
