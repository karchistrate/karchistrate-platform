#!/usr/bin/env python3
"""Check tenant documents: what a team or repo may use of an installation (docs/adr/0014).

  check-tenants.py <environment> <folder>
      <folder>/<tenant>/tenant.yaml, for example dev ../karchistrate-configuration/dev/tenants
  check-tenants.py test
      The examples in infrastructure/schemas/v1alpha1/examples: <environment>/tenants has to pass, and each file in
      invalid/ has to fail for the one reason in its line `# expect:`
  check-tenants.py contract
      What the last tag of the contract (contract-*) allowed is allowed still: its examples pass, and no kind is gone. If the
      schema or the kinds changed since, infrastructure/charts/platform-tenant/files/contract.yaml has a new version

It checks each document against the JSON Schema, and what a schema can't say: names within the tenant's own
prefixes, no prefix of another tenant, and none that the platform uses itself. The same for the tenant's name: its
Applications are <tenant>-<unit>, next to kind-kafka-topics and tenant-<tenant>-base.

Needs helm, which validates the schema, and yq, like deploy-argo-cd.sh. CI runs the last two (.github/workflows/tenants.yml).
`contract` also needs git, with the tags.
"""
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
SCHEMA = f"{ROOT}/infrastructure/schemas/v1alpha1/tenant.json"
EXAMPLES = f"{ROOT}/infrastructure/schemas/v1alpha1/examples"
KINDS = f"{ROOT}/infrastructure/charts/platform-tenant/files/kinds.yaml"
CONTRACT = f"{ROOT}/infrastructure/charts/platform-tenant/files/contract.yaml"
# A client gets into Kafka with its own name, so for Kafka a client and a user of the same name are one.
SAME_NAMES = {"kafka.users": ("kafka.users", "keycloak.clients"), "keycloak.clients": ("keycloak.clients", "kafka.users")}
# Not the name of a product, a namespace or a host today, but the platform's all the same.
RESERVED = {"default", "karchistrate", "kube", "openshift", "platform", "tenant"}
# The realm role with which the platform's own ClickHouse reads the catalogs that a tenant's Grafana shows.
POLARIS_CLICKHOUSE = "polaris-clickhouse"
# What the names of Applications begin with that aren't a tenant's: the platform's, and the examples of karchistrate-workloads.
APPLICATIONS = {"kind", "dev", "prod", "tenant", "ex"}


def platform_names():
    """The products, their namespaces, the first label of their hostnames, and what they have in Keycloak."""
    names = set(RESERVED)
    for folder in glob.glob(f"{ROOT}/infrastructure/environments/*/*/") + glob.glob(f"{ROOT}/infrastructure/products/*/"):
        names.add(os.path.basename(os.path.dirname(folder)))
    for path in glob.glob(f"{ROOT}/infrastructure/environments/**/*.yaml", recursive=True):
        with open(path, encoding="utf-8") as file:
            text = file.read()
        names |= set(re.findall(r"([a-z0-9-]+)(?:\.[a-z0-9-]+)*\.\$\{settings\.domain\}", text))
        names |= set(re.findall(r"^kind: (?:KeycloakOIDCClient|ExternalSecret)\nmetadata:\n(?:  .*\n)*?  name: ([a-z0-9-]+)$", text, re.M))
        if os.path.basename(path) == "realm-import.yaml":  # the realm roles, groups and clients
            names |= set(re.findall(r"^ +- (?:name|clientId): ([a-z0-9-]+)$", text, re.M))
        names |= set(re.findall(r"^kind: Namespace\nmetadata:\n(?:  .*\n)*?  name: ([a-z0-9-]+)$", text, re.M))
    # The realm role polaris-<name> is the principal role <name> in Polaris.
    return names | {name.removeprefix("polaris-") for name in names}


def read(path):
    """The document, and the problems that keep it from being read."""
    out = subprocess.run(["yq", "-o", "json", "-I", "0", ".", path], capture_output=True, text=True, check=False)
    if out.returncode:
        return None, [out.stderr.strip()]
    problems = []

    def pairs(items):
        keys = [key for key, _ in items]
        problems.extend(f"the key '{key}' is there twice, and the last one would win" for key in sorted({key for key in keys if keys.count(key) > 1}))
        # Helm would leave it out before it looks at the schema.
        problems.extend(f"the key '{key}' has no value" for key, value in items if value is None)
        return dict(items)

    documents = [json.loads(line, object_pairs_hook=pairs) for line in out.stdout.splitlines() if line.strip()]
    if len(documents) != 1 or not isinstance(documents[0], dict):
        return None, ["a file has exactly one document"]
    return documents[0], problems


def schema(document, chart):
    """Helm validates the values of a chart against its values.schema.json, so the document is the values."""
    with open(f"{chart}/values.json", "w", encoding="utf-8") as file:
        json.dump(document, file)
    out = subprocess.run(["helm", "template", "tenant", chart, "-f", f"{chart}/values.json"], capture_output=True, text=True, check=False)
    if not out.returncode:
        return []
    lines = [line for line in out.stderr.splitlines() if line.lstrip().startswith("- at ")]
    if not lines:
        return [out.stderr.strip()]
    depth = [len(line) - len(line.lstrip()) for line in lines] + [0]
    return [line.strip().removeprefix("- ") for i, line in enumerate(lines) if depth[i + 1] <= depth[i]]


def prefixes(grants):
    """{grant: its prefixes}. A name without a * at the end is only itself."""
    return {
        "namespaces": grants["namespaces"]["prefixes"],
        "kafka.prefixes": grants.get("kafka", {}).get("prefixes", []),
        "kafka.users": grants.get("kafka", {}).get("users", []),
        "opensearch.indexPatterns": [p.removesuffix("*") for p in grants.get("opensearch", {}).get("indexPatterns", [])],
        "keycloak.clients": grants.get("keycloak", {}).get("clients", []),
        "gateway.hostnames": [h.removesuffix("*") for h in grants.get("gateway", {}).get("hostnames", [])],
    }


def twice(names):
    return sorted({name for name in names if names.count(name) > 1})


def overlap(one, other):
    """Prefixes end with a separator; anything else is one name."""
    return one == other or (one[-1] in "-." and other.startswith(one)) or (other[-1] in "-." and one.startswith(other))


def keycloak(tenant, grant, namespaces, platform):
    """Roles, groups and secrets of the tenant's own."""
    roles = [role["name"] for role in grant.get("roles", [])]
    groups = [group["name"] for group in grant.get("groups", [])]
    secrets = [secret["name"] for secret in grant.get("clientSecrets", [])]
    for field, found in (("roles", roles), ("groups", groups), ("clientSecrets", secrets)):
        for name in twice(found):
            yield f"keycloak.{field}: {name} is there twice"
    for field, found in (("roles", roles), ("groups", groups)):
        for name in found:
            if not name.startswith(tuple(grant["clients"])):
                yield f"keycloak.{field}: {name} doesn't begin with a prefix of keycloak.clients ({', '.join(grant['clients'])})"
    for group in grant.get("groups", []):
        for role in group["roles"]:
            if role not in roles:
                yield f"keycloak.groups: {group['name']} has the role {role}, which isn't one of keycloak.roles. Groups with roles of the platform are the platform's"
    # They are in the namespace of all clients as <tenant>-<name>, next to the platform's own secrets.
    # Also without clientSecrets: the policy lets every client of the tenant name a secret <tenant>-*.
    taken = sorted(name for name in platform if grant and (name == tenant or name.startswith(f"{tenant}-")))
    if taken:
        yield f"keycloak: the tenant's secrets there begin with {tenant}-, which belongs to the platform ({', '.join(taken[:3])})"
    for secret in grant.get("clientSecrets", []):
        for namespace in secret["namespaces"]:
            if namespace not in namespaces:
                yield f"keycloak.clientSecrets: {secret['name']} is for {namespace}, which isn't a namespace of the tenant"


def identities(grant):
    return grant.get("readWrite", []) + grant.get("read", [])


def polaris_roles(grants):
    """The realm roles with which the clients of the grant `polaris` sign in. The platform makes them, one for each client."""
    return {f"polaris-{client}" for catalog in grants.get("polaris", {}).get("catalogs", []) for client in identities(catalog)}


def sql_name(name):
    """Names in ClickHouse have _ for -, so that nobody has to quote them."""
    return name.replace("-", "_")


def lake_database(catalog):
    """The database in ClickHouse through which a tenant's Grafana reads a catalog (charts/platform-tenant/templates/_clickhouse.tpl)."""
    return f"{sql_name(catalog)}_lake"


def data(grants, own, names):
    """opensearch, polaris, clickhouse and grafana: whose names, and for whom (docs/adr/0017)."""
    closed = {item["name"]: "is an approval gate" if "gate" in item else "runs agents" for item in grants["namespaces"]["names"]
              if "gate" in item or "agents" in item.get("runs", [])}

    def outside(what, found):
        for identity in dict.fromkeys(found):
            namespace = identity.split("/")[0]
            if namespace not in names:
                yield f"{what}: {identity} isn't in a namespace of the tenant"
            elif namespace in closed:
                yield f"{what}: {identity} can't connect, because {namespace} {closed[namespace]}"

    yield from outside("opensearch", identities(grants.get("opensearch", {})))

    clients = grants.get("keycloak", {}).get("clients", [])
    catalogs = grants.get("polaris", {}).get("catalogs", [])
    for name in twice([catalog["name"] for catalog in catalogs]):
        yield f"polaris.catalogs: {name} is there twice"
    for catalog in catalogs:
        if not catalog["name"].startswith(tuple(own)):
            yield f"polaris.catalogs: {catalog['name']} doesn't begin with a prefix of the tenant ({', '.join(own)})"
        for client in identities(catalog):
            if not client.startswith(tuple(clients)):
                yield f"polaris.catalogs: {catalog['name']} is for the client {client}, which doesn't begin with a prefix of keycloak.clients ({', '.join(clients) or 'the tenant has none'})"
        for client in sorted(set(catalog.get("readWrite", [])) & set(catalog.get("read", []))):
            yield f"polaris.catalogs: {catalog['name']} has {client} in readWrite and in read. readWrite includes read"

    databases = grants.get("clickhouse", {}).get("databases", [])
    for name in twice([database["name"] for database in databases]):
        yield f"clickhouse.databases: {name} is there twice"
    users = {}
    for database in databases:
        if not database["name"].startswith(tuple(sql_name(prefix) for prefix in own)):
            yield f"clickhouse.databases: {database['name']} doesn't begin with a prefix of the tenant, with _ for - ({', '.join(sql_name(prefix) for prefix in own)})"
        for identity in identities(database):
            users.setdefault(sql_name(identity.replace("/", "-")), set()).add(identity)
        for identity in sorted(set(database.get("readWrite", [])) & set(database.get("read", []))):
            yield f"clickhouse.databases: {database['name']} has {identity} in readWrite and in read. readWrite includes read"
    yield from outside("clickhouse.databases", [identity for database in databases for identity in identities(database)])
    for name, found in sorted(users.items()):
        if len(found) > 1:
            yield f"clickhouse.databases: {' and '.join(sorted(found))} would be the same SQL user, {name}. Give one of them another name"

    roles = grants.get("grafana", {}).get("roles", [])
    if not roles:
        return
    if not databases and not catalogs:
        yield "grafana: the tenant has no clickhouse.databases and no polaris.catalogs, so there is nothing that it could show"
    for catalog in catalogs:
        if lake_database(catalog["name"]) in [database["name"] for database in databases]:
            yield f"clickhouse.databases: {lake_database(catalog['name'])} is the name under which Grafana reads the catalog {catalog['name']}. Use another one"
    groups = grants.get("keycloak", {}).get("groups", [])
    for role in roles:
        if not role.startswith(tuple(clients)):
            yield f"grafana.roles: {role} doesn't begin with a prefix of keycloak.clients ({', '.join(clients) or 'the tenant has none'})"
        elif role not in [own_role["name"] for own_role in grants["keycloak"].get("roles", [])]:
            yield f"grafana.roles: {role} isn't one of keycloak.roles, so nobody could have it"
        elif not any(role in group["roles"] for group in groups):
            yield f"grafana.roles: {role} is in none of keycloak.groups, so nobody would get in"


def secrets(tenant, grants, names):
    """Whose the secrets from outside are, and that no two of the platform's copies have the same name (docs/adr/0018)."""
    own = [secret["name"] for secret in grants.get("secrets", [])]
    for name in twice(own):
        yield f"secrets: {name} is there twice"
    for secret in grants.get("secrets", []):
        for namespace in secret["namespaces"]:
            if namespace not in names:
                yield f"secrets: {secret['name']} is for {namespace}, which isn't a namespace of the tenant"
    # Each copy is <tenant>-<name>: in the tenant's namespaces, and those of clientSecrets also in `keycloak`.
    others = {secret["name"]: "keycloak.clientSecrets" for secret in grants.get("keycloak", {}).get("clientSecrets", [])}
    others |= {f"clickhouse-{identity.split('/')[1]}": "an SQL user of clickhouse.databases"
               for database in grants.get("clickhouse", {}).get("databases", []) for identity in identities(database)}
    for name in sorted(set(own) & set(others)):
        yield f"secrets: {name} would be the Secret {tenant}-{name}, which {others[name]} has already. Give it another name"


def rules(document, others, platform):
    grants = document["spec"]["grants"]
    own = grants["namespaces"]["prefixes"]
    names = [item["name"] for item in grants["namespaces"]["names"]]
    tenant = document["metadata"]["name"]
    for name in sorted(APPLICATIONS):
        if overlap(f"{name}-", f"{tenant}-"):
            yield f"the tenant's name {tenant} belongs to the platform, whose Applications are {name}-..."
    for other in sorted(other["metadata"]["name"] for other in others):
        if overlap(f"{other}-", f"{tenant}-"):
            yield f"the tenant's name {tenant} overlaps with the tenant {other}: both could have an Application of the same name"
    for name in names:
        if not name.startswith(tuple(own)):
            yield f"namespace {name} doesn't begin with a prefix of the tenant ({', '.join(own)})"
    for name in twice(names):
        yield f"namespace {name} is there twice"
    for item in grants["namespaces"]["names"]:
        if "gate" in item and "runs" in item:
            yield f"the gate {item['name']} can't have runs: {', '.join(item['runs'])}, because what a platform controller runs there could approve. Use another namespace"
        access = ", ".join(item.get("access", []))
        if access and "gate" in item:
            yield f"the gate {item['name']} can't have access: {access}. Nothing runs there but what makes the requests"
        elif access and "agents" in item.get("runs", []):
            yield f"{item['name']} runs agents, which can't have access: {access}. They connect through Substrate, not from their namespace. Give it to the namespace of an MCP server"
        elif "kafka" in item.get("access", []) and "kafka" not in grants:
            yield f"{item['name']} has access to kafka, but the tenant has no grant kafka, so nothing could sign in there"
        parameters = [parameter["name"] for parameter in item.get("gate", {}).get("parameters", [])]
        for name in twice(parameters):
            yield f"the gate {item['name']} has the parameter {name} twice"
    for role in grants.get("keycloak", {}).get("realmRoles", []):
        if "approver" in role.split("-"):
            yield f"keycloak.realmRoles: {role} is for people. The service account of a client may not approve anything"
        for other in others:
            if role.startswith(tuple(other["spec"]["grants"].get("keycloak", {}).get("clients", []))):
                yield f"keycloak.realmRoles: {role} begins with a prefix of the tenant {other['metadata']['name']}, whose roles are its own"
    others_polaris = {role for other in others for role in polaris_roles(other["spec"]["grants"])} | {POLARIS_CLICKHOUSE}
    for role in sorted(set(grants.get("keycloak", {}).get("realmRoles", [])) & others_polaris):
        yield f"keycloak.realmRoles: {role} is the role of one client, with which only that one signs in to Polaris"
    yield from keycloak(tenant, grants.get("keycloak", {}), names, platform)
    yield from data(grants, own, names)
    yield from secrets(tenant, grants, names)
    # The vault of a tenant on kind is tenant-<name>-vault. No tenant can be called <name>-vault, because their names would overlap.
    vaults = {f"tenant-{other['metadata']['name']}-vault" for other in [document, *others] if "secrets" in other["spec"]["grants"]}
    for name in sorted(vaults & set(names)):
        yield f"namespace {name} is the vault with the secrets of a tenant, where no tenant may be"
    for bucket in grants.get("buckets", []):
        if not bucket["name"].startswith(tuple(own)):
            yield f"bucket {bucket['name']} doesn't begin with a prefix of the tenant ({', '.join(own)})"
        for identity in bucket.get("readWrite", []) + bucket.get("read", []) + bucket.get("databases", []):
            if identity.split("/")[0] not in names:
                yield f"bucket {bucket['name']}: {identity} isn't in a namespace of the tenant"
    # Only a database gets a pod with such an account (policy.pods), so no program could use the other grant.
    databases = {identity for bucket in grants.get("buckets", []) for identity in bucket.get("databases", [])}
    programs = {identity for entry in [*grants.get("buckets", []), grants.get("opensearch", {})] for identity in entry.get("readWrite", []) + entry.get("read", [])}
    for identity in sorted(databases & programs):
        yield f"buckets: {identity} is in databases, and also in readWrite or read. A ServiceAccount is either for a database or for programs"
    for identity in sorted(identity for identity in databases if identity.endswith("/default")):
        yield f"buckets: {identity} is the account of every pod that names none, so it can't be the one of a database"
    for grant, mine in prefixes(grants).items():
        for prefix in mine:
            taken = sorted(name for name in platform if name == prefix.rstrip("-.") or overlap(prefix, name))
            if taken:
                yield f"{grant}: {prefix} belongs to the platform ({', '.join(taken[:3])})"
            for other in others:
                found = [(theirs, where) for where in SAME_NAMES.get(grant, (grant,)) for theirs in prefixes(other["spec"]["grants"])[where] if overlap(prefix, theirs)]
                for theirs, where in found[:1]:
                    yield f"{grant}: {prefix} overlaps with {theirs}{'' if where == grant else f' ({where})'} of the tenant {other['metadata']['name']}"


def check(paths, chart, platform, neighbours=()):
    """{path: its problems} and {path: document} of those that fit the schema. neighbours: documents of other tenants."""
    problems, valid = {}, {}
    for path in paths:
        document, problems[path] = read(path)
        if document is not None and not problems[path]:
            problems[path] = schema(document, chart)
            if not problems[path]:
                valid[path] = document
    for path, document in valid.items():
        others = [other for where, other in valid.items() if where != path]
        problems[path] = list(rules(document, [*others, *neighbours], platform))
    return problems, valid


def tenants(environment, folder, chart, platform):
    paths = sorted(glob.glob(f"{folder}/*/tenant.yaml"))
    problems, valid = check(paths, chart, platform)
    for path, document in valid.items():
        if document["metadata"]["name"] != os.path.basename(os.path.dirname(path)):
            problems[path].append(f"the folder of the tenant {document['metadata']['name']} has another name")
        if document["spec"]["environment"] != environment:
            problems[path].append(f"it is for {document['spec']['environment']}, not for {environment}")
    for path in sorted(set(glob.glob(f"{folder}/**/*.y*ml", recursive=True)) - set(paths)):
        problems[path] = ["nothing reads this file, only <tenant>/tenant.yaml"]
    for path, found in problems.items():
        for problem in found:
            print(f"FAIL {path}: {problem}")
    if not any(problems.values()):
        print(f"OK   {len(paths)} tenant(s) in {folder}")
    return any(problems.values()), list(valid.values())


def test(chart, platform):
    bad, documents = False, []
    for environment in ("kind", "dev"):
        failed, valid = tenants(environment, f"{EXAMPLES}/{environment}/tenants", chart, platform)
        documents = documents or valid
        if failed or not valid:
            print(f"FAIL no valid example for {environment}")
            bad = True
    paths = sorted(glob.glob(f"{EXAMPLES}/invalid/*.yaml"))
    for path in paths:
        name = os.path.relpath(path, ROOT)
        with open(path, encoding="utf-8") as file:
            expected = re.match(r"# expect: (.+)", file.readline())
        problems = check([path], chart, platform, documents)[0][path]
        if expected and len(problems) == 1 and expected[1] in problems[0]:
            print(f"OK   {os.path.basename(path)} is refused: {problems[0]}")
        else:
            print(f"FAIL {name}: expected one problem, `{expected[1] if expected else 'no line # expect:'}`, got {problems}")
            bad = True
    if not paths:
        print("FAIL no invalid example")
        bad = True

    def tenant(name, **grants):
        return {"metadata": {"name": name}, "spec": {"grants": {"namespaces": {"prefixes": [f"{name}-"], "names": [{"name": f"{name}-shop"}]}, **grants}}}
    problems = list(rules(tenant("acme", keycloak={"clients": ["globex-"]}), [tenant("globex", kafka={"users": ["globex-"]})], platform))
    if problems == ["keycloak.clients: globex- overlaps with globex- (kafka.users) of the tenant globex"]:
        print(f"OK   a client with the name of a Kafka user is refused: {problems[0]}")
    else:
        print(f"FAIL a client with the name of a Kafka user: got {problems}")
        bad = True
    problems = list(rules(tenant("acme", keycloak={"clients": ["acme-"], "realmRoles": ["globex-admin"]}), [tenant("globex", keycloak={"clients": ["globex-"]})], platform))
    if problems == ["keycloak.realmRoles: globex-admin begins with a prefix of the tenant globex, whose roles are its own"]:
        print(f"OK   a role of another tenant is refused: {problems[0]}")
    else:
        print(f"FAIL a role of another tenant: got {problems}")
        bad = True
    problems = list(rules(tenant("keycloak", keycloak={"clients": ["acme-"]}), [], platform))
    if any(problem.startswith("keycloak: the tenant's secrets there begin with keycloak-") for problem in problems):
        print("OK   a tenant whose secrets would have names of the platform is refused, also without clientSecrets")
    else:
        print(f"FAIL a tenant whose secrets would have names of the platform: got {problems}")
        bad = True
    return bad


def contract(chart, platform):
    def git(*args):
        out = subprocess.run(["git", "-C", ROOT, *args], capture_output=True, text=True, check=False)
        return out.stdout if not out.returncode else ""

    def kinds(text):
        lists = json.loads(subprocess.run(["yq", "-o", "json", "."], input=text, capture_output=True, text=True, check=True).stdout)
        return {(where, group, kind) for where, groups in lists.items() for group, names in groups.items() for kind in names or {}}

    with open(CONTRACT, encoding="utf-8") as file:
        version = re.search(r"^version: (\S+)$", file.read(), re.M)[1]
    tag = (git("tag", "--list", "contract-*", "--merged", "HEAD", "--sort=-version:refname").split() or [""])[0]
    if not tag:
        print(f"OK   there is no tag of the contract yet. The first one will be contract-{version}")
        return False
    bad = False
    for environment in ("kind", "dev"):
        folder = f"{chart}/{tag}/{environment}"
        for path in git("ls-tree", "-r", "--name-only", tag, "--", f"infrastructure/schemas/v1alpha1/examples/{environment}/tenants").split():
            where = f"{folder}/{path.split('/tenants/', 1)[1]}"
            os.makedirs(os.path.dirname(where), exist_ok=True)
            with open(where, "w", encoding="utf-8") as file:
                file.write(git("show", f"{tag}:{path}"))
        failed, valid = tenants(environment, folder, chart, platform)
        bad |= failed or not valid
    with open(KINDS, encoding="utf-8") as file:
        gone = kinds(git("show", f"{tag}:{os.path.relpath(KINDS, ROOT)}")) - kinds(file.read())
    for item in sorted(gone):
        print(f"FAIL {' '.join(item)} was allowed in {tag}. Taking it away needs a new apiVersion (docs/adr/0014, point 12)")
        bad = True
    changed = git("diff", "--name-only", tag, "--", os.path.relpath(SCHEMA, ROOT), os.path.relpath(KINDS, ROOT)).split()
    if changed and tag == f"contract-{version}":
        print(f"FAIL {', '.join(changed)} changed since {tag}, so the contract needs a new version in {os.path.relpath(CONTRACT, ROOT)}")
        bad = True
    if not bad:
        print(f"OK   what {tag} allowed is allowed still. This is {version}")
    return bad


if __name__ == "__main__":
    if sys.argv[1:] not in (["test"], ["contract"]) and (len(sys.argv) != 3 or sys.argv[1] not in ("kind", "dev", "prod")):
        sys.exit(__doc__)
    if len(sys.argv) == 3 and not os.path.isdir(sys.argv[2]):
        sys.exit(f"{sys.argv[2]} is no folder")
    with tempfile.TemporaryDirectory() as chart_:
        os.mkdir(f"{chart_}/templates")
        shutil.copy(SCHEMA, f"{chart_}/values.schema.json")
        with open(f"{chart_}/Chart.yaml", "w", encoding="utf-8") as chart_file:
            chart_file.write("apiVersion: v2\nname: tenant\nversion: 0.0.0\n")
        names_ = platform_names()
        if len(sys.argv) == 3:
            result = tenants(sys.argv[1], sys.argv[2].rstrip("/"), chart_, names_)[0]
        else:
            result = {"test": test, "contract": contract}[sys.argv[1]](chart_, names_)
    sys.exit(1 if result else 0)
