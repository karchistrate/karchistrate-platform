#!/usr/bin/env python3
"""Check tenant documents: what a team or repo may use of an installation (docs/adr/0014).

  check-tenants.py <environment> <folder>
      <folder>/<tenant>/tenant.yaml, for example dev ../karchistrate-configuration/dev/tenants
  check-tenants.py test
      The examples in infrastructure/schemas/v1alpha1/examples: <environment>/tenants has to pass, and each file in
      invalid/ has to fail for the one reason in its line `# expect:`

It checks each document against the JSON Schema, and what a schema can't say: names within the tenant's own
prefixes, no prefix of another tenant, and none that the platform uses itself. The same for the tenant's name: its
Applications are <tenant>-<unit>, next to kind-kafka-topics and tenant-<tenant>-base.

Needs helm, which validates the schema, and yq, like deploy-argo-cd.sh. CI runs the test (.github/workflows/tenants.yml).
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
# Not the name of a product, a namespace or a host today, but the platform's all the same.
RESERVED = {"default", "karchistrate", "kube", "openshift", "platform", "tenant"}
# What the names of Applications begin with that aren't a tenant's: the platform's, and the examples of karchistrate-workloads.
APPLICATIONS = {"kind", "dev", "prod", "tenant", "ex"}


def platform_names():
    """The products, their namespaces, and the first label of their hostnames."""
    names = set(RESERVED)
    for folder in glob.glob(f"{ROOT}/infrastructure/environments/*/*/") + glob.glob(f"{ROOT}/infrastructure/products/*/"):
        names.add(os.path.basename(os.path.dirname(folder)))
    for path in glob.glob(f"{ROOT}/infrastructure/environments/**/*.yaml", recursive=True):
        with open(path, encoding="utf-8") as file:
            text = file.read()
        names |= set(re.findall(r"([a-z0-9-]+)(?:\.[a-z0-9-]+)*\.\$\{settings\.domain\}", text))
        names |= set(re.findall(r"^kind: Namespace\nmetadata:\n(?:  .*\n)*?  name: ([a-z0-9-]+)$", text, re.M))
    return names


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


def overlap(one, other):
    """Prefixes end with a separator; anything else is one name."""
    return one == other or (one[-1] in "-." and other.startswith(one)) or (other[-1] in "-." and one.startswith(other))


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
    for name in sorted({name for name in names if names.count(name) > 1}):
        yield f"namespace {name} is there twice"
    for bucket in grants.get("buckets", []):
        if not bucket["name"].startswith(tuple(own)):
            yield f"bucket {bucket['name']} doesn't begin with a prefix of the tenant ({', '.join(own)})"
        for identity in bucket.get("readWrite", []) + bucket.get("read", []):
            if identity.split("/")[0] not in names:
                yield f"bucket {bucket['name']}: {identity} isn't in a namespace of the tenant"
    for grant, mine in prefixes(grants).items():
        for prefix in mine:
            taken = sorted(name for name in platform if name == prefix.rstrip("-.") or overlap(prefix, name))
            if taken:
                yield f"{grant}: {prefix} belongs to the platform ({', '.join(taken[:3])})"
            for other in others:
                for theirs in prefixes(other["spec"]["grants"])[grant]:
                    if overlap(prefix, theirs):
                        yield f"{grant}: {prefix} overlaps with {theirs} of the tenant {other['metadata']['name']}"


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
    return bad


if __name__ == "__main__":
    if sys.argv[1:] != ["test"] and (len(sys.argv) != 3 or sys.argv[1] not in ("kind", "dev", "prod")):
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
            result = test(chart_, names_)
    sys.exit(1 if result else 0)
