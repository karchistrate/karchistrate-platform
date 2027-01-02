"""Tests of reconciler.py against a Keycloak in memory: python3 -m unittest discover -s tests   (from products/keycloak/realm-reconciler)

They prove: the first pass adds everything, the second changes nothing, nothing is ever taken away, and a change of a client has
only the field that is missing.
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
    "scopeMappings": [{"clientScope": "microprofile-jwt", "roles": ["viewer", "editor"]}],
    "clients": [{"clientId": "argocd", "redirectUris": ["https://new/cb"], "webOrigins": ["https://new"]}],
    "users": [{"username": "platform-admin", "groups": ["/editors"]}, {"username": "nobody", "groups": ["/editors"]},
              {"username": "service-account-realm-reconciler", "serviceAccountClientId": "realm-reconciler"}]}}}


def content(name, **data):
    return {"metadata": {"name": name}, "data": {"realm.json": json.dumps(data)}}


TENANT = content("tenant-acme-realm", roles=[{"name": "acme-reader"}], groups=[{"name": "acme-readers", "realmRoles": ["acme-reader"]}],
                 scopeMappings=[{"clientScope": "microprofile-jwt", "roles": ["acme-reader"]}])


def client(name, flows, realm="platform", **metadata):
    return {"metadata": {"name": name, **metadata}, "spec": {"realm": realm, "client": {"loginFlows": flows}}}


class FakeKeycloak:
    """What the reconciler uses of the Admin API."""

    def __init__(self):
        self.calls, self.refuse = [], {}
        self.roles = {"viewer": {"id": "r-viewer", "name": "viewer"}}
        self.groups = {"by-hand": {"viewer"}, "editors": {"viewer", "extra"}}
        self.scope = {"extra"}
        self.clients = [{"id": "c1", "clientId": "argocd", "redirectUris": ["https://old/cb"], "webOrigins": [], "attributes": {}},
                        {"id": "c2", "clientId": "cli", "redirectUris": [], "attributes": {"other": "kept"}},
                        {"id": "c3", "clientId": "cli-2", "attributes": {}}]
        self.member = set()

    def state(self):
        return copy.deepcopy((self.roles, self.groups, self.scope, self.clients, self.member))

    def call(self, method, path, body=None):
        url = urllib.parse.urlparse(path)
        query, part = {key: value[0] for key, value in urllib.parse.parse_qs(url.query).items()}, url.path.strip("/").split("/")
        if method != "GET":
            self.calls.append((method, path, body))
            if method not in ("POST", "PUT"):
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
                return [{"id": "s1", "name": "microprofile-jwt"}]
            case ("GET", "client-scopes", "s1", "scope-mappings", "realm"):
                return named(self.scope)
            case ("POST", "client-scopes", "s1", "scope-mappings", "realm"):
                self.scope |= {role["name"] for role in body}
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

    def run_pass(self, contents=(TENANT,), clients=(client("cli", ["DEVICE"]), client("web", ["DEVICE"]), client("cli-2", ["STANDARD"]))):
        self.keycloak.calls, log = [], []
        found, problems = rr.wanted([IMPORT], list(contents), "platform")
        return problems + rr.reconcile(self.keycloak, found, list(clients), "platform", log.append), log

    def test_first_pass_adds_and_second_changes_nothing(self):
        problems, log = self.run_pass()
        self.assertEqual(problems, [])
        self.assertTrue(log)
        kc = self.keycloak
        self.assertEqual(set(kc.roles), {"viewer", "editor", "acme-reader"})
        self.assertEqual(kc.groups["editors"], {"viewer", "editor", "extra"})
        self.assertEqual(kc.groups["acme-readers"], {"acme-reader"})
        self.assertEqual(kc.scope, {"extra", "viewer", "editor", "acme-reader"})
        self.assertEqual(kc.member, {"editors"})
        before = kc.state()
        self.assertEqual(self.run_pass(), ([], []))
        self.assertEqual(kc.calls, [])
        self.assertEqual(kc.state(), before)

    def test_nothing_is_taken_away(self):
        self.run_pass()
        kc = self.keycloak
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
        self.run_pass(clients=[asks])
        mappers = self.keycloak.clients[1]["protocolMappers"]
        self.assertEqual([mapper["name"] for mapper in mappers], ["by-hand", rr.AUDIENCE])
        self.assertEqual(mappers[1]["config"]["included.client.audience"], "cli")
        self.assertEqual(self.keycloak.clients[1]["attributes"], {"other": "kept"})  # and no device grant
        self.assertEqual(self.run_pass(clients=[asks]), ([], []))
        self.assertEqual(self.keycloak.calls, [])

    def test_no_audience_without_the_annotation_and_none_with_a_name(self):
        for annotations in ({}, {rr.AUDIENCE: "false"}, {rr.AUDIENCE: "argocd"}):
            self.run_pass(clients=[client("cli", ["DEVICE"], annotations=annotations), client("cli-2", ["STANDARD"], annotations=annotations)])
        self.run_pass(clients=[client("cli", ["STANDARD"], realm="other", annotations={rr.AUDIENCE: "true"})])
        self.assertFalse([item for item in self.keycloak.clients if item.get("protocolMappers")])

    def test_a_tenant_gets_no_role_of_the_platform(self):
        for data in ({"roles": [{"name": "editor"}]}, {"groups": [{"name": "acme-x", "realmRoles": ["editor"]}]},
                     {"scopeMappings": [{"clientScope": "microprofile-jwt", "roles": ["realm-thing"]}]}):
            problems, _ = self.run_pass(contents=[content("tenant-acme-realm", **data)])
            self.assertEqual(len(problems), 1, data)
            self.assertIn("aren't its own", problems[0])
            self.assertNotIn("acme-x", self.keycloak.groups)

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
