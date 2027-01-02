"""Compares clients.yaml with the realms and the clients in Git: python3 -m unittest discover -s tests   (needs yq)

A role that no client has never gets into a token, so whoever has it is refused, and a name with a mistake does nothing at all.
"""
import glob
import json
import os
import subprocess
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(f"{HERE}/../../../../..")
SERVICES = {"agentgateway", "opensearch", "polaris", "spark-connect"}
# Roles of the realm that no client of the platform has in its tokens, and why.
NOBODY = {
    "kafka-viewer": "the console of a workload, which gives it to its own client",
    "kafka-admin": "the same",
    "polaris-lakehouse-admin": "no client of the platform is for people who work in Polaris. Whoever makes one gives it the role",
}


def yaml(expression, *files):
    out = subprocess.run(["yq", "-N", "-o=json", "-I=0", expression, *files], capture_output=True, text=True, check=True).stdout
    return [json.loads(line) for line in out.splitlines() if line not in ("", "null")]


def realm_roles(env):
    return {role["name"] for role in yaml(".spec.realm.roles.realm[]", f"{ROOT}/infrastructure/environments/{env}/keycloak/manifests/realm-import.yaml")}


def has_client(path):
    with open(path, encoding="utf-8") as file:
        return "kind: KeycloakOIDCClient\n" in file.read()


def clients(env):
    files = [path for path in glob.glob(f"{ROOT}/infrastructure/environments/{env}/*/manifests/**/*.yaml", recursive=True) if has_client(path)]
    return {item["metadata"]["name"]: item["spec"]["client"] for item in yaml('select(.kind == "KeycloakOIDCClient")', *files)}


class Clients(unittest.TestCase):
    def setUp(self):
        self.entries = json.loads(yaml(".data", f"{HERE}/../clients.yaml")[0]["realm.json"])["clients"]

    def test_every_entry_is_a_client_with_which_people_sign_in(self):
        names = [entry["clientId"] for entry in self.entries]
        self.assertEqual(len(names), len(set(names)))
        kind = clients("kind")
        for entry in self.entries:
            self.assertIn(entry["clientId"], kind)
            self.assertNotEqual(kind[entry["clientId"]].get("loginFlows"), ["SERVICE_ACCOUNT"], f"{entry['clientId']}: its roles come from serviceAccountRoles")
            self.assertLessEqual(set(entry), {"clientId", "roles", "audiences", "tokenExchange", "tenantRoles"})
            self.assertLessEqual(set(entry.get("audiences", [])), SERVICES)

    def test_only_the_gateway_may_exchange_tokens(self):
        self.assertEqual([entry["clientId"] for entry in self.entries if entry.get("tokenExchange")], ["agentgateway"])

    def test_every_role_is_in_the_realm_and_has_a_client(self):
        for env in ("kind", "dev", "prod"):
            realm, there = realm_roles(env), clients(env)
            used = set()
            for entry in self.entries:
                if entry["clientId"] in there:
                    self.assertLessEqual(set(entry["roles"]), realm, f"{env}: {entry['clientId']}")
                    used |= set(entry["roles"])
            for name, client in there.items():
                if client.get("serviceAccountRoles"):
                    self.assertEqual(client["loginFlows"], ["SERVICE_ACCOUNT"], f"{env}: {name} has roles for its account, so nobody else may sign in with it")
                    used |= set(client["serviceAccountRoles"])
            self.assertEqual(realm - used - set(NOBODY), set(), f"{env}: no client has these roles. Add them to clients.yaml")


if __name__ == "__main__":
    unittest.main()
