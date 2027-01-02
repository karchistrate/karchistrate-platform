"""What a pod of a dummy tenant can do with its data grants (docs/adr/0017), for tenancy-test.sh. Only the standard library.

  data.py use <own prefix> <other prefix> <domain> <service>...
      in a pod of the tenant: each service once with its own data and once with the other tenant's. One line each:
      <service> own <ok, denied, no connection, or what went wrong>
      <service> other <...>
      It tries for WAIT seconds until its own data works (0: once)
  data.py sign-in <domain> <user> <statement>
      as a browser: into Grafana through Keycloak. Prints the organizations, and the answer to the statement.
      The password is in PASSWORD
"""
import base64
import datetime
import hashlib
import hmac
import html
import http.client
import json
import os
import re
import socket
import ssl
import sys
import time
import urllib.parse

CA = os.environ.get("AWS_CA_BUNDLE", "/var/run/platform-ca/ca.crt")


def read(path):
    with open(path, encoding="utf-8") as file:
        return file.read().strip()


def remembered(path):
    """A file of a Secret, as a program that keeps it. The Secret goes with the grant, and the password has to be worth nothing then."""
    copy = f"/tmp/{path.replace('/', '_')}"
    if os.path.exists(path):
        with open(copy, "w", encoding="utf-8") as file:
            file.write(read(path))
    return read(copy)


def ask(method, url, body=None, headers=None, verify=True, address=None):
    """(status, headers, text). address: another host to connect to, as with curl --resolve"""
    parts = urllib.parse.urlsplit(url)
    port = parts.port or (443 if parts.scheme == "https" else 80)
    connection = http.client.HTTPConnection(parts.hostname, port)
    sock = socket.create_connection((address or parts.hostname, port), timeout=10)
    if parts.scheme == "https":
        # The gateway's certificate on kind is from the machine's own CA, which a pod doesn't have.
        context = ssl.create_default_context(cafile=CA) if verify else ssl._create_unverified_context()
        sock = context.wrap_socket(sock, server_hostname=parts.hostname)
    connection.sock = sock
    connection.request(method, (parts.path or "/") + (f"?{parts.query}" if parts.query else ""), body, headers or {})
    answer = connection.getresponse()
    return answer.status, answer.headers, answer.read().decode(errors="replace")


def verdict(status, text, good=(200, 201, 204), denied=(403,)):
    return "ok" if status in good else "denied" if status in denied else f"{status} {' '.join(text.split())[:200]}"


def form(**fields):
    return urllib.parse.urlencode(fields).encode(), {"Content-Type": "application/x-www-form-urlencoded"}


# --- the services -----------------------------------------------------------------
def buckets(prefix, mine, _):
    """With the token that the platform puts into the pod, as the AWS SDK does."""
    endpoint = os.environ["AWS_ENDPOINT_URL_STS"]
    body, headers = form(Action="AssumeRoleWithWebIdentity", Version="2011-06-15", RoleArn=os.environ["AWS_ROLE_ARN"], RoleSessionName="x", WebIdentityToken=read(os.environ["AWS_WEB_IDENTITY_TOKEN_FILE"]))
    status, _, text = ask("POST", endpoint, body, headers)
    keys = [re.search(f"<{name}>(.*?)</{name}>", text) for name in ("AccessKeyId", "SecretAccessKey", "SessionToken")]
    if status != 200 or not all(keys):
        return "denied" if status in (400, 401, 403) else verdict(status, text)
    key, secret, session = (html.unescape(match[1]) for match in keys)

    def s3(method, path, data=b""):
        now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        digest, host = hashlib.sha256(data).hexdigest(), urllib.parse.urlsplit(endpoint).netloc
        signed = {"host": host, "x-amz-content-sha256": digest, "x-amz-date": now, "x-amz-security-token": session}
        scope, names = f"{now[:8]}/us-east-1/s3/aws4_request", ";".join(sorted(signed))
        request = "\n".join([method, path, "", *[f"{name}:{signed[name]}" for name in sorted(signed)], "", names, digest])
        sign = f"AWS4-HMAC-SHA256\n{now}\n{scope}\n{hashlib.sha256(request.encode()).hexdigest()}".encode()
        derived = f"AWS4{secret}".encode()
        for part in scope.split("/"):
            derived = hmac.new(derived, part.encode(), hashlib.sha256).digest()
        signature = hmac.new(derived, sign, hashlib.sha256).hexdigest()
        headers = {**signed, "Authorization": f"AWS4-HMAC-SHA256 Credential={key}/{scope}, SignedHeaders={names}, Signature={signature}"}
        return ask(method, endpoint + path, data, headers)
    status, _, text = s3("PUT", f"/{prefix}files/x", b"hello")
    if mine and status == 200:
        status, _, text = s3("GET", f"/{prefix}files/x")
    return verdict(status, text)


def opensearch(prefix, mine, _):
    headers = {"Authorization": f"Bearer {read('/var/run/secrets/opensearch/token')}", "Content-Type": "application/json"}
    url = "https://opensearch.opensearch.svc.cluster.local:9200"
    if mine:
        # First the index: writing doesn't make one (action.auto_create_index in the cluster's values).
        status, _, text = ask("PUT", f"{url}/{prefix}notes", None, headers)
        if status != 200 and "resource_already_exists_exception" not in text:
            return verdict(status, text)
        status, _, text = ask("PUT", f"{url}/{prefix}notes/_doc/1?refresh=true", b'{"x": "y"}', headers)
        if status not in (200, 201):
            return verdict(status, text)
    status, _, text = ask("GET", f"{url}/{prefix}notes/_search", None, headers)
    return verdict(status, text)


def clickhouse(prefix, mine, _):
    folder, database = "/var/run/secrets/clickhouse", f"{prefix.replace('-', '_')}ledger"
    headers = {"X-ClickHouse-User": remembered(f"{folder}/username"), "X-ClickHouse-Key": remembered(f"{folder}/password")}
    statements = [f"SELECT count() FROM {database}.t"]
    if mine:
        statements = [f"CREATE TABLE IF NOT EXISTS {database}.t (x UInt64) ENGINE = ReplicatedMergeTree ORDER BY x", f"INSERT INTO {database}.t VALUES (42)"] + statements
    url = remembered(f"{folder}/url")
    for statement in statements:
        status, _, text = ask("POST", f"{url}/?wait_end_of_query=1", statement.encode(), headers)
        if status != 200:
            # 497 ACCESS_DENIED, 516 AUTHENTICATION_FAILED, 194 REQUIRED_PASSWORD
            return "denied" if re.match(r"Code: (497|516|194)\.", text) else verdict(status, text)
    return "ok"


def polaris(prefix, mine, domain):
    body, headers = form(grant_type="client_credentials", client_id=os.environ["CLIENT"], client_secret=read("/var/run/secrets/sso/client-secret"), scope="microprofile-jwt")
    status, _, text = ask("POST", f"https://iam.{domain}/realms/platform/protocol/openid-connect/token", body, headers, verify=False)
    if status != 200:
        return f"Keycloak: {verdict(status, text, denied=())}"
    headers = {"Authorization": f"Bearer {json.loads(text)['access_token']}", "Content-Type": "application/json"}
    url = f"http://polaris.polaris.svc.cluster.local:8181/api/catalog/v1/{prefix}lake/namespaces"
    if mine:
        table = {"name": "t", "schema": {"type": "struct", "schema-id": 0, "fields": [{"id": 1, "name": "x", "required": False, "type": "long"}]}, "properties": {}}
        for path, data in (("", {"namespace": ["sales"], "properties": {}}), ("/sales/tables", table)):
            status, _, text = ask("POST", url + path, json.dumps(data).encode(), headers)
            if status not in (200, 409):  # 409: from before
                return verdict(status, text, denied=(401, 403))
        url += "/sales/tables/t"
    status, _, text = ask("GET", url, None, headers)
    return verdict(status, text, denied=(401, 403))


def use(own, other, domain, *services):
    deadline = time.monotonic() + int(os.environ.get("WAIT", "0"))
    for service in services:
        for whose, prefix in (("own", own), ("other", other)):
            while True:
                try:
                    got = globals()[service](prefix, whose == "own", domain)
                except TimeoutError:
                    got = "no connection"
                except (OSError, KeyError, ValueError) as error:
                    got = f"{type(error).__name__}: {error}"
                if got == "ok" or whose == "other" or time.monotonic() > deadline:
                    break
                time.sleep(3)
            print(service, whose, got, flush=True)


# --- Grafana ------------------------------------------------------------------------
def sign_in(domain, user, statement):
    jars = {}

    def browse(method, url, body=None, headers=None):
        host = urllib.parse.urlsplit(url).hostname
        jar = jars.setdefault(host, {})
        # Both names are the gateway's. Only Keycloak's leads there from inside of the cluster.
        status, answer, text = ask(method, url, body, {"Cookie": "; ".join(f"{key}={value}" for key, value in jar.items()), **(headers or {})}, verify=False, address=f"iam.{domain}")
        for line in answer.get_all("Set-Cookie") or []:
            key, value = line.split(";")[0].split("=", 1)
            jar[key] = value
        return status, answer.get("Location", ""), text
    grafana = f"https://grafana.{domain}"
    _, location, _ = browse("GET", f"{grafana}/login/generic_oauth")
    status, _, text = browse("GET", location)
    action = re.search(r'<form[^>]* action="([^"]+)"', text)
    if not action:
        return print(f"Keycloak shows no form: {status} {' '.join(text.split())[:200]}")
    body, headers = form(username=user, password=os.environ["PASSWORD"])
    status, location, text = browse("POST", html.unescape(action[1]), body, headers)
    if not location.startswith(grafana):
        return print(f"Keycloak refuses the sign-in: {status} {location[:200]}")
    browse("GET", location)
    if "grafana_session" not in jars[f"grafana.{domain}"]:
        return print("Grafana refuses the sign-in")
    orgs = sorted(f"{org['name']} ({org['role']})" for org in json.loads(browse("GET", f"{grafana}/api/user/orgs")[2]))
    query = {"from": "now-1h", "to": "now", "queries": [{"refId": "A", "datasource": {"uid": "clickhouse"}, "editorType": "sql", "format": 1, "rawSql": statement}]}
    text = browse("POST", f"{grafana}/api/ds/query", json.dumps(query).encode(), {"Content-Type": "application/json", "Origin": grafana})[2]
    try:
        answer = json.loads(text)["results"]["A"]["frames"][0]["data"]["values"][0][0]
    except (KeyError, IndexError, ValueError):
        answer = " ".join(text.split())[:200]
    return print(f"{', '.join(orgs)}: {answer}")


if __name__ == "__main__":
    {"use": use, "sign-in": sign_in}[sys.argv[1]](*sys.argv[2:])
