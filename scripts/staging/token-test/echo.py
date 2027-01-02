"""Stands in for a program behind a gateway: answers every request with the tokens it got, decoded and without their signature."""
import base64
import http.server
import json
import sys


def claims(value):
    try:
        part = value.removeprefix("Bearer ").split(".")[1]
        return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    except (IndexError, ValueError):
        return None


class Echo(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def answer(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.dumps({"path": self.path, "tokens": {name.lower(): claims(value) for name, value in self.headers.items() if claims(value)}}).encode()
        self.send_response(200)
        for name, value in (("Content-Type", "application/json"), ("Content-Length", str(len(body))), ("X-Echo", "1")):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    do_GET = do_POST = do_DELETE = answer


http.server.ThreadingHTTPServer(("", int(sys.argv[1])), Echo).serve_forever()
