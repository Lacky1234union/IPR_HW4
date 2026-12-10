import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import Request, urlopen

from metadata import iam_token


class Handler(BaseHTTPRequestHandler):
    def respond(self, status, body, content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/health":
            self.respond(200, b"ok\n", "text/plain")
        elif path == "/":
            self.respond(200, f"Hello from {socket.gethostname()}\n".encode(), "text/plain")
        elif path.startswith("/tasks/"):
            self.invoke({"task_id": path.removeprefix("/tasks/")})
        else:
            self.respond(404, b'{"error":"unknown path"}')

    def do_POST(self):
        if urlsplit(self.path).path != "/tasks":
            self.respond(404, b'{"error":"unknown path"}')
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 32768:
                raise ValueError()
            task = json.loads(self.rfile.read(length))
        except (ValueError, UnicodeError):
            self.respond(400, b'{"error":"invalid JSON body"}')
            return
        self.invoke({"task": task})

    def invoke(self, payload):
        try:
            request = Request(
                f"https://functions.yandexcloud.net/{os.environ['FUNCTION_ID']}",
                data=json.dumps(payload).encode(),
                headers={"Content-Type": "application/json", "Authorization": f"Bearer {iam_token()}"},
            )
            with urlopen(request, timeout=22) as reply:
                status, body = reply.status, reply.read()
        except HTTPError as error:
            if error.code not in {400, 404, 503}:
                self.respond(502, b'{"error":"function invocation failed"}')
                return
            with error:
                status, body = error.code, error.read()
        except (URLError, TimeoutError, ValueError, KeyError) as error:
            self.log_error("upstream failure: %s", type(error).__name__)
            self.respond(503, b'{"error":"upstream unavailable"}')
            return
        self.respond(status, body)


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
