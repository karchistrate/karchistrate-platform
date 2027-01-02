"""Tests of reconciler.py against a Keycloak in memory: python3 -m unittest discover -s tests   (from products/keycloak/realm-reconciler)

They prove: the first pass adds everything, the second changes nothing, nothing but the shared scope's roles is ever taken away, a
change of a client has only the field that is missing, and no client gets roles that aren't for it.
"""
import copy
import io
import json
import os
import sys
import unittest
import urllib.error
import urllib.parse

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import reconciler as rr  # noqa: E402

IMPORT = {"metadata": {"name": "platform-realm"}, "spec": {"realm": {
    "realm": "platform",
    "roles": {"realm": [{"name": "viewer", "description": "Sees"}, {"name": "editor"}]},
    "groups": [{"name": "plain"}, {"name": "editors", "realmRoles": ["viewer", "editor"]}],
    "clients": [{"clientId": "argocd", "redirectUris": ["https://new/cb"], "webOrigins": ["https://new"]}],
    "users": [{"username": "platform-admin", "groups": ["/editors"]}, {"username": "nobody", "groups": ["/editors"]},
              {"username": "service-account-realm-reconciler", "serviceAccountClientId": "realm-reconciler"}]}}}


def content(name, tenant=None, **data):
    return {"metadata": {"name": name, "labels": {rr.TENANT: tenant} if tenant else {}}, "data": {"realm.json": json.dumps(data)}}


TENANT = content("tenant-acme-realm", "acme", roles=[{"name": "acme-reader"}, {"name": "polaris-acme-sink"}],
                 groups=[{"name": "acme-readers", "realmRoles": ["acme-reader"]}], clients=["acme-"])
PLATFORM = content("platform-clients", clients=[{"clientId": "cli", "roles": ["viewer"], "audiences": ["gateway"], "tenantRoles": True},
                                                {"clientId": "cli-2", "roles": ["editor"], "tokenExchange": True}, {"clientId": "late", "roles": ["not-here"]}])


def client(name, flows, realm="platform", account=None, **metadata):
    return {"metadata": {"name": name, **metadata}, "spec": {"realm": realm, "client": {"loginFlows": flows, "serviceAccountRoles": account}}}


class FakeKeycloak:
    """What the reconciler uses of the Admin API."""

    def __init__(self):
        self.calls, self.refuse = [], {}
        self.roles = {"viewer": {"id": "r-viewer", "name": "viewer"}}
        self.groups = {"by-hand": {"viewer"}, "editors": {"viewer", "extra"}}
        self.scope = {"extra", "viewer"}
        self.client_roles = {}
        self.clients = [{"id": "c1", "clientId": "argocd", "redirectUris": ["https://old/cb"], "webOrigins": [], "attributes": {}},
                        {"id": "c2", "clientId": "cli", "redirectUris": [], "attributes": {"other": "kept"}},
                        {"id": "c3", "clientId": "cli-2", "attributes": {}}]
        self.member = set()

    def state(self):
        return copy.deepcopy((self.roles, self.groups, self.scope, self.clients, self.client_roles, self.member))

    def call(self, method, path, body=None):
        url = urllib.parse.urlparse(path)
        query, part = {key: value[0] for key, value in urllib.parse.parse_qs(url.query).items()}, url.path.strip("/").split("/")
        if method != "GET":
            self.calls.append((method, path, body))
            if method not in ("POST", "PUT") and (method, path) != ("DELETE", "/client-scopes/s1/scope-mappings/realm"):
                raise AssertionError(f"{method} {path}: it only adds")
            if path in self.refuse:
                raise urllib.error.HTTPError(path, self.refuse[path], "no", {}, io.BytesIO(b"no"))
        named = lambda names: [{"name": name} for name in sorted(names)]
        match (method, *part):
            case ("GET", "roles"):
                return list(self.roles.values())
            case ("GET", "roles", name):
                return self.roles[name]
            case ("POST", "roles"):
                self.roles[body["name"]] = {"id": f"r-{body['name']}", "name": body["name"]}
            case ("GET", "groups"):
                return [{"id": f"g-{name}", "name": name} for name in self.groups]
            case ("POST", "groups"):
                self.groups[body["name"]] = set()
            case ("GET", "groups", group, "role-mappings", "realm"):
                return named(self.groups[group[2:]])
            case ("POST", "groups", group, "role-mappings", "realm"):
                self.groups[group[2:]] |= {role["name"] for role in body}
            case ("GET", "client-scopes"):
                return [{"id": "s0", "name": "roles"}, {"id": "s1", "name": "microprofile-jwt"}]
            case ("GET", "client-scopes", "s1", "scope-mappings", "realm"):
                return named(self.scope)
            case ("DELETE", "client-scopes", "s1", "scope-mappings", "realm"):
                self.scope -= {role["name"] for role in body}
            case ("GET", "clients", uid, "scope-mappings", "realm"):
                return named(self.client_roles.get(uid, set()))
            case ("POST", "clients", uid, "scope-mappings", "realm"):
                self.client_roles.setdefault(uid, set()).update(role["name"] for role in body)
            case ("GET", "clients"):  # like Keycloak with search=true: also names that only begin like this
                return [item for item in reversed(self.clients) if item["clientId"].startswith(query["clientId"])]
            case ("PUT", "clients", uid):
                there = next(item for item in self.clients if item["id"] == uid)
                there.update({key: value for key, value in body.items() if key != "attributes"})
                there["attributes"].update(body.get("attributes", {}))
            case ("POST", "clients", uid, "protocol-mappers", "models"):
                next(item for item in self.clients if item["id"] == uid).setdefault("protocolMappers", []).append(body)
            case ("GET", "users"):
                return [{"id": "u1", "username": "platform-admin"}] if query["username"] == "platform-admin" else []
            case ("GET", "users", "u1", "groups"):
                return named(self.member)
            case ("PUT", "users", "u1", "groups", group):
                self.member.add(group[2:])
            case _:
                raise AssertionError(f"unexpected: {method} {path}")
        return None


class Reconcile(unittest.TestCase):
    def setUp(self):
        self.keycloak = FakeKeycloak()

    def run_pass(self, contents=(TENANT, PLATFORM), clients=(client("cli", ["DEVICE"]), client("web", ["DEVICE"]), client("cli-2", ["STANDARD"]))):
        self.keycloak.calls, log = [], []
        found, problems = rr.wanted([IMPORT], list(contents), "platform")
        return problems + rr.reconcile(self.keycloak, found, list(clients), "platform", log.append), log

    def test_first_pass_adds_and_second_changes_nothing(self):
        problems, log = self.run_pass()
        self.assertEqual(problems, [])
        self.assertTrue(log)
        kc = self.keycloak
        self.assertEqual(set(kc.roles), {"viewer", "editor", "acme-reader", "polaris-acme-sink"})
        self.assertEqual(kc.groups["editors"], {"viewer", "editor", "extra"})
        self.assertEqual(kc.groups["acme-readers"], {"acme-reader"})
        self.assertEqual(kc.client_roles, {"c2": {"viewer", "acme-reader"}, "c3": {"editor"}})
        self.assertEqual(kc.scope, set())
        self.assertEqual(kc.member, {"editors"})
        before = kc.state()
        self.assertEqual(self.run_pass(), ([], []))
        self.assertEqual(kc.calls, [])
        self.assertEqual(kc.state(), before)

    def test_nothing_is_taken_away(self):
        self.run_pass()
        kc = self.keycloak
        kc.client_roles["c1"] = {"viewer"}
        self.assertEqual(kc.groups["by-hand"], {"viewer"})
        self.assertEqual(kc.clients[0]["redirectUris"], ["https://old/cb", "https://new/cb"])
        before = kc.state()
        self.run_pass(contents=(), clients=())  # the tenant and the clients are gone from Git
        self.assertEqual(kc.state(), before)

    def test_a_change_of_a_client_has_only_what_is_missing(self):
        self.run_pass()
        bodies = [body for method, path, body in self.keycloak.calls if path == "/clients/c2"]
        self.assertEqual(bodies, [{"clientId": "cli", "attributes": {rr.DEVICE: "true"}}])
        self.assertEqual(self.keycloak.clients[1]["attributes"], {"other": "kept", rr.DEVICE: "true"})

    def test_authorization_services_stay_on(self):
        self.keycloak.clients[1]["authorizationServicesEnabled"] = True
        self.run_pass()
        bodies = [body for method, path, body in self.keycloak.calls if path == "/clients/c2"]
        self.assertEqual(bodies, [{"clientId": "cli", "authorizationServicesEnabled": True, "attributes": {rr.DEVICE: "true"}}])

    def test_a_client_of_the_import_that_is_missing_is_a_problem(self):
        self.keycloak.clients = [item for item in self.keycloak.clients if item["clientId"] != "argocd"]
        problems, _ = self.run_pass()
        self.assertEqual(len(problems), 1)
        self.assertIn("doesn't have the client argocd", problems[0])
        self.assertIn("acme-reader", self.keycloak.roles)  # the rest still runs

    def test_a_late_client_is_no_problem_and_is_never_created(self):
        problems, _ = self.run_pass(clients=[client("late", ["DEVICE"])])
        self.assertEqual(problems, [])
        self.keycloak.clients.append({"id": "c9", "clientId": "late"})  # without attributes
        self.keycloak.clients[-1]["attributes"] = {}
        self.run_pass(clients=[client("late", ["DEVICE"])])
        self.assertEqual(self.keycloak.clients[-1]["attributes"], {rr.DEVICE: "true"})

    def test_only_device_clients_of_this_realm(self):
        self.run_pass(clients=[client("cli", ["DEVICE"], realm="other"), client("cli", ["STANDARD"]), client("cli", None), client("cli", ["DEVICE"], deletionTimestamp="x")])
        self.assertEqual(self.keycloak.clients[1]["attributes"], {"other": "kept"})

    def test_a_client_that_asks_gets_its_own_name_as_audience_once(self):
        asks = client("cli", ["STANDARD"], annotations={rr.AUDIENCE: "true"})
        self.keycloak.clients[1]["protocolMappers"] = [{"name": "by-hand"}]
        self.run_pass(contents=(TENANT,), clients=[asks])
        mappers = self.keycloak.clients[1]["protocolMappers"]
        self.assertEqual([mapper["name"] for mapper in mappers], ["by-hand", rr.AUDIENCE])
        self.assertEqual(mappers[1]["config"]["included.client.audience"], "cli")
        self.assertEqual(self.keycloak.clients[1]["attributes"], {"other": "kept"})  # and no device grant
        self.assertEqual(self.run_pass(contents=(TENANT,), clients=[asks]), ([], []))
        self.assertEqual(self.keycloak.calls, [])

    def test_no_audience_without_the_annotation_and_none_with_a_name(self):
        for annotations in ({}, {rr.AUDIENCE: "false"}, {rr.AUDIENCE: "argocd"}):
            self.run_pass(contents=(), clients=[client("cli", ["DEVICE"], annotations=annotations), client("cli-2", ["STANDARD"], annotations=annotations)])
        self.run_pass(contents=(), clients=[client("cli", ["STANDARD"], realm="other", annotations={rr.AUDIENCE: "true"})])
        self.assertFalse([item for item in self.keycloak.clients if item.get("protocolMappers")])

    def test_a_tenant_gets_no_role_of_the_platform(self):
        for data in ({"roles": [{"name": "editor"}]}, {"groups": [{"name": "acme-x", "realmRoles": ["editor"]}]}):
            problems, _ = self.run_pass(contents=[content("tenant-acme-realm", "acme", **data)])
            self.assertEqual(len(problems), 1, data)
            self.assertIn("aren't its own", problems[0])
            self.assertNotIn("acme-x", self.keycloak.groups)

    def test_a_tenant_has_prefixes_and_not_what_the_platform_has(self):
        for clients in ([{"clientId": "acme-web", "roles": ["editor"]}], [""], "acme-", 1):
            problems, _ = self.run_pass(contents=[content("tenant-acme-realm", "acme", clients=clients)], clients=[client("acme-web", ["STANDARD"])])
            self.assertEqual(len(problems), 1, clients)
            self.assertEqual(self.keycloak.client_roles, {})

    def with_clients(self, *names):
        for name in names:
            self.keycloak.clients.append({"id": name, "clientId": name, "attributes": {}})

    def test_a_tenants_client_has_only_the_tenants_roles(self):
        self.with_clients("acme-web", "other-web")
        self.run_pass(clients=[client("acme-web", ["STANDARD"], account=["editor"]), client("other-web", ["STANDARD", "SERVICE_ACCOUNT"], account=["editor"])])
        self.assertEqual(self.keycloak.client_roles, {"c2": {"viewer", "acme-reader"}, "c3": {"editor"}, "acme-web": {"acme-reader"}})
        self.assertFalse([item for item in self.keycloak.clients if item["id"].endswith("-web") and item.get("protocolMappers")])

    def test_a_client_only_for_its_account_has_the_roles_of_the_account(self):
        self.with_clients("acme-sink", "data")
        self.run_pass(clients=[client("acme-sink", ["SERVICE_ACCOUNT"], account=["polaris-acme-sink"]), client("data", ["SERVICE_ACCOUNT"], account=["editor", "nobody-made-it"])])
        self.assertEqual(self.keycloak.client_roles["acme-sink"], {"acme-reader", "polaris-acme-sink"})
        self.assertEqual(self.keycloak.client_roles["data"], {"editor"})
        audiences = {item["clientId"]: [mapper["config"]["included.client.audience"] for mapper in item.get("protocolMappers", [])] for item in self.keycloak.clients}
        self.assertEqual((audiences["acme-sink"], audiences["data"]), (["polaris"], []))

    def test_audiences_and_the_exchange_are_only_for_the_client_that_has_them(self):
        self.run_pass()
        kc = self.keycloak
        self.assertEqual([mapper["config"] for mapper in kc.clients[1]["protocolMappers"]],
                         [{"included.client.audience": "gateway", "access.token.claim": "true", "id.token.claim": "false"}])
        self.assertEqual([item["attributes"].get(rr.EXCHANGE) for item in kc.clients], [None, None, "true"])
        kc.clients[1]["attributes"] = {}  # the operator writes the client again, without what this loop added
        kc.clients[1]["protocolMappers"] = []
        self.assertTrue(self.run_pass()[1])
        self.assertEqual(len(kc.clients[1]["protocolMappers"]), 1)

    def test_the_shared_scope_keeps_its_roles_until_every_client_has_its_own(self):
        self.keycloak.refuse = {"/clients/c3/scope-mappings/realm": 403}
        problems, _ = self.run_pass()
        self.assertEqual(len(problems), 1)
        self.assertEqual(self.keycloak.scope, {"extra", "viewer"})
        self.keycloak.refuse = {}
        problems, log = self.run_pass()
        self.assertEqual((problems, self.keycloak.scope), ([], set()))
        self.assertIn("- extra, viewer: not in everybody's tokens any more", log[-1])
        self.keycloak.scope = {"editor"}  # by hand, in the console
        self.run_pass()
        self.assertEqual(self.keycloak.scope, set())

    def test_a_tenants_mistake_does_not_keep_the_shared_scope_open(self):
        self.with_clients("acme-sink")
        broken = content("tenant-globex-realm", "globex", roles=[{"name": "editor"}])
        problems, _ = self.run_pass(contents=[PLATFORM, broken], clients=[client("acme-sink", ["SERVICE_ACCOUNT"], account=["polaris-nobody-made-it"])])
        self.assertEqual(len(problems), 1)
        self.assertEqual(self.keycloak.scope, set())

    def test_a_role_of_a_client_that_nothing_creates_is_a_problem(self):
        self.with_clients("late")
        problems, _ = self.run_pass()
        self.assertEqual(problems, ["ConfigMap platform-clients: the client late uses the realm role not-here, which nothing creates"])

    def test_scope_mappings_of_the_import_are_a_problem(self):
        old = copy.deepcopy(IMPORT)
        old["spec"]["realm"]["scopeMappings"] = [{"clientScope": "microprofile-jwt", "roles": ["viewer"]}]
        self.assertIn("clients.yaml", rr.wanted([old], [], "platform")[1][0])

    def test_a_broken_configmap_stops_only_itself(self):
        problems, _ = self.run_pass(contents=[{"metadata": {"name": "broken"}, "data": {"realm.json": "{"}}, {"metadata": {"name": "empty"}}, TENANT])
        self.assertEqual(len(problems), 2)
        self.assertIn("acme-reader", self.keycloak.roles)

    def test_a_refusal_is_a_problem_and_a_conflict_is_not(self):
        self.keycloak.refuse = {"/groups": 403}
        problems, _ = self.run_pass()
        self.assertTrue(any("group plain: HTTP 403" in problem for problem in problems))
        self.assertEqual(self.keycloak.clients[1]["attributes"][rr.DEVICE], "true")  # the rest still runs
        self.keycloak = FakeKeycloak()
        self.keycloak.refuse = {"/groups/g-editors/role-mappings/realm": 409}
        self.assertEqual(self.run_pass()[0], [])

    def test_another_realm_is_ignored(self):
        self.assertEqual(rr.wanted([IMPORT], [], "other"), ([], []))


if __name__ == "__main__":
    unittest.main()
