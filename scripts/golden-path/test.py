#!/usr/bin/env python3
"""Test the golden-path charts (infrastructure/charts/golden-path) without a cluster.

  test.py            All of it. CRDS=<file> keeps the downloaded CRDs for the next run, as for test-policies.py
  test.py render     Without the policies, so without kyverno and without a download
  test.py objects <folder>   Write what the cases make into files, for chainsaw.sh

The charts are packaged as they would be published, and rendered for the tenant acme of scripts/staging/tenancy-test/policies:
  * the cases in cases/<chart>.yaml, which are a list of
      case, namespace, values   what it is, and how the chart is used. The platform's values (global.platform) come from here
      objects                   <kind>/<name> of everything that has to come out, and nothing else
      has                       {<kind>/<name>: what has to be in it}. Of a list, each item has to match one of the object's
      refused                   instead: a part of the message with which the chart has to refuse the values
  * the example of a database, as it is and after each of its pull requests (infrastructure/examples/tenant-database)
  * the example in TENANTS.md of a chart and plain manifests in one unit, as it is written there
On everything that comes out:
  * no program runs with the account of a database (docs/adr/0016), and each has an account that it names
  * a tenant may have the kind, and no policy refuses the object (docs/adr/0014)
  * every object has its labels and is in the namespace of the unit, in kafka or in keycloak
  * a route comes in a later wave than what protects it
  * a program behind a gateway that checks the callers can only be reached through it, and has the rule for that

On a cluster: chainsaw.sh. Needs helm, yq, git, and kyverno (scripts/prereqs/install-kyverno.sh).
"""
import glob
import importlib.util
import json
import os
import re
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
CHARTS = f"{ROOT}/infrastructure/charts/golden-path"
EXAMPLE = f"{ROOT}/infrastructure/examples/tenant-database"
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("policies", f"{ROOT}/scripts/staging/test-policies.py")
policies = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policies)
run, yaml = policies.run, policies.yaml

PLATFORM = {"environment": "kind", "tenant": "acme", **{key: policies.VALUES[key] for key in ("domain", "registry", "snapshots")}}
CAPABILITIES = ("-a", "monitoring.coreos.com/v1/PodMonitor")
STATES = {"at the beginning": [], "restore": ["1-restore"], "switch": ["1-restore", "2-switch"], "back": ["1-restore", "2-switch", "back"],
          "sleep": ["1-restore", "2-switch", "3-sleep"], "remove": ["1-restore", "2-switch", "3-sleep", "4-remove"]}
BAD = []


def check(good, what, why=""):
    if not good:
        BAD.append(what)
    print(f"  {'ok  ' if good else 'FAIL'}  {what}{'' if good else f': {why}'}")
    return good


def matches(got, expected):
    """Is everything of `expected` in `got`?"""
    if isinstance(expected, dict):
        return isinstance(got, dict) and all(key in got and matches(got[key], value) for key, value in expected.items())
    if isinstance(expected, list):
        return isinstance(got, list) and all(any(matches(item, value) for item in got) for value in expected)
    return got == expected


def render(folder, chart, namespace, values):
    """(objects, error)"""
    path = tempfile.mkstemp(dir=folder, suffix=".json")[1]
    with open(path, "w", encoding="utf-8") as file:
        json.dump({**values, "global": {"platform": PLATFORM}}, file)
    out = run("helm", "template", "unit", chart, "-n", namespace, "-f", path, *CAPABILITIES, check=False)
    if out.returncode:
        return None, out.stderr
    objects = yaml(out.stdout)
    for item in objects:
        item["metadata"].setdefault("namespace", namespace)
    return objects, None


def pods(item):
    """[(what, spec of the pods that come of it)]. Of a workflow, also the objects that its steps create."""
    kind, name, inside = item["kind"], f"{item['kind']}/{item['metadata']['name']}", item.get("spec", {})
    if kind in ("Deployment", "StatefulSet", "Job"):
        return [(name, inside["template"]["spec"])]
    if kind == "CronJob":
        return [(name, inside["jobTemplate"]["spec"]["template"]["spec"])]
    if kind in ("Workflow", "WorkflowTemplate", "CronWorkflow"):
        workflow = inside.get("workflowSpec", inside)
        return [(name, workflow)] + [(f"{name}, step {step['name']}", step) for step in workflow.get("templates", []) if "serviceAccountName" in step]
    return []


def rules(what, namespace, objects, kinds):
    """What holds for everything that a chart makes."""
    wrong = []
    databases = {item["spec"].get("serviceAccountName") or item["metadata"]["name"] for item in objects if item["kind"] == "Cluster"}
    wave = {f"{item['kind']}/{item['metadata']['name']}": int(item["metadata"].get("annotations", {}).get("argocd.argoproj.io/sync-wave", 0)) for item in objects}
    for item in objects:
        name = f"{item['kind']}/{item['metadata']['name']}"
        if item["metadata"].get("labels", {}).get("app.kubernetes.io/name") is None:
            wrong.append(f"{name} has no label app.kubernetes.io/name")
        if item["metadata"]["namespace"] not in (namespace, "kafka", "keycloak"):
            wrong.append(f"{name} is in {item['metadata']['namespace']}")
        if (item["apiVersion"].rpartition("/")[0], item["kind"]) not in kinds:
            wrong.append(f"a tenant may not have a {item['kind']} ({item['apiVersion']})")
        for pod, inside in pods(item):
            account = inside.get("serviceAccountName")
            if not account or account == "default":
                wrong.append(f"{pod} names no ServiceAccount")
            if account in databases:
                wrong.append(f"{pod} runs as {account}, the account of a database")
        if item["kind"] == "Deployment":
            own = item["spec"]["template"].get("metadata", {}).get("labels", {}).get("platform.karchistrate.dev/own-ingress") == "true"
            checked = any(other["kind"] in ("GatewayExtension", "AgentgatewayPolicy") for other in objects)
            ruled = any(other["kind"] == "NetworkPolicy" and other["metadata"]["name"] == item["metadata"]["name"] for other in objects)
            if own != checked or (own and not ruled):
                wrong.append(f"{name}: callers checked by a gateway: {checked}, label own-ingress: {own}, a NetworkPolicy: {ruled}")
        for target in item.get("spec", {}).get("targetRefs", []):
            protected = f"{target['kind']}/{target['name']}"
            if target["kind"] == "HTTPRoute" and not wave[name] < wave.get(protected, -1):
                wrong.append(f"{protected} isn't in a later wave than {name}")
    names = [(item["kind"], item["metadata"]["namespace"], item["metadata"]["name"]) for item in objects]
    wrong += [f"{' '.join(name)} is there twice" for name in sorted(set(names)) if names.count(name) > 1]
    check(not wrong, f"{what}: the rules for all charts", "; ".join(sorted(set(wrong))))


def versions():
    print("--- versions")
    charts = {path.split("/")[-2]: yaml(None, path)[0] for path in sorted(glob.glob(f"{CHARTS}/*/Chart.yaml"))}
    found = {chart["version"] for chart in charts.values()} | {used["version"] for chart in charts.values() for used in chart.get("dependencies", [])}
    check(len(found) == 1, f"all charts have one version: {', '.join(sorted(found))}", "give them the same, also in `dependencies`")
    version = charts["platform-db"]["version"]
    used = yaml(None, f"{EXAMPLE}/deploy/envs/kind/Chart.yaml")[0]["dependencies"][0]["version"]
    check(used == version, f"the example uses it, too: {used}", f"the charts have {version}")
    image = yaml(None, f"{ROOT}/infrastructure/images/cloudnative-pg-cluster/images.yaml")[0]["images"][0]["tag"]
    check(charts["platform-db"]["appVersion"] == image, f"platform-db has the platform's PostgreSQL, {image}", f"appVersion is {charts['platform-db']['appVersion']}")
    python = re.search(r"/python:([\w.-]+)", open(f"{CHARTS}/platform-app/templates/opensearch.yaml", encoding="utf-8").read())[1]
    mirrored = {image["tag"] for path in glob.glob(f"{ROOT}/infrastructure/images/*/images.yaml") for image in yaml(None, path)[0].get("images") or [] if image["name"] == "python"}
    check(python in mirrored, f"the registry has python:{python}", f"it has {', '.join(sorted(mirrored)) or 'none'}")
    schemas = [json.load(open(f"{CHARTS}/{name}/values.schema.json", encoding="utf-8"))["properties"] for name in ("platform-app", "platform-mcp")]
    values = [yaml(None, f"{CHARTS}/{name}/values.yaml")[0] for name in ("platform-app", "platform-mcp")]
    for what, (app, mcp) in {"values.schema.json": schemas, "values.yaml": values}.items():
        different = [key for key in app.keys() & mcp.keys() if app[key] != mcp[key] and key not in ("name", "image")]
        check(not different, f"platform-app and platform-mcp describe a program in the same way in {what}", ", ".join(different))


def main(with_policies):
    versions()
    found = {}
    with tempfile.TemporaryDirectory() as folder:
        packages = {os.path.basename(path).rpartition("-")[0]: path for path in run(f"{ROOT}/scripts/golden-path/package.sh", f"{folder}/packages").stdout.split()}
        rendered = policies.tenants(folder)
        project = next(item for item in rendered["acme"] if item["kind"] == "AppProject")
        kinds = {(kind["group"], kind["kind"]) for kind in project["spec"]["namespaceResourceWhitelist"]}
        print("--- the tenant's namespaces")
        # Without this ConfigMap, the gateway refuses every agent at a platform-mcp with 401.
        without = [item["metadata"]["name"] for item in rendered["acme"] if item["kind"] == "Namespace" and item["metadata"]["name"] != "tenant-acme"
                   and item["metadata"]["labels"]["pod-security.kubernetes.io/enforce"] != "privileged"  # that is one with agents
                   and item["metadata"]["labels"].get("platform.karchistrate.dev/substrate-trust-bundle") != "true"]
        check(not without, "each one without agents gets Substrate's CA (substrate-ca-bundle)", ", ".join(without))
        for chart, package in packages.items():
            print(f"--- {chart}")
            out = run("helm", "lint", "--strict", "--quiet", "-f", "-", package, stdin=json.dumps({**cases(chart)[0]["values"], "global": {"platform": PLATFORM}}), check=False)
            check(out.returncode == 0, "helm lint --strict", out.stdout + out.stderr)
            for case in cases(chart):
                namespace = case.get("namespace", "acme-shop")
                objects, error = render(folder, package, namespace, case["values"])
                if "refused" in case:
                    check(error is not None and case["refused"] in error, f"{case['case']}: refused", error or "it was rendered")
                    continue
                if not check(error is None, f"{case['case']}: rendered", error):
                    continue
                named = {f"{item['kind']}/{item['metadata']['name']}": item for item in objects}
                if "objects" in case:
                    check(set(named) == set(case["objects"]), f"{case['case']}: {len(named)} objects", f"different: {sorted(set(named) ^ set(case['objects']))}")
                for name, expected in case.get("has", {}).items():
                    check(name in named and matches(named[name], expected), f"{case['case']}: {name}", f"expected {json.dumps(expected)}, got {json.dumps(named.get(name))}")
                rules(case["case"], namespace, objects, kinds)
                found[f"{chart}, {case['case']}"] = objects
        print("--- the example of a database")
        for state, patches in STATES.items():
            work = tempfile.mkdtemp(dir=folder)
            run("cp", "-R", f"{EXAMPLE}/deploy", work)
            for patch in patches:
                run("git", "-C", work, "apply", f"{EXAMPLE}/pull-requests/{patch}.patch")
                # Whoever uses them sets a real time. The next patch has to fit then, too.
                values = f"{work}/deploy/envs/kind/values.yaml"
                with open(values, encoding="utf-8") as file:
                    text = file.read()
                with open(values, "w", encoding="utf-8") as file:
                    file.write(text.replace("2027-01-15 09:30:00+00", "2027-01-16 10:00:00+00"))
            unit = f"{work}/deploy/envs/kind"
            run("mkdir", f"{unit}/charts")
            run("cp", packages["platform-db"], f"{unit}/charts")
            objects, error = render(folder, unit, "acme-orders", {})
            if check(error is None, f"{state}: rendered", error):
                rules(state, "acme-orders", objects, kinds)
                found[f"the example, {state}"] = objects
        print("--- the example in TENANTS.md: a chart and plain manifests in one unit")
        unit = mixed(folder, packages["platform-db"])
        objects, error = render(folder, unit, "acme-lake", {})
        if check(error is None, "rendered", error):
            named = {f"{item['kind']}/{item['metadata']['name']}" for item in objects}
            check({"Cluster/trades-g1", "CronWorkflow/report", "SparkApplication/bars"} <= named, "the chart's objects and the plain ones", ", ".join(sorted(named)))
            check("{{workflow.scheduledTime}}" in json.dumps(objects), "Argo gets its own {{ }}", "Helm has changed it")
            rules("the example in TENANTS.md", "acme-lake", objects, kinds)
            found["the example in TENANTS.md"] = objects
        # A test that never fails proves nothing.
        control = [{"apiVersion": "postgresql.cnpg.io/v1", "kind": "Cluster", "metadata": {"name": "a-g1", "namespace": "x"}, "spec": {"serviceAccountName": "a"}},
                   {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "a", "namespace": "x"}, "spec": {"template": {"spec": {"serviceAccountName": "a"}}}}]
        before, out = list(BAD), sys.stdout
        with open(os.devnull, "w", encoding="utf-8") as sys.stdout:
            rules("control", "x", control, kinds)
        sys.stdout, refused = out, len(BAD) > len(before)
        BAD[:] = before
        check(refused, "the control, a program with the account of a database, isn't let through")
        print("--- what lets the gateway read Keycloak's keys, for route.callers: jwt")
        for count in (0, 1, 16, 17, 40):
            check(*keys(folder, count))
        if with_policies:
            print("--- the policies of the tenant")
            crds = policies.crds(folder)
            rules_ = [item for objects in rendered.values() for item in objects if policies.is_policy(item)]
            for what, objects in found.items():
                results = policies.kyverno(folder, crds, rules_, objects, policies.caller("acme"), policies.labels(rendered))
                refused = [f"{' '.join(item)}: {message}" for _, item, status, message in results if status in ("fail", "error")]
                checked = {item for _, item, status, _ in results if status == "pass"}
                check(not refused and checked, f"{what}: {len(objects)} objects, {len(checked)} checked by a policy", "; ".join(refused) or "no policy looked at it")
    print(f"\n{len(BAD)} failed" if BAD else "\nAll ok")
    return bool(BAD)


def mixed(folder, package):
    """The unit of the example in TENANTS.md: each block there begins with the name of its file."""
    with open(f"{ROOT}/infrastructure/TENANTS.md", encoding="utf-8") as file:
        section = file.read().split("### A chart and plain manifests in one unit\n")[1].split("\n## ")[0]
    unit = f"{folder}/mixed"
    for name, text in re.findall(r"```yaml\n# (\S+\.yaml)\n(.*?)```", section, re.S):
        os.makedirs(os.path.dirname(f"{unit}/{name}"), exist_ok=True)
        with open(f"{unit}/{name}", "w", encoding="utf-8") as file:
            file.write(text)
    used = yaml(None, f"{unit}/Chart.yaml")[0]["dependencies"][0]
    check(package.endswith(f"/{used['name']}-{used['version']}.tgz"), f"it uses the charts' version: {used['version']}", f"the chart is {os.path.basename(package)}")
    run("mkdir", f"{unit}/charts")
    run("cp", package, f"{unit}/charts")
    return unit


def keys(folder, count):
    """A ReferenceGrant takes 1 to 16 namespaces, and a tenant may have any number. The one with agents needs none."""
    tenant = yaml(None, f"{policies.CASES}/tenants/acme/tenant.yaml")[0]
    expected = [f"acme-{number}" for number in range(count)]
    tenant["spec"]["grants"]["namespaces"]["names"] = [{"name": "acme-bot", "runs": ["agents"]}, *({"name": name} for name in expected)]
    tenant["spec"]["grants"] = {key: tenant["spec"]["grants"][key] for key in ("autonomy", "gateway", "namespaces")}
    with open(f"{folder}/keys.json", "w", encoding="utf-8") as file:
        json.dump({**policies.VALUES, "part": "delivery", "tenant": tenant, "products": ["keycloak"]}, file)
    grants = [item for item in yaml(run("helm", "template", "x", f"{policies.CHARTS}/platform-tenant", "-f", f"{folder}/keys.json").stdout) if item["kind"] == "ReferenceGrant"]
    found = [[item["namespace"] for item in grant["spec"]["from"]] for grant in grants]
    good = sum(found, []) == expected and all(1 <= len(names) <= 16 for names in found) and len({grant["metadata"]["name"] for grant in grants}) == len(grants)
    return good, f"{count} namespaces: {len(grants)} ReferenceGrants", str(found)


def cases(chart):
    return yaml(None, f"{ROOT}/scripts/golden-path/cases/{chart}.yaml")[0]


def write(out):
    os.makedirs(out, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        for package in run(f"{ROOT}/scripts/golden-path/package.sh", f"{folder}/packages").stdout.split():
            chart = os.path.basename(package).rpartition("-")[0]
            for number, case in enumerate(case for case in cases(chart) if "refused" not in case):
                objects, error = render(folder, package, case.get("namespace", "acme-shop"), case["values"])
                if error:
                    sys.exit(f"Error: {chart}, {case['case']}: {error}")
                with open(f"{out}/{chart}-{number}.json", "w", encoding="utf-8") as file:
                    json.dump({"apiVersion": "v1", "kind": "List", "items": objects}, file)


if __name__ == "__main__":
    if sys.argv[1:2] == ["objects"] and len(sys.argv) == 3:
        sys.exit(write(sys.argv[2]))
    if sys.argv[1:] not in ([], ["render"]):
        sys.exit(__doc__)
    sys.exit(main(not sys.argv[1:]))
