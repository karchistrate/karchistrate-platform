"""The grant `polaris` of one tenant: its catalogs, and who may use them (docs/adr/0017).

  catalog         <name>, in the folder tenants/<name>/ of the lakehouse bucket. Its storage is that of the platform's own
                  catalog, so nothing here knows whether that is RustFS or S3
  catalog roles   tenant-writer and tenant-reader, in each of them
  principal role  <client>. Its realm role is polaris-<client>, which is in the token of that client and of no other one
  principal       service-account-<client>, as Keycloak names the client's account

Somebody whose token names a principal role that they don't have can't sign in at all. So a client keeps its principal role when
it loses a catalog, and only the catalog's role is taken away: its other catalogs go on working.

A tenant never gets CATALOG_MANAGE_CONTENT, which the platform's own writer has. It includes changes of the catalog itself, and
with them the tenant could open its catalog to the whole bucket.
"""
import json
import os
import re
import time
import urllib.parse

from common import Failed, Refused, log, request, run, wait

OWNER = "karchistrate.tenant"  # a property of everything that this makes
PLATFORM_CATALOG = "lakehouse"
CLICKHOUSE = "clickhouse"  # the principal role of ClickHouse, which reads for the tenant's Grafana
ROLES = {
    "tenant-writer": ["CATALOG_READ_PROPERTIES", "NAMESPACE_FULL_METADATA", "TABLE_FULL_METADATA", "VIEW_FULL_METADATA", "TABLE_READ_DATA", "TABLE_WRITE_DATA"],
    "tenant-reader": ["CATALOG_READ_PROPERTIES", "NAMESPACE_LIST", "NAMESPACE_READ_PROPERTIES", "TABLE_LIST", "TABLE_READ_PROPERTIES", "TABLE_READ_DATA",
                      "VIEW_LIST", "VIEW_READ_PROPERTIES"],
}


def quote(name):
    return urllib.parse.quote(name, safe="")


class Polaris:
    """Both APIs, as the root principal."""

    def __init__(self, url, realm, client, secret, send=request):
        self.url, self.realm, self.send, self.token = url.rstrip("/"), realm, send, None
        self.credentials = {"client_id": client, "client_secret": secret}

    def login(self):
        form = urllib.parse.urlencode({"grant_type": "client_credentials", "scope": "PRINCIPAL_ROLE:ALL", **self.credentials}).encode()
        answer = self.send("POST", f"{self.url}/api/catalog/v1/oauth/tokens",
                           {"Polaris-Realm": self.realm, "Content-Type": "application/x-www-form-urlencoded"}, form)
        self.token = json.loads(answer)["access_token"]

    def call(self, method, path, body=None):
        headers = {"Accept": "application/json", "Polaris-Realm": self.realm, "Authorization": f"Bearer {self.token}"}
        for attempt in range(1, 6):
            try:
                answer = self.send(method, f"{self.url}/api/{path}", headers, body)
                return json.loads(answer) if answer else {}
            except Refused as error:
                # The job of another tenant changes the same thing right now.
                if attempt == 5 or "RetryOnConcurrencyException" not in error.text:
                    raise
                time.sleep(attempt / 2)
        return None

    def manage(self, method, path, body=None):
        return self.call(method, f"management/v1/{path}", body)

    def find(self, path):
        try:
            return self.manage("GET", path)
        except Refused as error:
            if error.status != 404:
                raise
            return None

    def owned(self, what, key, tenant):
        """The names of this tenant's catalogs, principals or principal-roles."""
        return sorted(item["name"] for item in self.manage("GET", what).get(key, []) if (item.get("properties") or {}).get(OWNER) == tenant)


def storage(polaris, name):
    """Where a tenant's catalog is: the platform's storage, and in it only this folder."""
    platform = polaris.find(f"catalogs/{PLATFORM_CATALOG}")
    if not platform:
        raise Failed(f"Polaris has no catalog {PLATFORM_CATALOG} yet. The job polaris-config makes it")
    bucket = re.match(r"[a-z0-9]+://[^/]+", platform["properties"]["default-base-location"])[0]
    folder = f"{bucket}/tenants/{name}/"
    config = {key: value for key, value in platform["storageConfigInfo"].items() if key not in ("allowedLocations", "userArn") and value is not None}
    return folder, {**config, "allowedLocations": [folder]}


def ensure_catalog(polaris, tenant, name):
    folder, config = storage(polaris, name)
    there = polaris.find(f"catalogs/{quote(name)}")
    if not there:
        polaris.manage("POST", "catalogs", {"catalog": {"type": "INTERNAL", "name": name, "storageConfigInfo": config,
                                                        "properties": {"default-base-location": folder, OWNER: tenant}}})
        log(f"+ the catalog {name}, in {folder}")
        return
    if there["properties"].get(OWNER) != tenant:
        raise Failed(f"there is a catalog {name} already, and it isn't of the tenant {tenant}. Nothing of it was changed")
    if any(there["storageConfigInfo"].get(key) != value for key, value in config.items()):
        polaris.manage("PUT", f"catalogs/{quote(name)}", {"currentEntityVersion": there["entityVersion"], "storageConfigInfo": config})
        log(f"~ the storage of the catalog {name}")


def ensure_role(polaris, catalog, role):
    path = f"catalogs/{quote(catalog)}/catalog-roles"
    if not polaris.find(f"{path}/{role}"):
        polaris.manage("POST", path, {"catalogRole": {"name": role}})
    wanted = {("catalog", privilege) for privilege in ROLES[role]}
    grants = polaris.manage("GET", f"{path}/{role}/grants").get("grants", [])
    for grant in grants:
        if (grant["type"], grant["privilege"]) not in wanted:
            polaris.manage("POST", f"{path}/{role}/grants", {"grant": grant})
            log(f"- {catalog}: {role} loses {grant['privilege']}")
    for _, privilege in sorted(wanted - {(grant["type"], grant["privilege"]) for grant in grants}):
        polaris.manage("PUT", f"{path}/{role}/grants", {"grant": {"type": "catalog", "privilege": privilege}})


def ensure_client(polaris, tenant, client):
    """Its principal and its principal role. Neither can do anything by itself."""
    role = polaris.find(f"principal-roles/{quote(client)}")
    if not role:
        polaris.manage("POST", "principal-roles", {"principalRole": {"name": client, "properties": {OWNER: tenant}}})
    elif (role.get("properties") or {}).get(OWNER) != tenant:
        raise Failed(f"there is a principal role {client} already, and it isn't of the tenant {tenant}. Nothing of it was changed")
    account = f"service-account-{client}"
    if not polaris.find(f"principals/{quote(account)}"):
        # The answer has a secret of Polaris's own, which nobody gets: the client signs in with Keycloak's token.
        polaris.manage("POST", "principals", {"principal": {"name": account, "properties": {OWNER: tenant}}, "credentialRotationRequired": False})
        log(f"+ the client {client}")
    if client not in [item["name"] for item in polaris.manage("GET", f"principals/{quote(account)}/principal-roles").get("roles", [])]:
        polaris.manage("PUT", f"principals/{quote(account)}/principal-roles", {"principalRole": {"name": client}})


def assign(polaris, catalog, role, wanted):
    """Exactly these principal roles have this role of this catalog."""
    path = f"catalogs/{quote(catalog)}/catalog-roles/{role}"
    if not polaris.find(path):
        return
    there = {item["name"] for item in polaris.manage("GET", f"{path}/principal-roles").get("roles", [])}
    for name in sorted(there - wanted):
        polaris.manage("DELETE", f"principal-roles/{quote(name)}/catalog-roles/{quote(catalog)}/{role}")
        log(f"- {catalog}: {name} isn't {role} any more")
    for name in sorted(wanted - there):
        polaris.manage("PUT", f"principal-roles/{quote(name)}/catalog-roles/{quote(catalog)}", {"catalogRole": {"name": role}})
        log(f"+ {catalog}: {name} is {role}")


def connect():
    env = os.environ
    polaris = Polaris(env["POLARIS_URL"], env["POLARIS_REALM"], env["POLARIS_ROOT_CLIENT_ID"], env["POLARIS_ROOT_CLIENT_SECRET"])
    wait("signing in to Polaris", polaris.login)
    return polaris


def apply(grants, polaris=None):
    polaris, tenant = polaris or connect(), grants["tenant"]
    catalogs = {catalog["name"]: catalog for catalog in grants["catalogs"]}
    # First what goes, so that a mistake further down can't keep it.
    for name in polaris.owned("catalogs", "catalogs", tenant):
        readers = set(catalogs.get(name, {}).get("read", [])) | ({CLICKHOUSE} if name in catalogs and grants["grafana"] else set())
        for role, wanted in (("tenant-writer", set(catalogs.get(name, {}).get("readWrite", []))), ("tenant-reader", readers)):
            path = f"catalogs/{quote(name)}/catalog-roles/{role}"
            there = {item["name"] for item in polaris.manage("GET", f"{path}/principal-roles").get("roles", [])} if polaris.find(path) else set()
            assign(polaris, name, role, there & wanted)
        if name not in catalogs:
            log(f"  the catalog {name} isn't in the document. It is still there, and nobody can use it")
    for name, catalog in catalogs.items():
        ensure_catalog(polaris, tenant, name)
        for role in ROLES:
            ensure_role(polaris, name, role)
        for client in catalog.get("readWrite", []) + catalog.get("read", []):
            ensure_client(polaris, tenant, client)
        assign(polaris, name, "tenant-writer", set(catalog.get("readWrite", [])))
        if grants["grafana"] and not polaris.find(f"principal-roles/{CLICKHOUSE}"):
            raise Failed(f"Polaris has no principal role {CLICKHOUSE} yet, with which ClickHouse reads for Grafana. The job polaris-config makes it")
        assign(polaris, name, "tenant-reader", set(catalog.get("read", [])) | ({CLICKHOUSE} if grants["grafana"] else set()))


def namespaces(polaris, catalog, parent=()):
    """All of them, the innermost first."""
    query = f"?parent={quote(chr(31).join(parent))}" if parent else ""
    for name in polaris.call("GET", f"catalog/v1/{quote(catalog)}/namespaces{query}").get("namespaces", []):
        yield from namespaces(polaris, catalog, name)
        yield name


def contents(polaris, catalog):
    """(kind, namespace, name) of each table and view."""
    for namespace in namespaces(polaris, catalog):
        path = f"catalog/v1/{quote(catalog)}/namespaces/{quote(chr(31).join(namespace))}"
        for kind in ("tables", "views"):
            for item in polaris.call("GET", f"{path}/{kind}").get("identifiers", []):
                yield kind, namespace, item["name"]


def show(grants, polaris=None):
    polaris, tenant = polaris or connect(), grants["tenant"]
    for name in polaris.owned("catalogs", "catalogs", tenant):
        found = [f"{'.'.join(namespace)}.{item}" for _, namespace, item in contents(polaris, name)]
        log(f"the catalog {name} in Polaris, with {len(found)} tables and views{': ' if found else ''}{', '.join(found[:20])}{', ...' if len(found) > 20 else ''}")
    for name in polaris.owned("principal-roles", "roles", tenant):
        # clean-tenant.sh reads this line: Keycloak's role polaris-<client> goes with it, also when it isn't in the document any more.
        log(f"the client {name} in Polaris")


def delete(grants, polaris=None):
    polaris, tenant = polaris or connect(), grants["tenant"]
    for name in polaris.owned("catalogs", "catalogs", tenant):
        base = f"catalog/v1/{quote(name)}/namespaces"
        for kind, namespace, item in list(contents(polaris, name)):
            polaris.call("DELETE", f"{base}/{quote(chr(31).join(namespace))}/{kind}/{quote(item)}")
        for namespace in list(namespaces(polaris, name)):
            polaris.call("DELETE", f"{base}/{quote(chr(31).join(namespace))}")
        for role in ROLES:
            if polaris.find(f"catalogs/{quote(name)}/catalog-roles/{role}"):
                polaris.manage("DELETE", f"catalogs/{quote(name)}/catalog-roles/{role}")
        folder = polaris.manage("GET", f"catalogs/{quote(name)}")["properties"]["default-base-location"]
        polaris.manage("DELETE", f"catalogs/{quote(name)}")
        # clean-tenant.sh reads this line: Polaris leaves the files where they are.
        log(f"deleted the catalog {name}. Its files are still in {folder}")
    for what, key in (("principals", "principals"), ("principal-roles", "roles")):
        for name in polaris.owned(what, key, tenant):
            polaris.manage("DELETE", f"{what}/{quote(name)}")
            log(f"deleted {name}")


if __name__ == "__main__":
    run({"apply": apply, "list": show, "delete": delete})
