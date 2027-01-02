"""Bring into the realm what Keycloak's operator can't (docs/adr/0015). Only the standard library.

The operator creates a realm once and never changes it again (KeycloakRealmImport), and it ignores the login flow DEVICE of a
client. It has no field for a mapper, either. This loop reads what Git wants from the cluster, and adds what is missing in Keycloak:

  KeycloakRealmImport            realm roles, groups with their roles, the roles in client scopes, the addresses of its clients,
                                 and the groups of its users. New clients and users it doesn't create
  ConfigMap with the label       the same for a tenant: {"roles": [...], "groups": [...], "scopeMappings": [...]}. Written by
  .../realm-content: "true"      charts/platform-tenant from the tenant's document. A tenant can't write in this namespace
  KeycloakOIDCClient             the device grant, if its loginFlows have DEVICE, and its own name as an audience of its access tokens,
                                 with the annotation .../token-audience: "true". A client that isn't there yet is left for later

IT ONLY ADDS. It never deletes or takes away anything, and never sends a whole client back: a change of a client has the one
field that is missing, so what the operator wrote stays. The roles of service accounts are the operator's
(spec.client.serviceAccountRoles) and aren't touched here.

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
AUDIENCE = "platform.karchistrate.dev/token-audience"
DEVICE = "oauth2.device.authorization.grant.enabled"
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
    problems = []
    for item in contents:
        source = f"ConfigMap {item['metadata']['name']}"
        try:
            data = json.loads(item["data"]["realm.json"])
            content = {"roles": {"realm": data.get("roles", [])}, "groups": data.get("groups", []), "scopeMappings": data.get("scopeMappings", [])}
            own = {role["name"] for role in content["roles"]["realm"]}
            used = {role for group in content["groups"] for role in group.get("realmRoles", [])} | {role for scope in content["scopeMappings"] for role in scope["roles"]}
        except (KeyError, TypeError, AttributeError, ValueError) as error:
            problems.append(f"{source} can't be read: {error!r}")
            continue
        # The chart and check-tenants.py see to this. Here it is the last thing between a tenant's group and a role of the platform.
        if own & platform or used - own:
            problems.append(f"{source} has roles that aren't its own, so nothing of it is used: {', '.join(sorted((own & platform) | (used - own)))}")
            continue
        found.append((source, content))
    return found, problems


def reconcile(keycloak, contents, clients, realm, log):
    """One pass. Returns what is wrong; what isn't there yet, but can still come, isn't wrong."""
    problems = []

    def add(what, method, path, body=None):
        try:
            keycloak.call(method, path, body)
        except urllib.error.HTTPError as error:
            if error.code != 409:  # somebody else was faster
                problems.append(f"{what}: HTTP {error.code} {error.read()[:200].decode(errors='replace')}")
                return False
        log(f"+ {what}")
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

    scopes = {scope["name"]: scope["id"] for scope in keycloak.call("GET", "/client-scopes")}
    for source, content in contents:
        for mapping in content.get("scopeMappings", []):
            scope = mapping.get("clientScope")
            if scope not in scopes:
                problems.append(f"{source}: there is no client scope {scope}")
                continue
            path = f"/client-scopes/{scopes[scope]}/scope-mappings/realm"
            new = missing(f"{source}: the client scope {scope}", mapping["roles"], {role["name"] for role in keycloak.call("GET", path)})
            if new:
                add(f"client scope {scope}: {', '.join(role['name'] for role in new)}", "POST", path, new)

    def change(what, client, fields):
        # Keycloak switches Authorization Services off, and deletes their settings, if a change doesn't say that they are on.
        keep = {"authorizationServicesEnabled": True} if client.get("authorizationServicesEnabled") else {}
        add(f"client {client['clientId']}: {what}", "PUT", f"/clients/{client['id']}", {"clientId": client["clientId"], **keep, **fields})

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

    for item in clients:
        metadata, spec = item["metadata"], item["spec"]
        name = metadata["name"]
        device = "DEVICE" in (spec.get("client", {}).get("loginFlows") or [])
        # Only its own name. With a name to choose, a tenant's client could make tokens for somebody else's program.
        audience = (metadata.get("annotations") or {}).get(AUDIENCE) == "true"
        if spec.get("realm") != realm or not (device or audience) or metadata.get("deletionTimestamp"):
            continue
        there = find("clients", "clientId", name)
        if there and device and (there.get("attributes") or {}).get(DEVICE) != "true":
            change("device grant", there, {"attributes": {DEVICE: "true"}})
        if there and audience and not any(mapper["name"] == AUDIENCE for mapper in there.get("protocolMappers") or []):
            add(f"client {name}: its name as an audience", "POST", f"/clients/{there['id']}/protocol-mappers/models", {
                "name": AUDIENCE, "protocol": "openid-connect", "protocolMapper": "oidc-audience-mapper",
                "config": {"included.client.audience": name, "access.token.claim": "true", "id.token.claim": "false"}})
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
