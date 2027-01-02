"""Bring into the realm what Keycloak's operator can't (docs/adr/0015). Only the standard library.

The operator creates a realm once and never changes it again (KeycloakRealmImport), and it ignores the login flow DEVICE of a
client. It has no field for a mapper, either. This loop reads what Git wants from the cluster, and adds what is missing in Keycloak:

  KeycloakRealmImport            realm roles, groups with their roles, the addresses of its clients, and the groups of its users.
                                 New clients and users it doesn't create
  ConfigMap with the label       of the platform (clients.yaml): {"clients": [...]}, for each client the roles and audiences that its
  .../realm-content: "true"      tokens may have, and whether it may exchange tokens.
                                 Of a tenant, with the label .../tenant too: {"roles": [...], "groups": [...], "clients": [prefixes]}.
                                 Its own roles go to its own clients, and to the platform's with "tenantRoles". Written by
                                 charts/platform-tenant from the tenant's document. A tenant can't write in this namespace
  KeycloakOIDCClient             the device grant, if its loginFlows have DEVICE, and its own name as an audience of its access tokens,
                                 with the annotation .../token-audience: "true". If nobody but its service account can sign in with
                                 it, also the roles of that account, and the audience polaris for a role of Polaris.
                                 A client that isn't there yet is left for later

A ROLE IS IN A TOKEN ONLY IF ITS CLIENT HAS IT (docs/adr/0020). So a program gets no role that it doesn't need, whoever signs in.

IT ONLY ADDS, WITH ONE EXCEPTION. It never sends a whole client back: a change of a client has the one field that is missing, so what
the operator wrote stays. The exception is the client scope microprofile-jwt, which every client may ask for: after the clients have
their roles, every role in it is taken out. The roles of service accounts are the operator's (spec.client.serviceAccountRoles).

No DNS: the API server's address is in the environment, and Keycloak's comes from the API server. So the pod's NetworkPolicy
needs no way out of the namespace but the API server.
"""
import http.client
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

LABEL = "platform.karchistrate.dev/realm-content"
TENANT = "platform.karchistrate.dev/tenant"
AUDIENCE = "platform.karchistrate.dev/token-audience"
DEVICE = "oauth2.device.authorization.grant.enabled"
EXCHANGE = "standard.token.exchange.enabled"
SHARED = "microprofile-jwt"  # its mapper writes the roles that the client has into the claim `groups`
ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"


class Failed(Exception):
    """Something that has to be looked at: the pod isn't ready until it is gone."""


def request(method, url, token=None, body=None, form=None, context=None):
    data = urllib.parse.urlencode(form).encode() if form is not None else json.dumps(body).encode() if body is not None else None
    headers = {"Content-Type": "application/x-www-form-urlencoded" if form is not None else "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with urllib.request.urlopen(urllib.request.Request(url, data, headers, method=method), timeout=15, context=context) as response:
        content = response.read()
    return json.loads(content) if content else None


class Kubernetes:
    def __init__(self, namespace):
        host, port = os.environ["KUBERNETES_SERVICE_HOST"], os.environ["KUBERNETES_SERVICE_PORT"]
        self.url = f"https://{f'[{host}]' if ':' in host else host}:{port}"
        self.namespace = namespace
        self.context = ssl.create_default_context(cafile=f"{ACCOUNT}/ca.crt")

    def get(self, api, path):
        with open(f"{ACCOUNT}/token", encoding="utf-8") as file:  # it changes while the pod runs
            token = file.read()
        return request("GET", f"{self.url}/{api}/namespaces/{self.namespace}/{path}", token, context=self.context)

    def imports(self):
        return self.get("apis/k8s.keycloak.org/v2beta1", "keycloakrealmimports")["items"]

    def clients(self):
        return self.get("apis/k8s.keycloak.org/v2alpha1", "keycloakoidcclients")["items"]

    def contents(self):
        return self.get("api/v1", f"configmaps?labelSelector={urllib.parse.quote(LABEL + '=true')}")["items"]

    def keycloak(self, service):
        spec = self.get("api/v1", f"services/{service}")["spec"]
        host = spec["clusterIP"]
        return f"http://{f'[{host}]' if ':' in host else host}:8080"


class Keycloak:
    """The Admin API of one realm, as this realm's own client."""

    def __init__(self, url, realm, client, secret):
        try:
            answer = request("POST", f"{url}/realms/{realm}/protocol/openid-connect/token",
                             form={"grant_type": "client_credentials", "client_id": client, "client_secret": secret})
        except urllib.error.HTTPError as error:
            if error.code not in (400, 401):
                raise
            raise Failed(f"Keycloak doesn't know the client {client} with this secret. A realm from before this client was in its "
                         "import gets it once with scripts/bootstrap/sync-keycloak-realm.sh <environment> --account") from error
        self.url, self.token = f"{url}/admin/realms/{realm}", answer["access_token"]

    def call(self, method, path, body=None):
        return request(method, self.url + path, self.token, body)


def wanted(imports, contents, realm):
    """What Git wants, as a list of (source, content), and what is wrong with it."""
    found = [(f"KeycloakRealmImport {item['metadata']['name']}", item["spec"]["realm"]) for item in imports if item["spec"]["realm"].get("realm") == realm]
    platform = {role["name"] for _, content in found for role in content.get("roles", {}).get("realm", [])}
    problems = [f"{source}: scopeMappings isn't used. The roles of a client are in clients.yaml" for source, content in found if content.get("scopeMappings")]
    for item in contents:
        source = f"ConfigMap {item['metadata']['name']}"
        tenant = (item["metadata"].get("labels") or {}).get(TENANT)
        try:
            data = json.loads(item["data"]["realm.json"])
            content = {"roles": {"realm": data.get("roles", [])}, "groups": data.get("groups", [])}
            own = {role["name"] for role in content["roles"]["realm"]}
            used = {role for group in content["groups"] for role in group.get("realmRoles", [])}
            if tenant:
                prefixes = data.get("clients", [])
                content["prefixes"] = tuple(prefixes)
                if not isinstance(prefixes, list) or not all(isinstance(prefix, str) and prefix for prefix in prefixes):
                    raise ValueError("clients has to be a list of prefixes")
            else:
                content["grants"] = [{"clientId": client["clientId"], "roles": list(client.get("roles", [])), "audiences": list(client.get("audiences", [])),
                                      "tokenExchange": client.get("tokenExchange") is True, "tenantRoles": client.get("tenantRoles") is True}
                                     for client in data.get("clients", [])]
        except (KeyError, TypeError, AttributeError, ValueError) as error:
            problems.append(f"{source} can't be read: {error!r}")
            continue
        # The chart and check-tenants.py see to this. Here it is the last thing between a tenant's group and a role of the platform.
        if own & platform or used - own:
            problems.append(f"{source} has roles that aren't its own, so nothing of it is used: {', '.join(sorted((own & platform) | (used - own)))}")
            continue
        found.append((source, content))
    return found, problems


def wanted_of_clients(contents, clients, realm):
    """{client: {"roles": {role: who wants it}, "account": {the roles of its service account}, "audiences", "own", "device", "exchange"}}"""
    found = {}

    def of(name):
        return found.setdefault(name, {"roles": {}, "account": set(), "audiences": set(), "own": False, "device": False, "exchange": False})

    # Without those for Polaris: each of them is for one service account, which has it below.
    tenants = [(source, content["prefixes"], [role["name"] for role in content["roles"]["realm"] if role["name"].startswith(content["prefixes"])])
               for source, content in contents if content.get("prefixes")]
    for source, content in contents:
        for grant in content.get("grants", []):
            client = of(grant["clientId"])
            client["roles"].update({role: source for role in grant["roles"]})
            client["audiences"].update(grant["audiences"])
            client["exchange"] |= grant["tokenExchange"]
            if grant["tenantRoles"]:
                client["roles"].update({role: of_tenant for of_tenant, _, roles in tenants for role in roles})
    for item in clients:
        metadata, spec = item["metadata"], item["spec"]
        name, settings = metadata["name"], spec.get("client", {})
        if spec.get("realm") != realm or metadata.get("deletionTimestamp"):
            continue
        flows, client = settings.get("loginFlows") or [], of(name)
        client["device"] = "DEVICE" in flows
        # Only its own name. With a name to choose, a tenant's client could make tokens for somebody else's program.
        client["own"] = (metadata.get("annotations") or {}).get(AUDIENCE) == "true"
        for source, prefixes, roles in tenants:
            if name.startswith(prefixes):
                client["roles"].update({role: source for role in roles})
        # Who may ask for which roles of an account is decided at admission (charts/platform-tenant). If people could sign in with the
        # client too, its program would get these roles in the tokens of everybody who has them.
        if flows == ["SERVICE_ACCOUNT"]:
            client["account"].update(settings.get("serviceAccountRoles") or [])
            if any(role.startswith("polaris-") for role in client["account"]):
                client["audiences"].add("polaris")
    return found


def reconcile(keycloak, contents, clients, realm, log):
    """One pass. Returns what is wrong; what isn't there yet, but can still come, isn't wrong."""
    problems = []

    def add(what, method, path, body=None, sign="+"):
        try:
            keycloak.call(method, path, body)
        except urllib.error.HTTPError as error:
            if error.code != 409:  # somebody else was faster
                problems.append(f"{what}: HTTP {error.code} {error.read()[:200].decode(errors='replace')}")
                return False
        log(f"{sign} {what}")
        return True

    def find(clients_or_users, key, name):
        exact = "&exact=true" if clients_or_users == "users" else ""
        items = keycloak.call("GET", f"/{clients_or_users}?{key}={urllib.parse.quote(name, safe='')}{exact}")
        return next((item for item in items if item[key] == name), None)

    roles = {role["name"]: role for role in keycloak.call("GET", "/roles")}
    for _, content in contents:
        for role in content.get("roles", {}).get("realm", []):
            name = role["name"]
            if name not in roles and add(f"realm role {name}", "POST", "/roles", {"name": name, "description": role.get("description", "")}):
                roles[name] = keycloak.call("GET", f"/roles/{urllib.parse.quote(name, safe='')}")

    def missing(source, names, there):
        for name in names:
            if name not in roles:
                problems.append(f"{source} uses the realm role {name}, which nothing creates")
        return [roles[name] for name in names if name in roles and name not in there]

    groups = {group["name"]: group for group in keycloak.call("GET", "/groups?first=0&max=100000")}
    for source, content in contents:
        for group in content.get("groups", []):
            name = group["name"]
            if name not in groups and add(f"group {name}", "POST", "/groups", {"name": name}):
                groups = {item["name"]: item for item in keycloak.call("GET", "/groups?first=0&max=100000")}
            if name not in groups or not group.get("realmRoles"):
                continue
            path = f"/groups/{groups[name]['id']}/role-mappings/realm"
            new = missing(f"{source}: the group {name}", group["realmRoles"], {role["name"] for role in keycloak.call("GET", path)})
            if new:
                add(f"group {name}: {', '.join(role['name'] for role in new)}", "POST", path, new)

    def change(what, client, fields):
        # Keycloak switches Authorization Services off, and deletes their settings, if a change doesn't say that they are on.
        keep = {"authorizationServicesEnabled": True} if client.get("authorizationServicesEnabled") else {}
        add(f"client {client['clientId']}: {what}", "PUT", f"/clients/{client['id']}", {"clientId": client["clientId"], **keep, **fields})

    def audience(client, mapper, name):
        add(f"client {client['clientId']}: the audience {name}", "POST", f"/clients/{client['id']}/protocol-mappers/models", {
            "name": mapper, "protocol": "openid-connect", "protocolMapper": "oidc-audience-mapper",
            "config": {"included.client.audience": name, "access.token.claim": "true", "id.token.claim": "false"}})

    for source, content in contents:
        for client in content.get("clients", []):
            there = find("clients", "clientId", client["clientId"])
            if not there:
                problems.append(f"{source}: the realm doesn't have the client {client['clientId']}. Keycloak's operator reads the import "
                                "only once, and this loop creates no clients")
            for field in ("redirectUris", "webOrigins"):
                new = sorted(set(client.get(field, [])) - set((there or {}).get(field) or []))
                if there and new:
                    change(f"{field} {', '.join(new)}", there, {field: [*(there.get(field) or []), *new]})
        for user in content.get("users", []):
            names = [path.strip("/") for path in user.get("groups", [])]
            there = find("users", "username", user["username"]) if names else None
            if there:
                member = {group["name"] for group in keycloak.call("GET", f"/users/{there['id']}/groups?first=0&max=100000")}
                for name in names:
                    if name not in member and name in groups:
                        add(f"user {user['username']} in the group {name}", "PUT", f"/users/{there['id']}/groups/{groups[name]['id']}")

    complete = True
    for name, client in sorted(wanted_of_clients(contents, clients, realm).items()):
        there = find("clients", "clientId", name) if any(client.values()) else None
        if not there:
            continue
        attributes, before = there.get("attributes") or {}, len(problems)
        if client["device"] and attributes.get(DEVICE) != "true":
            change("device grant", there, {"attributes": {DEVICE: "true"}})
        if client["exchange"] and attributes.get(EXCHANGE) != "true":
            change("token exchange", there, {"attributes": {EXCHANGE: "true"}})
        mappers = there.get("protocolMappers") or []
        if client["own"] and not any(mapper["name"] == AUDIENCE for mapper in mappers):
            audience(there, AUDIENCE, name)
        for other in sorted(client["audiences"]):
            if not any(mapper["name"] == f"audience-{other}" for mapper in mappers):
                audience(there, f"audience-{other}", other)
        if client["roles"] or client["account"]:
            path = f"/clients/{there['id']}/scope-mappings/realm"
            has = {role["name"] for role in keycloak.call("GET", path)}
            # A role that an account asks for, and that isn't there, is the operator's to complain about. It can be a tenant's mistake.
            names = {**{role: f"KeycloakOIDCClient {name}" for role in client["account"] if role in roles}, **client["roles"]}
            new = [role for who in sorted(set(names.values())) for role in missing(f"{who}: the client {name}", sorted(role for role in names if names[role] == who), has)]
            if new:
                add(f"client {name}: may have {', '.join(role['name'] for role in new)} in its tokens", "POST", path, new)
        complete = complete and len(problems) == before

    # Last, and only if every client has its roles: until then, this scope is where they get them from.
    for scope in keycloak.call("GET", "/client-scopes") if complete else []:
        path = f"/client-scopes/{scope['id']}/scope-mappings/realm"
        shared = keycloak.call("GET", path) if scope["name"] == SHARED else []
        if shared:
            add(f"{', '.join(sorted(role['name'] for role in shared))}: not in everybody's tokens any more (client scope {SHARED})", "DELETE", path, shared, sign="-")
    return problems


def run_once(kubernetes, realm, service, client, secret_file, log):
    contents, problems = wanted(kubernetes.imports(), kubernetes.contents(), realm)
    if not any(source.startswith("KeycloakRealmImport") for source, _ in contents):
        problems.append(f"there is no KeycloakRealmImport for the realm {realm}")
    with open(secret_file, encoding="utf-8") as file:
        secret = file.read().strip()
    keycloak = Keycloak(kubernetes.keycloak(service), realm, client, secret)
    return problems + reconcile(keycloak, contents, kubernetes.clients(), realm, log)


def main():
    realm, namespace = os.environ["REALM"], os.environ["NAMESPACE"]
    ready, interval = os.environ.get("READY_FILE", "/tmp/ready"), int(os.environ.get("INTERVAL_SECONDS", "30"))

    def log(line):
        print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), line, flush=True)

    if os.path.exists(ready):  # from before a restart of the container
        os.remove(ready)
    before = None
    while True:
        try:
            problems = run_once(Kubernetes(namespace), realm, os.environ["KEYCLOAK_SERVICE"], os.environ["CLIENT_ID"], os.environ["CLIENT_SECRET_FILE"], log)
        except Failed as error:
            problems = [str(error)]
        except (OSError, ValueError, KeyError, http.client.HTTPException) as error:  # an HTTPError and a URLError are OSErrors
            problems = [f"{type(error).__name__}: {error}{' ' + error.url if isinstance(error, urllib.error.HTTPError) else ''}"]
        if problems != before:  # once, not every 30 seconds
            for problem in problems:
                log(f"! {problem}")
            if not problems:
                log("everything that Git wants is in the realm")
        before = problems
        if problems:
            if os.path.exists(ready):
                os.remove(ready)
        else:
            with open(ready, "w", encoding="utf-8"):
                pass
        time.sleep(interval)


if __name__ == "__main__":
    sys.exit(main())
