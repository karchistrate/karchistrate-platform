#!/usr/bin/env python3
"""Check that the platform can be installed under other names, and that its products say what they need.

  check-installation.py names
      No domain, AWS account, registry or repo URL of infrastructure/environments/*/settings.yaml
      is written anywhere else (docs/adr/0013). Comments and Markdown may name them.
  check-installation.py render <env> [<out dir>]
      Render the environment for a made-up installation (render-apps.sh). Then:
      * none of the names of today's installations is in what Argo CD would deploy
      * the annotation platform.karchistrate.dev/requires of each product has exactly the products
        whose CRDs, namespaces and Services its manifests use
      * each ExternalSecret spells out the defaults that External Secrets would fill in
      * a ClusterSecretStore names exactly the namespaces that use it, and none of a tenant (docs/adr/0018)
      * Argo CD's impersonation is on and enforced, each AppProject maps an account for it, and each project
        permits what its Applications deploy (docs/adr/0014). With the example of a tenant, if the environment has one

Needs yq, and for render also helm, kubectl and jq. CI runs both (.github/workflows/render.yml).
"""
import collections
import fnmatch
import glob
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
ENVIRONMENTS = "infrastructure/environments"
EXAMPLES = "infrastructure/schemas/v1alpha1/examples"
ANNOTATION = "platform.karchistrate.dev/requires"

# names: files that have to name something, and why.
EXEMPT = {
    "infrastructure/registry.yaml": "where the maintainers push the mirrored images",
    "infrastructure/images/": "the same",
    "infrastructure/terraform/": "gets its values from tfvars (roadmap Phase D)",
    "infrastructure/environments/kind/bootstrap/values.yaml": "AppProject `examples`: the repo of the examples",
}
# Lines that look like an installation's name but belong to nobody's.
HARMLESS = re.compile(
    r"@example\.com"  # test users
    r"|://example\.com|'example\.com:"  # ClickHouse checks: a host that must be refused
    r"|karchistrate-(platform|workloads)\b(?!\.git)"  # these repos, in descriptions
    r"|karchistrate-workloads\.git"  # AppProject `examples`
    r"|karchistrate-kind-platform-internal-ca"  # the CA's common name; a new one would replace the CA
)
# A product uses these only if they are there, so it doesn't require them.
OPTIONAL = {("kagent", "jaeger"), ("substrate", "jaeger")}  # traces

# Domains of the maintainers' own installations. Their settings are in a private repo, so no file here has them.
PRIVATE_DOMAINS = ("kind.karchistrate.dev", "dev.karchistrate.dev")

MADE_UP = {
    "domain": "platform.made-up.org",
    "namePrefix": "madeup",
    "registry": "registry.made-up.org/images",
    "repoURL": "https://git.made-up.org/platform.git",
    "revision": "made-up",
}
MADE_UP_AWS = {"accountId": "999988887777", "region": "eu-central-2",
               "oidcIssuer": "oidc.eks.eu-central-2.amazonaws.com/id/MADEUP"}


os.environ.pop("SETTINGS_FILE", None)  # the check is about this repo, not about the installation of whoever runs it


def yq(expression, *files):
    out = subprocess.run(["yq", "-o", "json", "-I", "0", expression, *files], check=True, capture_output=True, text=True)
    return [json.loads(line) for line in out.stdout.splitlines()]


def settings():
    return [s for f in sorted(glob.glob(f"{ROOT}/{ENVIRONMENTS}/*/settings.yaml")) for s in yq(".global.settings", f)]


def pattern(prefixes):
    """What today's installations are called. prefixes: also their name prefixes, which are common words in source files."""
    found = {re.escape(domain) for domain in PRIVATE_DOMAINS}
    for s in settings():
        found |= {re.escape(s["domain"]), re.escape(s["registry"]), re.escape(re.sub(r"\.git$", "", s["repoURL"]))}
        if "aws" in s:
            found.add(re.escape(s["aws"]["accountId"]))
        if prefixes:
            found.add(r"(?<![\w./-])" + re.escape(s["namePrefix"]) + r"(?=[-/])")
    return re.compile("|".join(sorted(found, key=len, reverse=True)))


def names():
    names_ = pattern(prefixes=False)
    files = subprocess.run(["git", "-C", ROOT, "ls-files", "infrastructure", "kind", "scripts"], check=True, capture_output=True, text=True)
    bad = 0
    for path in files.stdout.splitlines():
        if (path.endswith((".md", "/settings.yaml")) or path.startswith("infrastructure/charts/")
                or path.startswith(tuple(EXEMPT)) or path == "scripts/staging/check-installation.py"):
            continue
        try:
            with open(f"{ROOT}/{path}", encoding="utf-8") as file:
                lines = file.read().splitlines()
        except (UnicodeDecodeError, FileNotFoundError, IsADirectoryError):
            continue
        for number, line in enumerate(lines, 1):
            if names_.search(HARMLESS.sub("", line)) and not line.lstrip().startswith(("#", "//", "{{- /*", "For charts")):
                print(f"{path}:{number}: {line.strip()[:160]}")
                bad += 1
    if bad:
        print(f"\n{bad} lines name one installation. Write ${{settings.<key>}} in a file that Argo CD deploys, and "
              "use scripts/lib/settings.sh in a script (docs/adr/0013).")
    return bad


def strings(value):
    if isinstance(value, dict):
        for key, item in value.items():
            yield key
            yield from strings(item)
    elif isinstance(value, list):
        for item in value:
            yield from strings(item)
    elif isinstance(value, str):
        yield from value.split("\n")


def load(out, environment):
    """{product: [objects]}, {product: its annotation}"""
    product, declared = {}, {}
    for item in yq('select(.kind == "ApplicationSet")', f"{out}/applicationsets.yaml"):
        name = item["metadata"]["name"].removeprefix(environment + "-")
        needs_ = item["metadata"].get("annotations", {}).get(ANNOTATION, "")
        declared[name] = {need.strip() for need in needs_.split(",")} - {""}
        product.update({element["name"]: name for generator in item["spec"]["generators"] for element in generator["list"]["elements"]})
    objects = collections.defaultdict(list)
    for file in sorted(glob.glob(f"{out}/manifests/*.json")):
        app = os.path.basename(file).removesuffix(".json")
        with open(f"{out}/apps/{app}.json", encoding="utf-8") as application:
            namespace = json.load(application)["spec"]["destination"]["namespace"]
        with open(file, encoding="utf-8") as lines:
            for line in lines:
                item = json.loads(line)
                item["metadata"].setdefault("namespace", namespace)
                item["_app"] = app
                objects[product.get(app, "tenants")].append(item)
    return objects, declared


def leftovers(objects):
    names_ = pattern(prefixes=True)
    found = collections.defaultdict(set)
    for items in objects.values():
        for item in items:
            if item["kind"] == "CustomResourceDefinition":
                continue
            for line in strings(item):
                if names_.search(HARMLESS.sub("", line)) and not line.lstrip().startswith("#"):
                    found[line.strip()[:160]].add(f"{item['_app']} {item['kind']}/{item['metadata']['name']}")
    for line, where in sorted(found.items()):
        print(f"  NAME  {sorted(where)[0]}{f' and {len(where) - 1} more' if len(where) > 1 else ''}: {line}")
    return len(found)


def needs(objects, declared):
    """A tenant isn't a product: kagent, Kafka and Spark act in its namespaces, but don't need them."""
    kinds, namespaces, services = {}, {}, {}
    for product, items in objects.items():
        for item in items:
            if item["kind"] == "CustomResourceDefinition":
                kinds[item["spec"]["group"], item["spec"]["names"]["kind"]] = product
            elif item["kind"] == "Namespace":
                namespaces.setdefault(item["metadata"]["name"], product)
            elif item["kind"] == "Service":
                services[item["metadata"]["name"], item["metadata"]["namespace"]] = product
    bad = 0
    for product in sorted(declared):
        uses = collections.defaultdict(set)
        for item in objects[product]:
            kind = (item["apiVersion"].rpartition("/")[0], item["kind"])
            uses[kinds.get(kind)].add(item["kind"])
            if item["kind"] not in ("ClusterRole", "ClusterRoleBinding", "CustomResourceDefinition"):
                uses[namespaces.get(item["metadata"]["namespace"])].add(f"namespace {item['metadata']['namespace']}")
            for service in set(re.findall(r"([a-z0-9-]+)\.([a-z0-9-]+)\.svc", json.dumps(item))):
                uses[services.get(service) or namespaces.get(service[1])].add(f"Service {'.'.join(service)}")
        used = {need for need in uses if need not in (None, "tenants", product) and (product, need) not in OPTIONAL}
        for need in sorted(used - declared[product]):
            print(f"  NEEDS {product} uses {need}, but doesn't require it: {', '.join(sorted(uses[need])[:4])}")
            bad += 1
        for need in sorted(declared[product] - used):
            print(f"  NEEDS {product} requires {need}, but uses nothing of it")
            bad += 1
    if bad:
        print(f"  Correct the annotation {ANNOTATION} of its ApplicationSet. If a product works without the other one, "
              "add the pair to OPTIONAL in this script.")
    return bad


def external_secrets(objects):
    """Argo CD shows an ExternalSecret without these defaults as OutOfSync for good, and the rollout stops at its wave."""
    defaults = {"conversionStrategy": "Default", "decodingStrategy": "None", "metadataPolicy": "None"}
    bad = 0
    for items in objects.values():
        for item in items:
            if item["kind"] != "ExternalSecret":
                continue
            refs = [entry["remoteRef"] for entry in item["spec"].get("data") or [] if "remoteRef" in entry]
            refs += [entry["extract"] for entry in item["spec"].get("dataFrom") or [] if "extract" in entry]
            missing = sorted({key for ref in refs for key in defaults if key not in ref})
            if missing:
                print(f"  DEFAULTS {item['_app']} ExternalSecret/{item['metadata']['name']}: each remoteRef and extract needs "
                      + ", ".join(f"{key}: {defaults[key]}" for key in missing))
                bad += 1
    return bad


def secret_stores(objects):
    """A ClusterSecretStore reads every secret of the installation, for every namespace that its conditions let in."""
    stores, uses, bad = {}, collections.defaultdict(set), []
    for product, items in objects.items():
        for item in items:
            if item["kind"] == "ClusterSecretStore":
                stores[item["metadata"]["name"]] = item["spec"].get("conditions") or []
            # Wherever it is named: secretStoreRef, sourceRef.storeRef, secretStoreRefs.
            for name in re.findall(r'\{"kind": "ClusterSecretStore", "name": "([^"]+)"\}', json.dumps(item, sort_keys=True)):
                uses[name].add(item["metadata"]["namespace"])
                if product == "tenants":
                    bad.append(f"{item['_app']} {item['kind']}/{item['metadata']['name']} uses the store {name}, which has the secrets of the platform")
    for name, conditions in stores.items():
        if len(conditions) != 1 or list(conditions[0]) != ["namespaces"]:
            bad.append(f"the store {name} needs one condition, with the names of its namespaces")
            continue
        listed = set(conditions[0]["namespaces"])
        bad += [f"the store {name} doesn't let in {namespace}, which uses it" for namespace in sorted(uses[name] - listed)]
        bad += [f"the store {name} lets in {namespace}, which doesn't use it" for namespace in sorted(listed - uses[name])]
    for line in bad:
        print(f"  STORE {line}")
    return len(bad)


CONTROLLER = "argocd:argocd-application-controller"
CLUSTER_KINDS = {"APIService", "CSIDriver", "ClusterRole", "ClusterRoleBinding", "CustomResourceDefinition", "IngressClass",
                 "MutatingAdmissionPolicy", "MutatingAdmissionPolicyBinding", "MutatingWebhookConfiguration", "Namespace",
                 "PersistentVolume", "PriorityClass", "RuntimeClass", "StorageClass", "ValidatingAdmissionPolicy",
                 "ValidatingAdmissionPolicyBinding", "ValidatingWebhookConfiguration"}


def permits(project, namespace):
    """As Argo CD does: some destination matches, and none that begins with ! excludes it."""
    patterns = [d["namespace"] for d in project["spec"]["destinations"]]
    return (any(fnmatch.fnmatchcase(namespace, p) for p in patterns if p[0] != "!")
            and not any(fnmatch.fnmatchcase(namespace, p[1:]) for p in patterns if p[0] == "!"))


def allowed(kinds, item):
    group = item["apiVersion"].rpartition("/")[0]
    return any(k["group"] in ("*", group) and k["kind"] in ("*", item["kind"]) for k in kinds or [])


def projects(environment, out, values):
    """With impersonation enforced, an Application whose project maps no account isn't synced any more."""
    rendered = subprocess.run([f"{ROOT}/scripts/staging/render-apps.sh", "bootstrap", environment, *values],
                              check=True, capture_output=True, text=True)
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as file:
        file.write(rendered.stdout)
        file.flush()
        installed = yq('select(.kind == "AppProject" or .metadata.name == "argocd-cm")', file.name)
    bad = []
    settings_ = next(item["data"] for item in installed if item["kind"] == "ConfigMap")
    for key in ("enabled", "enforced"):
        if settings_.get(f"application.sync.impersonation.{key}") != "true":
            bad.append(f'argocd-cm: application.sync.impersonation.{key} has to be "true"')
    found, applications = {p["metadata"]["name"]: p for p in installed if p["kind"] == "AppProject"}, []
    cluster_kinds = {(None, kind) for kind in CLUSTER_KINDS}
    for path in sorted(glob.glob(f"{out}/apps/*.json")):
        with open(path, encoding="utf-8") as file:
            application = json.load(file)
        with open(path.replace("/apps/", "/manifests/"), encoding="utf-8") as file:
            objects = [json.loads(line) for line in file]
        applications.append((application, objects))
        for item in objects:
            if item["kind"] == "AppProject":
                found[item["metadata"]["name"]] = item
            if item["kind"] == "CustomResourceDefinition" and item["spec"]["scope"] == "Cluster":
                cluster_kinds.add((item["spec"]["group"], item["spec"]["names"]["kind"]))
    for name, project in sorted(found.items()):
        account = f"{name}:deployer" if name.startswith("tenant-") else CONTROLLER
        servers = {destination["server"] for destination in project["spec"]["destinations"]}
        mapped = project["spec"].get("destinationServiceAccounts") or []
        if [(m["server"], m["namespace"], m["defaultServiceAccount"]) for m in mapped] != [(s, "*", account) for s in sorted(servers)]:
            bad.append(f"the AppProject {name} has to map every destination to {account} (destinationServiceAccounts), not {mapped}")
    for application, objects in applications:
        name, spec = application["metadata"]["name"], application["spec"]
        project = found.get(spec["project"])
        if not project:
            bad.append(f"{name}: there is no AppProject {spec['project']}")
            continue
        for item in objects:
            cluster = (None, item["kind"]) in cluster_kinds or (item["apiVersion"].rpartition("/")[0], item["kind"]) in cluster_kinds
            namespace = item["metadata"].get("namespace") or spec["destination"]["namespace"]
            if not (allowed(project["spec"]["clusterResourceWhitelist"], item) if cluster
                    else allowed(project["spec"]["namespaceResourceWhitelist"], item) and permits(project, namespace)):
                bad.append(f"{name}: the AppProject {spec['project']} doesn't permit {item['kind']}/{item['metadata']['name']}"
                           + ("" if cluster else f" in {namespace}"))
    for line in bad:
        print(f"  PROJECT {line}")
    if not bad:
        print(f"  OK {environment}: impersonation is enforced, and {', '.join(sorted(found))} map an account and permit "
              f"what their {len(applications)} applications deploy")
    return len(bad)


def render(environment, out):
    has_aws = any("aws" in s for s in yq(".global.settings", f"{ROOT}/{ENVIRONMENTS}/{environment}/settings.yaml"))
    with tempfile.NamedTemporaryFile("w", suffix=".json") as file:
        tenants = [yq(".", path)[0] for path in sorted(glob.glob(f"{ROOT}/{EXAMPLES}/{environment}/tenants/*/tenant.yaml"))]
        json.dump({"global": {"settings": MADE_UP | ({"aws": MADE_UP_AWS} if has_aws else {})},
                   "applicationSets": {"tenants": tenants}}, file)
        file.flush()
        subprocess.run([f"{ROOT}/scripts/staging/render-apps.sh", environment, out, file.name], check=True)
        bad = projects(environment, out, [file.name])
    objects, declared = load(out, environment)
    bad += leftovers(objects) + needs(objects, declared) + external_secrets(objects) + secret_stores(objects)
    if not bad:
        print(f"  OK {environment}: no name of another installation in {sum(map(len, objects.values()))} objects, "
              f"{len(declared)} products require exactly what they use, no ExternalSecret lacks a default, and no namespace too many reads the platform's secrets")
    return bad


if __name__ == "__main__":
    if sys.argv[1:] == ["names"]:
        sys.exit(1 if names() else 0)
    if len(sys.argv) in (3, 4) and sys.argv[1] == "render":
        with tempfile.TemporaryDirectory() as folder:
            sys.exit(1 if render(sys.argv[2], sys.argv[3] if len(sys.argv) == 4 else folder) else 0)
    sys.exit(__doc__)
