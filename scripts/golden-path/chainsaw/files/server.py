"""The programs of the test: server.py keys | shop | notes. Only the standard library."""
import http.server
import json
import os
import ssl
import sys

ROLE = sys.argv[1]
TOOLS = ["list_notes", "add_note", "delete_notes"]


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def answer(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/healthz":
            self.answer(200, "ok")
        elif ROLE == "keys" and self.path in ("/openid/v1/jwks", "/realms/platform/protocol/openid-connect/certs"):
            with open("/keys/jwks.json", encoding="utf-8") as file:
                self.answer(200, json.load(file))
        elif ROLE == "shop" and self.path == "/whoami":
            self.answer(200, {name.lower(): value for name, value in self.headers.items()})
        else:
            self.answer(405 if ROLE == "notes" else 404, "no")

    def do_POST(self):
        asked = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        method, params = asked.get("method", ""), asked.get("params", {})
        if "id" not in asked:  # a notification
            self.send_response(202)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if method == "initialize":
            result = {"protocolVersion": params.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}}, "serverInfo": {"name": "notes", "version": "1"}}
        elif method == "tools/list":
            result = {"tools": [{"name": name, "description": name, "inputSchema": {"type": "object"}} for name in TOOLS]}
        else:
            result = {"content": [{"type": "text", "text": f"{params.get('name')} for {self.headers.get('x-caller-sub')}"}]}
        self.answer(200, {"jsonrpc": "2.0", "id": asked["id"], "result": result})


server = http.server.ThreadingHTTPServer(("", int(os.environ.get("PORT", "8080"))), Handler)
if os.path.exists("/tls/tls.crt"):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("/tls/tls.crt", "/tls/tls.key")
    server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
