"""Run test.sh over authenticated smart HTTPS using the OpenSSL-backed host driver."""
import base64
import http.server
import os
from pathlib import Path
import secrets
import ssl
import subprocess
import sys
import tempfile
import threading
from urllib.parse import urlsplit


class SmartHTTP(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass  # Keep credential challenges and request URLs out of logs.

    def do_GET(self):
        if self.headers.get("Authorization") != self.server.authorization:
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="git"')
            self.end_headers()
            return

        body = bytearray(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        if self.headers.get("Transfer-Encoding") == "chunked":
            while True:
                length = int(self.rfile.readline().split(b";")[0].strip(), 16)
                if not length:
                    break
                body.extend(self.rfile.read(length))
                self.rfile.readline()
        url = urlsplit(self.path)
        env = dict(os.environ, GIT_PROJECT_ROOT=self.server.project_root, GIT_HTTP_EXPORT_ALL="1",
                   PATH_INFO=url.path, QUERY_STRING=url.query, REQUEST_METHOD=self.command,
                   CONTENT_TYPE=self.headers.get("Content-Type", ""), CONTENT_LENGTH=str(len(body)),
                   REMOTE_USER="tester")
        result = subprocess.run(["git", "http-backend"], input=body, capture_output=True, env=env, check=True)
        headers, response = result.stdout.split(b"\r\n\r\n", 1)
        fields = dict(line.split(": ", 1) for line in headers.decode().splitlines())
        self.send_response(int(fields.pop("Status", "200 OK").split()[0]))
        for key, value in fields.items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        self.wfile.write(response)

    do_POST = do_GET


def test(root, driver):
    token = secrets.token_hex(16)
    cert, key = root / "cert.pem", root / "key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-keyout", key, "-out", cert, "-subj", "/CN=localhost", "-addext",
                    "subjectAltName=DNS:localhost"], check=True, stderr=subprocess.DEVNULL)
    subprocess.run(["git", "init", "--bare", "-q", "--initial-branch=main", root / "origin.git"], check=True)
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), SmartHTTP) as server:
        server.authorization = "Basic " + base64.b64encode(("tester:" + token).encode()).decode()
        server.project_root = str(root)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(cert, key)
        server.socket = ctx.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            remote = f"https://localhost:{server.server_port}/origin.git"
            env = dict(os.environ, TEST_PASSWORD=token, TEST_REMOTE=remote, SSL_CERT_FILE=str(cert))
            subprocess.run([Path(__file__).with_name("test.sh").resolve(), driver], env=env, check=True)
            for label, overrides in [("invalid credential", {"TEST_PASSWORD": "incorrect"}),
                                     ("untrusted certificate", {"SSL_CERT_FILE": "/dev/null"})]:
                result = subprocess.run([driver, root / label, "clone", remote],
                                        env=env | overrides, capture_output=True)
                if result.returncode == 0 or token.encode() in result.stderr + result.stdout:
                    raise AssertionError(label)
                print(label, "refused")
        finally:
            server.shutdown()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(Path(directory), Path(sys.argv[1]).resolve())
