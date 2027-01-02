"""The checks of token-test.sh, which says what they are for. Only the standard library, kubectl and yq.

Every token comes from Keycloak in the way its program gets it: people sign in with the login form. What a service answers is compared with
what it has to answer. Where the same token is accepted and refused, only its audience differs.
"""
import base64
import contextlib
import hashlib
import html
import http.client
import json
import re
import secrets
import socket
import ssl
import subprocess
import sys
import time
import urllib.parse

LABELS = {"platform.karchistrate.dev/realm-content": "true", "platform.karchistrate.dev/tenant": "token-test"}
APP, JOB, ROLE, GROUP = "token-test-app", "token-test-job", "token-test-reader", "token-test-readers"  # what a tenant would have
NONE = "token-test-none"  # a tenant's client that wants the audience of somebody else
SERVICE_ROLES = ("kagent-user", "opensearch-admin", "polaris-lakehouse-admin", "spark-connect-user", "rustfs-admin", "agentregistry-user")
PEOPLE = {"admin": (*SERVICE_ROLES, ROLE), "reader": ("kagent-user", "opensearch-rag-reader"), "nobody": ("kagent-user",)}
SCOPE = "openid profile email microprofile-jwt"
passed, failed, skipped = [], [], []


def check(what, ok, got=""):
    (passed if ok else failed).append(what)
    print(f"  {'ok   ' if ok else 'FAIL '} {what}{f': {got}' if got != '' else ''}", flush=True)


def skip(what):
    skipped.append(what)
    print(f"  --    {what}: isn't deployed here")


def kubectl(*args, stdin=None, fail=True):
    out = subprocess.run(["kubectl", *args], input=stdin, capture_output=True, text=True, check=False)
    if fail and out.returncode:
        sys.exit(f"Error: kubectl {' '.join(args[:4])}: {out.stderr.strip()}")
    return out.stdout if not out.returncode else ""


def there(kind, namespace, name):
    return bool(kubectl("-n", namespace, "get", kind, name, "--ignore-not-found", "-o", "name", fail=False))


def secret(namespace, name, key):
    return base64.b64decode(json.loads(kubectl("-n", namespace, "get", "secret", name, "-o", "json"))["data"][key]).decode()


class Ports:
    """kubectl port-forward, for each service once."""

    def __init__(self):
        self.running = {}

    def to(self, namespace, service, port):
        key = (namespace, service, port)
        if key not in self.running or self.running[key][1].poll() is not None:
            with socket.socket() as free:
                free.bind(("127.0.0.1", 0))
                local = free.getsockname()[1]
            process = subprocess.Popen(["kubectl", "-n", namespace, "port-forward", f"service/{service}", f"{local}:{port}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            for _ in range(100):
                with contextlib.suppress(OSError), socket.create_connection(("127.0.0.1", local), 1):
                    break
                time.sleep(0.1)
            self.running[key] = (local, process)
        return self.running[key][0]

    def close(self):
        for _, process in self.running.values():
            process.terminate()


PORTS = Ports()


class Gateway(http.client.HTTPSConnection):
    """The public gateway through a port-forward, with the name of the host in TLS. Nothing here depends on its certificate."""

    def __init__(self, host, port):
        super().__init__("127.0.0.1", port, timeout=60, context=ssl._create_unverified_context())  # noqa: S323
        self.name = host

    def connect(self):
        http.client.HTTPConnection.connect(self)
        self.sock = self._context.wrap_socket(self.sock, server_hostname=self.name)


def request(connection, method, path, headers=None, body=None):
    try:
        connection.request(method, path, body, headers or {})
        answer = connection.getresponse()
        return answer.status, answer.headers, answer.read().decode(errors="replace")
    except (OSError, http.client.HTTPException) as error:
        return 0, {}, f"{type(error).__name__}: {error}"
    finally:
        connection.close()


def public(host, method, path, headers=None, body=None):
    """As from the internet: https://<host>.<domain><path>"""
    return request(Gateway(f"{host}.{DOMAIN}", PORTS.to("kgateway-system", "platform-gateway", 443)), method, path, {"Host": f"{host}.{DOMAIN}", **(headers or {})}, body)


def inside(namespace, service, port, method, path, headers=None, body=None, tls=False):
    """As from a pod that may connect to the service."""
    local = PORTS.to(namespace, service, port)
    connection = http.client.HTTPSConnection("127.0.0.1", local, timeout=60, context=ssl._create_unverified_context()) if tls else http.client.HTTPConnection("127.0.0.1", local, timeout=60)  # noqa: S323
    return request(connection, method, path, headers, body)


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


def form(**fields):
    return urllib.parse.urlencode(fields)


FORM = {"Content-Type": "application/x-www-form-urlencoded"}


def claims(token):
    if token.count(".") != 2:
        return {}
    part = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))


def audience(token):
    found = claims(token).get("aud") or []
    return [found] if isinstance(found, str) else sorted(found)


def roles(token):
    return sorted(set(claims(token).get("groups") or []) - {"offline_access", "uma_authorization", "default-roles-platform"})


class Realm:
    """The Admin API of the realm, as Keycloak's administrator."""

    def __init__(self):
        self.until = 0

    def call(self, method, path, body=None):
        if time.time() > self.until:
            status, _, text = inside("keycloak", "keycloak-service", 8080, "POST", "/realms/master/protocol/openid-connect/token", FORM, form(
                grant_type="password", client_id="admin-cli", username=secret("keycloak", "keycloak-bootstrap-admin", "username"), password=secret("keycloak", "keycloak-bootstrap-admin", "password")))
            if status != 200:
                sys.exit(f"Error: Keycloak's administrator can't sign in: HTTP {status} {text[:200]}")
            self.token, self.until = json.loads(text)["access_token"], time.time() + 30
        status, _, text = inside("keycloak", "keycloak-service", 8080, method, f"/admin/realms/platform{path}", {**bearer(self.token), "Content-Type": "application/json"}, json.dumps(body) if body is not None else None)
        return status, json.loads(text) if text[:1] in ("[", "{") else text

    def get(self, path):
        status, found = self.call("GET", path)
        if status != 200:
            sys.exit(f"Error: Keycloak: GET {path}: HTTP {status} {found}")
        return found

    def client(self, name):
        return next((item for item in self.get(f"/clients?clientId={name}") if item["clientId"] == name), None)

    def user(self, name):
        return next(iter(self.get(f"/users?username={name}&exact=true")), None)

    def role(self, name):
        status, found = self.call("GET", f"/roles/{name}")
        return found if status == 200 else None


REALM = Realm()


def cookies(headers, before=None):
    jar = dict(before or {})
    for line in headers.get_all("Set-Cookie") or []:
        name, _, value = line.split(";")[0].partition("=")
        jar[name] = value
    return jar


def cookie(jar):
    return {"Cookie": "; ".join(f"{name}={value}" for name, value in jar.items())}


def sign_in(path, person):
    """Keycloak's login form, from the address where a program sends the browser. Returns the address that the browser goes to then."""
    jar, fields, body = {}, [{"username": f"token-test-{person}", "password": PASSWORD}, {"accept": "Yes"}], None  # the second form only for a device
    while True:
        status, headers, page = public("iam", "POST" if body else "GET", path, {**cookie(jar), **(FORM if body else {})}, body)
        jar, body, location = cookies(headers, jar) if status else jar, None, headers.get("Location") or ""
        form_action = re.search(r'action="([^"]+)"', page)
        if status in (302, 303) and urllib.parse.urlparse(location).netloc == f"iam.{DOMAIN}":
            url = urllib.parse.urlparse(location)
        elif status == 200 and form_action and fields:
            url = urllib.parse.urlparse(html.unescape(form_action[1]))
            hidden = dict(re.findall(r'<input type="hidden" name="(\w+)" value="([^"]*)"', page))
            body = form(**hidden, **fields.pop(0))
        else:
            return location
        path = f"{url.path}?{url.query}"


def tokens(**fields):
    status, _, text = public("iam", "POST", "/realms/platform/protocol/openid-connect/token", FORM, form(**fields))
    return status, json.loads(text) if text[:1] == "{" else {"error": text[:200]}


def person(name, client, redirect, client_secret, scope=SCOPE):
    """Somebody signs in to a program in the browser. What the program gets."""
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    back = sign_in("/realms/platform/protocol/openid-connect/auth?" + form(response_type="code", client_id=client, redirect_uri=redirect, scope=scope, state="x", code_challenge=challenge, code_challenge_method="S256"), name)
    code = urllib.parse.parse_qs(urllib.parse.urlparse(back).query).get("code")
    if not code:
        sys.exit(f"Error: {name} can't sign in to {client}: {back or 'no answer with a code'}")
    return tokens(grant_type="authorization_code", client_id=client, client_secret=client_secret, redirect_uri=redirect, code=code[0], code_verifier=verifier)[1]


def device(name, client):
    """Somebody signs in on the command line."""
    _, _, text = public("iam", "POST", "/realms/platform/protocol/openid-connect/auth/device", FORM, form(client_id=client, scope="openid microprofile-jwt"))
    asked = json.loads(text)
    url = urllib.parse.urlparse(asked["verification_uri_complete"])
    sign_in(f"{url.path}?{url.query}", name)
    return tokens(grant_type="urn:ietf:params:oauth:grant-type:device_code", client_id=client, device_code=asked["device_code"])[1].get("access_token") or ""


def app(name, scope=SCOPE):
    return person(name, APP, f"https://token-test.{DOMAIN}/callback", PASSWORD, scope)


def kagent(name):
    return person(name, "kagent", f"https://kagent.{DOMAIN}/oauth2/callback", secret("keycloak", "kagent-oidc-client", "client-secret"))


def job(client, client_secret):
    return tokens(grant_type="client_credentials", client_id=client, client_secret=client_secret, scope="microprofile-jwt")[1].get("access_token", "")


def mcp(token, tool=None, arguments=None, path="/mcp/opensearch"):
    """An MCP client at agentgateway. Returns the status, and what the tool said."""
    headers = {**bearer(token), "Content-Type": "application/json", "Accept": "application/json, text/event-stream"}

    def send(body):
        return inside("agentgateway", "agentgateway", 8080, "POST", path, headers, json.dumps({"jsonrpc": "2.0", **body}))

    status, answer, text = send({"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "token-test", "version": "1"}}})
    if status != 200:
        return status, text[:200].strip()
    headers["Mcp-Session-Id"] = answer.get("mcp-session-id") or ""
    send({"method": "notifications/initialized"})
    status, _, text = send({"id": 2, "method": "tools/call", "params": {"name": tool, "arguments": arguments or {}}} if tool else {"id": 2, "method": "tools/list"})
    return status, text


def opensearch(token, path="/_plugins/_security/authinfo"):
    status, _, text = inside("opensearch", "opensearch", 9200, "GET", path, bearer(token), tls=True)
    return status, text


def polaris(token):
    return public("polaris", "GET", "/api/catalog/v1/lakehouse/namespaces", bearer(token))[0]


def spark_connect(token):
    return public("spark-connect", "GET", "/spark.connect.SparkConnectService/", bearer(token))[0]


def rustfs(token):
    """S3 credentials for a token. Returns the status, if RustFS took the token, and what it said (never the credentials)."""
    status, _, text = inside("rustfs", "rustfs-svc", 9000, "POST", "/", FORM, form(
        Action="AssumeRoleWithWebIdentity", Version="2011-06-15", RoleArn="arn:aws:iam::000000000000:role/x", RoleSessionName="token-test", DurationSeconds="900", WebIdentityToken=token), tls=True)
    if "<SecretAccessKey>" in text:
        return status, True, "credentials"
    said = re.search(r"<Message>([^<]*)", text)
    # Without the platform's Job for its policies (token-test.sh setup), RustFS knows the person and has no rights for them.
    return status, "OIDC policy mapping" in text, said[1][:170] if said else text[:170]


def until(what, seconds, try_it):
    end = time.time() + seconds
    while True:
        found = try_it()
        if found or time.time() > end:
            if not found:
                sys.exit(f"Error: {what}: not after {seconds} s")
            return found
        time.sleep(2)


# --- what a tenant and three people would have -------------------------------------------------------------------------------------
def client(name, flows, annotations=None, **more):
    return {"apiVersion": "k8s.keycloak.org/v2alpha1", "kind": "KeycloakOIDCClient", "metadata": {"name": name, "namespace": "keycloak", "annotations": annotations or {}},
            "spec": {"keycloakCRName": "keycloak", "realm": "platform", "client": {"enabled": True, "loginFlows": flows, "auth": {"method": "client-secret", "secretRef": {"name": APP, "key": "client-secret"}}, **more}}}


def prepare():
    if there("configmap", "keycloak", "tenant-token-test-realm"):
        clean_up()  # of a run that was interrupted
    own = {"platform.karchistrate.dev/token-audience": "true"}
    objects = [
        {"apiVersion": "v1", "kind": "Secret", "metadata": {"name": APP, "namespace": "keycloak", "labels": {"operator.keycloak.org/kind": "KeycloakOIDCClient"}}, "stringData": {"client-secret": PASSWORD}},
        {"apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": "tenant-token-test-realm", "namespace": "keycloak", "labels": LABELS},
         "data": {"realm.json": json.dumps({"roles": [{"name": ROLE, "description": "Only for token-test.sh"}], "groups": [{"name": GROUP, "realmRoles": [ROLE]}], "clients": ["token-test-"]})}},
        client(APP, ["STANDARD"], own, redirectUris=[f"https://token-test.{DOMAIN}/callback"]),
        client(JOB, ["SERVICE_ACCOUNT"], own, serviceAccountRoles=["polaris-lakehouse-reader"]),
        client(NONE, ["SERVICE_ACCOUNT"], {"platform.karchistrate.dev/token-audience": "polaris"}),
    ]
    kubectl("apply", "--server-side", "--force-conflicts", "-f", "-", stdin=json.dumps({"apiVersion": "v1", "kind": "List", "items": objects}))
    until("the reconciler makes the tenant's role", 90, lambda: REALM.role(ROLE))
    for name, wanted in PEOPLE.items():
        user = f"token-test-{name}"
        if not REALM.user(user):
            REALM.call("POST", "/users", {"username": user, "enabled": True, "email": f"{user}@example.com", "emailVerified": True, "firstName": name, "lastName": "Token-test"})
        uid = REALM.user(user)["id"]
        REALM.call("PUT", f"/users/{uid}/reset-password", {"type": "password", "value": PASSWORD, "temporary": False})
        REALM.call("POST", f"/users/{uid}/role-mappings/realm", [role for role in map(REALM.role, wanted) if role])
    for name in (APP, JOB, NONE):
        until(f"Keycloak's operator makes the client {name}", 120, lambda name=name: REALM.client(name))

    def ready():
        ids = [REALM.client(name)["id"] for name in (APP, JOB)]
        found = [{role["name"] for role in REALM.get(f"/clients/{uid}/scope-mappings/realm")} for uid in ids]
        return ROLE in found[0] and {ROLE, "polaris-lakehouse-reader"} <= found[1]
    until("the reconciler gives the clients their roles", 90, ready)


def clean_up():
    kubectl("-n", "keycloak", "delete", "configmap/tenant-token-test-realm", f"secret/{APP}", *(f"keycloakoidcclient/{name}" for name in (APP, JOB, NONE)), "--ignore-not-found", fail=False)
    time.sleep(3)  # a pass of the reconciler that began before can still add the role
    for name in PEOPLE:
        found = REALM.user(f"token-test-{name}")
        if found:
            REALM.call("DELETE", f"/users/{found['id']}")
    for group in REALM.get("/groups?first=0&max=100000"):
        if group["name"] == GROUP:
            REALM.call("DELETE", f"/groups/{group['id']}")
    REALM.call("DELETE", f"/roles/{ROLE}")
    for name in (APP, JOB, NONE):  # the operator does it too, if it is quicker
        found = REALM.client(name)
        if found:
            REALM.call("DELETE", f"/clients/{found['id']}")


# --- the checks --------------------------------------------------------------------------------------------------------------------
def tenants_tokens():
    print("A tenant's program gets no role of the platform")
    shared = next(scope for scope in REALM.get("/client-scopes") if scope["name"] == "microprofile-jwt")
    found = REALM.get(f"/client-scopes/{shared['id']}/scope-mappings/realm")
    check("the scope that every client may ask for has no roles", not found, ", ".join(sorted(role["name"] for role in found)))
    token = app("admin")["access_token"]
    check("a platform admin signs in to it, and it asks for everything: only the tenant's own role is in the token", roles(token) == [ROLE], ", ".join(roles(token)) or "no role")
    check("the token is only for the program itself", audience(token) == [APP], ", ".join(audience(token)))
    token = job(JOB, PASSWORD)
    check("a program with a role for Polaris has it in its own token, for Polaris", roles(token) == ["polaris-lakehouse-reader"] and audience(token) == ["polaris", JOB], f"{', '.join(roles(token))} for {', '.join(audience(token))}")
    token = job(NONE, PASSWORD)
    check("a program can't choose the audience itself", audience(token) in ([], ["account"]), ", ".join(audience(token)) or "none")


class PolarisPerson:
    """Polaris knows people by name, so the admin of this test needs an entry there, as its root user makes them."""

    def call(self, method, path, body=None, headers=None):
        return inside("polaris", "polaris", 8181, method, f"/api{path}", {"Polaris-Realm": "POLARIS", "Content-Type": "application/json", **(headers or {})}, body)

    def __enter__(self):
        _, _, text = self.call("POST", "/catalog/v1/oauth/tokens", form(grant_type="client_credentials", scope="PRINCIPAL_ROLE:ALL", client_id=secret("polaris", "polaris-root-credentials", "client-id"),
                                                                        client_secret=secret("polaris", "polaris-root-credentials", "client-secret")), FORM)
        self.root = bearer(json.loads(text).get("access_token", ""))
        self.call("POST", "/management/v1/principals", json.dumps({"principal": {"name": "token-test-admin"}}), self.root)
        status = self.call("PUT", "/management/v1/principals/token-test-admin/principal-roles", json.dumps({"principalRole": {"name": "lakehouse-admin"}}), self.root)[0]
        if status not in (200, 201, 204):
            sys.exit(f"Error: Polaris doesn't take the person for this test: HTTP {status}")

    def __exit__(self, *_):
        self.call("DELETE", "/management/v1/principals/token-test-admin", headers=self.root)


def refusals():
    print("With every role in it, a token is accepted only by the service it is for")
    services = {}
    if there("httproute", "opensearch", "opensearch-mcp") and there("keycloakoidcclient", "keycloak", "kagent"):
        # agentgateway's own route: after its check comes the exchange, which Keycloak refuses for this token.
        services["agentgateway"] = ("agentgateway", lambda token: mcp(token)[0], (401,))
    else:
        skip("agentgateway")
    for name, title, kind, found, ask in (("opensearch", "OpenSearch", "service", "opensearch", lambda token: opensearch(token)[0]), ("polaris", "https://polaris.<domain>", "httproute", "polaris", polaris),
                                          ("spark-connect", "https://spark-connect.<domain>", "httproute", "spark-connect", spark_connect)):
        if there(kind, name.split("-")[0], found):
            services[name] = (title, ask, (401, 403))
        else:
            skip(title)
    # Only for these checks, a tenant's program gets what it can't get by itself. It goes away afterwards.
    path = f"/clients/{REALM.client(APP)['id']}"
    everything = [role for role in map(REALM.role, SERVICE_ROLES) if role]
    REALM.call("POST", f"{path}/scope-mappings/realm", everything)
    wrong = app("admin")["access_token"]
    check("the token of a tenant's program has all roles here, but it isn't for a service", set(roles(wrong)) >= {role["name"] for role in everything} and audience(wrong) == [APP], f"{len(roles(wrong))} roles for {', '.join(audience(wrong))}")
    for name in services:
        REALM.call("POST", f"{path}/protocol-mappers/models", {"name": f"token-test-{name}", "protocol": "openid-connect", "protocolMapper": "oidc-audience-mapper",
                                                               "config": {"included.client.audience": name, "access.token.claim": "true", "id.token.claim": "false"}})
    right = app("admin")["access_token"]
    of_kagent = kagent("admin")["access_token"] if there("keycloakoidcclient", "keycloak", "kagent") else None
    with PolarisPerson() if "polaris" in services else contextlib.nullcontext():
        for name, (title, ask, refused) in services.items():
            accepted = ask(right)
            # agentgateway lets it in, and only then Keycloak refuses to exchange it: no 401.
            check(f"{title} takes it with the audience {name}", accepted not in (0, 401, 403), f"HTTP {accepted}")
            status = ask(wrong)
            check("  and refuses it without", status in refused, f"HTTP {status}")
            if of_kagent and name != "agentgateway":
                status = ask(of_kagent)
                check("  and refuses the one that kagent has of an admin", status in refused, f"HTTP {status}")

    for namespace, name, path in (("kagent-system", "kagent", "/api/"), ("agentregistry", "agentregistry", "/v0/servers")):
        if there("service", namespace, f"{name}-oauth2-proxy"):
            status = public(name, "GET", path, {**bearer(wrong), "Accept": "application/json"})[0]
            check(f"https://{name}.<domain>{path} doesn't let it in", status in (302, 401, 403), f"HTTP {status}")
        else:
            skip(name)
    if there("service", "rustfs", "rustfs-svc"):
        own = person("admin", "rustfs", f"https://rustfs.{DOMAIN}/rustfs/admin/v3/oidc/callback/default", secret("keycloak", "rustfs-oidc-client", "client-secret"))["id_token"]
        status, taken, text = rustfs(own)
        if "no OIDC provider" in text:
            text += ". RustFS doesn't look for Keycloak any more: kubectl -n rustfs rollout restart deployment rustfs"
        check("RustFS takes the token of its own sign-in", taken, f"HTTP {status} {text}")
        for whose, token in (("a tenant's program", wrong), ("kagent", of_kagent)):
            if token:
                status, taken, text = rustfs(token)
                check(f"  and gives no S3 credentials for the one of {whose}, because of its audience", status == 403 and not taken and "Invalid audiences" in text, f"HTTP {status} {text}")
    else:
        skip("RustFS")


def right_tokens():
    print("The token that is meant for a service is accepted")
    if there("httproute", "spark", "spark-connect"):
        token = device("admin", "spark-connect")
        status = spark_connect(token)
        check("Spark Connect takes one of its own client", token and audience(token) == ["spark-connect"] and status not in (0, 401, 403), f"HTTP {status}, roles {', '.join(roles(token))}")
        status = spark_connect(device("nobody", "spark-connect"))
        check("but not from somebody without the role", status == 403, f"HTTP {status}")
    if there("httproute", "polaris", "polaris"):
        for name in ("spark", "clickhouse"):
            if there("secret", "keycloak", f"{name}-oidc-client"):
                token = job(name, secret("keycloak", f"{name}-oidc-client", "client-secret"))
                status = polaris(token)
                check(f"Polaris takes one of the client {name}", audience(token) == ["polaris"] and status == 200, f"HTTP {status}, roles {', '.join(roles(token))} for {', '.join(audience(token))}")
    if there("service", "opensearch", "opensearch"):
        token = person("admin", "opensearch-dashboards", f"https://opensearch.{DOMAIN}/auth/openid/login", secret("keycloak", "opensearch-dashboards-oidc-client", "client-secret"))["id_token"]
        status, text = opensearch(token)
        check("OpenSearch takes the one that Dashboards sends", status == 200, f"HTTP {status}")
    if there("httproute", "agentregistry", "agentregistry"):
        token = device("admin", "agentregistry-cli")
        status = public("agentregistry", "GET", "/v0/servers", bearer(token))[0]
        check("Agent Registry takes one of its command line", audience(token) == ["agentgateway"] and status not in (0, 302, 401, 403), f"HTTP {status}")


def exchange(subject, client_id, client_secret):
    return tokens(grant_type="urn:ietf:params:oauth:grant-type:token-exchange", client_id=client_id, client_secret=client_secret, subject_token=subject,
                  subject_token_type="urn:ietf:params:oauth:token-type:access_token", audience="opensearch", scope="microprofile-jwt")


def exchanges():
    print("agentgateway exchanges a person's token for one that is only for OpenSearch")
    if not (there("httproute", "opensearch", "opensearch-mcp") and there("keycloakoidcclient", "keycloak", "kagent")):
        skip("kagent with OpenSearch")
        return
    gateway = secret("keycloak", "agentgateway-oidc-client", "client-secret")
    person_tokens = {name: kagent(name)["access_token"] for name in PEOPLE}
    for name, only in (("admin", ["opensearch-admin"]), ("reader", ["opensearch-rag-reader"]), ("nobody", [])):
        status, made = exchange(person_tokens[name], "agentgateway", gateway)
        token = made.get("access_token")
        life = claims(token)["exp"] - time.time() if token else 0
        check(f"{name}: the new token is for OpenSearch, with only its roles, and for 5 minutes at most", token and audience(token) == ["opensearch"] and roles(token) == only and life <= 300,
              f"{', '.join(roles(token)) or 'no role'} for {', '.join(audience(token))}, {life:.0f} s" if token else f"HTTP {status} {made}")
    status, made = exchange(person_tokens["admin"], APP, PASSWORD)
    check("a tenant's program can't exchange a token", status in (400, 401, 403) and "access_token" not in made, f"HTTP {status} {made.get('error_description') or made.get('error')}")
    status, made = exchange(app("admin")["access_token"], "agentgateway", gateway)
    check("and the gateway can't exchange that of a tenant's program", status in (400, 401, 403) and "access_token" not in made, f"HTTP {status} {made.get('error_description') or made.get('error')}")

    status, text = mcp(person_tokens["admin"], "ListIndexTool")
    check("an admin comes through the gateway to OpenSearch, with an admin's rights", status == 200 and '"isError":false' in text, f"HTTP {status}{'' if '"isError":false' in text else f' {text[:300]}'}")
    status, text = mcp(person_tokens["reader"], "ListIndexTool")
    told = re.search(r"User \[name=token-test-reader, backend_roles=\[opensearch-rag-reader\]", text)
    check("a reader comes as themselves, and may do only what a reader may", status == 200 and '"isError":true' in text and told, f"HTTP {status} {told[0] + ']' if told else text[:300]}")
    status, text = mcp(person_tokens["nobody"], "ListIndexTool")
    check("somebody without a role for OpenSearch doesn't get in", status == 403, f"HTTP {status} {text[:60]}")


class Browser:
    """Somebody in a browser behind one of the sign-in proxies."""

    def __init__(self, host, name):
        self.host = host
        status, headers, _ = public(host, "GET", "/oauth2/start?rd=%2F")
        self.jar = cookies(headers)
        url = urllib.parse.urlparse(headers.get("Location") or "")
        if status != 302 or url.netloc != f"iam.{DOMAIN}":
            sys.exit(f"Error: https://{host}.{DOMAIN} doesn't send the browser to Keycloak: HTTP {status}")
        back = urllib.parse.urlparse(sign_in(f"{url.path}?{url.query}", name))
        status, headers, text = public(host, "GET", f"{back.path}?{back.query}", cookie(self.jar))
        self.jar = cookies(headers, self.jar)
        self.status = status if status == 302 else f"{status} {text[:100]}"

    def get(self, path):
        status, headers, text = public(self.host, "GET", path, {**cookie(self.jar), "Accept": "application/json"})
        self.jar = cookies(headers, self.jar)
        return status, text if headers.get("X-Echo") else "", bool(headers.get_all("Set-Cookie"))


SIGN_INS = (("kagent", "kagent-system", "/api/version", "kagent-oauth2-proxy"), ("agentregistry", "agentregistry", "/v0/servers", "agentregistry-oauth2-proxy"))


def browsers():
    print("In the browser, the sign-in proxies send the access token on")
    for host, namespace, path, service in SIGN_INS:
        if not there("service", namespace, service):
            skip(host)
            continue
        browser = Browser(host, "admin")
        status, text, _ = browser.get(path)
        check(f"https://{host}.<domain>{path} after the sign-in", status not in (0, 302, 401, 403), f"HTTP {status}")
        if text and host == "kagent":  # the stand-in says what it got. Agent Registry gets no token: agentgateway has checked it.
            got = json.loads(text)["tokens"]
            check("  what the program gets is the access token", bool(got) and all(item.get("typ") == "Bearer" for item in got.values()), ", ".join(f"{name}: {item.get('typ')} for {item.get('aud')}" for name, item in got.items()))


def session():
    print("People stay signed in while their tokens expire: a request every 30 seconds for 11 minutes, and a token lives for 5")
    opened = {host: (Browser(host, "admin"), path) for host, namespace, path, service in SIGN_INS if there("service", namespace, service)}
    if not opened:
        skip("kagent and Agent Registry")
    answers, renewed, start = {host: [] for host in opened}, {host: [] for host in opened}, time.time()
    while opened and time.time() < start + 660:
        for host, (browser, path) in opened.items():
            status, _, new = browser.get(path)
            answers[host].append(status)
            if new:
                renewed[host].append(round(time.time() - start))
        time.sleep(30)
    for host, found in answers.items():
        check(f"{host}: every request was answered", found and not set(found) & {0, 302, 400, 401, 403}, f"{len(found)} requests, HTTP {', '.join(map(str, sorted(set(found))))}")
        check(f"{host}: the proxy got new tokens by itself", len(renewed[host]) >= 2, f"after {', '.join(map(str, renewed[host]))} s")


def main():
    global DOMAIN
    host = json.loads(kubectl("-n", "keycloak", "get", "keycloak", "keycloak", "-o", "json"))["spec"]["hostname"]["hostname"]
    DOMAIN = host.removeprefix("https://").strip("/").removeprefix("iam.")
    try:
        prepare()
        if sys.argv[1] == "session":
            session()
        else:
            for part in (tenants_tokens, right_tokens, exchanges, browsers, refusals):
                part()
    finally:
        with contextlib.suppress(SystemExit):
            clean_up()
        PORTS.close()
    print(f"\n{time.time() - START:.0f} s: {len(passed)} ok, {len(failed)} failed, {len(skipped)} skipped{': ' + ', '.join(skipped) if skipped else ''}")
    sys.exit(1 if failed or not passed else 0)


PASSWORD = secrets.token_hex(20)
START = time.time()
DOMAIN = ""
if __name__ == "__main__":
    main()
