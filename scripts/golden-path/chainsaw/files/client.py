"""What a caller gets. Each prints one line, for a comparison.
  client.py get <host> <path> <token>|- [<header>=<value>]   through the platform's gateway: "<status> <x-caller-sub> <x-caller-name> <has the program got the token?>"
  client.py mcp <server> <token>|- <tool>     through agentgateway: "<status>", or "<tools that it sees>: <answer of the tool>"
  client.py open <host> <port>                "open" or "closed"
"""
import http.client
import json
import socket
import ssl
import sys


def bearer(name):
    return {} if name == "-" else {"Authorization": f"Bearer {open(f'/tokens/{name}', encoding='utf-8').read()}"}


def get(host, path, token, *more):
    context = ssl.create_default_context(cafile="/ca/ca.crt")
    connection = http.client.HTTPSConnection(host, 443, timeout=10, context=context)
    # By the name that is in the certificate, at the address of the gateway.
    plain = socket.create_connection(("platform-gateway.kgateway-system.svc", 443), timeout=10)
    connection.sock = context.wrap_socket(plain, server_hostname=host)
    connection.request("GET", path, headers={**bearer(token), **dict(item.split("=", 1) for item in more)})
    answer = connection.getresponse()
    body = answer.read()
    if answer.status != 200:
        return str(answer.status)
    seen = json.loads(body)
    return f"200 {seen.get('x-caller-sub')} {seen.get('x-caller-name')} {'authorization' in seen}"


def mcp(server, token, tool):
    session = {}

    def ask(method, params, number):
        connection = http.client.HTTPConnection("agentgateway.agentgateway.svc.cluster.local", 8080, timeout=10)
        message = {"jsonrpc": "2.0", "method": method, "params": params, **({} if number is None else {"id": number})}
        connection.request("POST", f"/mcp/actors/{server}", json.dumps(message), {"Content-Type": "application/json", "Accept": "application/json, text/event-stream", "x-caller-sub": "forged",
                                                                                 **bearer(token), **session})
        answer = connection.getresponse()
        text = answer.read().decode()
        if answer.getheader("mcp-session-id"):
            session["mcp-session-id"] = answer.getheader("mcp-session-id")
        found = [line[5:] for line in text.splitlines() if line.startswith("data:") and line[5:].strip()] or [text]
        return answer.status, found[-1]

    status, _ = ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "1"}}, 1)
    if status != 200:
        return str(status)
    ask("notifications/initialized", {}, None)
    tools = ",".join(sorted(item["name"] for item in json.loads(ask("tools/list", {}, 2)[1])["result"]["tools"]))
    status, text = ask("tools/call", {"name": tool, "arguments": {}}, 3)
    try:
        said = json.loads(text)
        said = "refused" if "error" in said else said["result"]["content"][0]["text"]
    except ValueError:
        said = f"refused ({status})"
    return f"{tools}: {said}"


def port(host, number):
    try:
        socket.create_connection((host, int(number)), timeout=4).close()
        return "open"
    except OSError:
        return "closed"


print({"get": get, "mcp": mcp, "open": port}[sys.argv[1]](*sys.argv[2:]))
