"""Exercise the Swift HTTP transport with a disposable local receiver."""
import http.server
import subprocess
import sys
import threading


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, status, body=b"", **headers):
        self.send_response(status)
        for key, value in headers.items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass  # The client can cancel an oversized response.

    def do_GET(self):
        if self.path == "/artifact":
            if self.headers.get("Authorization") is not None:
                self.server.leaked = True
                self.send(403)
            else:
                self.send(200, b"PK\x03\x04")
        elif self.headers.get("Authorization") != "Bearer ghp_synthetic_fixture":
            self.send(401)
        elif self.path == "/authorized":
            self.send(200, b"ok")
        elif self.path == "/redirect":
            self.send(302, Location=f"http://127.0.0.1:{self.server.server_port}/artifact")
        elif self.path == "/oversize":
            self.send(200, b"x" * 4096)
        else:
            self.send(401, b"ghp_synthetic_fixture")

    def do_POST(self):
        authorized = self.headers.get("Authorization") == "Bearer ghp_synthetic_fixture"
        self.send(204 if self.path == "/dispatch" and authorized else 401)


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    server.leaked = False
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        subprocess.run([sys.argv[1], f"http://127.0.0.1:{server.server_port}"], check=True, timeout=30)
        assert not server.leaked
    finally:
        server.shutdown()
        thread.join()
