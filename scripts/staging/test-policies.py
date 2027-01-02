#!/usr/bin/env python3
"""Test the policies that limit tenants (docs/adr/0014, infrastructure/charts/platform-tenant/templates/_policies*.tpl).

  test-policies.py cli [<folder with cases>]
      Run the cases of scripts/staging/tenancy-test/policies with the kyverno CLI, without a cluster. The CLI treats
      every request as a creation, so changes and deletions are left out, and counted. With another folder (the cases of
      the contract's last tag), only what was allowed there: it has to be allowed still. Without one, also the example of a
      tenant's database (infrastructure/examples/tenant-database), as it is and after each of its pull requests.
  test-policies.py manifests <out dir of render-apps.sh>
      Run the policies of three dummy tenants, with the kyverno CLI, on everything that the platform deploys, as if Argo CD
      created it, and on what the platform sets up for those tenants. Nothing may be refused.
  test-policies.py live
      All cases, with changes and deletions, on a kind cluster that has nothing else on it: it installs the CRDs, the
      policies and the rights, and asks as the tenant's account (kubectl --as). At the end it deletes a tenant's namespace with
      a database in it. KUBECONFIG has to be of that cluster:
        kind create cluster --name policies --kubeconfig /tmp/policies.kubeconfig --config scripts/staging/tenancy-test/policies/kind.yaml
        KUBECONFIG=/tmp/policies.kubeconfig scripts/staging/test-policies.py live
        kind delete cluster --name policies --kubeconfig /tmp/policies.kubeconfig

Needs helm, yq, jq and curl, and kyverno (scripts/prereqs/install-kyverno.sh) or kubectl. The CRDs of the gateways aren't in
this repo: they are downloaded, in the version of scripts/lib/gateway-versions.sh. CRDS=<file> keeps them for the next run.
"""
import concurrent.futures
import glob
import json
import os
import subprocess
import sys
import tempfile
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
CASES = f"{ROOT}/scripts/staging/tenancy-test/policies"
CHARTS = f"{ROOT}/infrastructure/charts"
TENANT = "platform.karchistrate.dev/tenant"
ADMIN = {"username": "somebody", "groups": ["system:masters", "system:authenticated"]}
# What the root Application passes on for kind (environments/templates/_tenants.tpl).
VALUES = {"environment": "kind", "domain": "kind.example.test", "registry": "registry.example.test/platform",
          "snapshots": "gs://ate-snapshots/", "products": ["clickhouse", "kafka", "kagent", "keycloak", "monitoring", "opensearch", "polaris", "rustfs", "spark"],
          "workerPool": {"workerImage": "registry.example.test/platform/ateworker-gvisor:v1.0.1"}}


def run(*args, stdin=None, check=True, timeout=300):
    out = subprocess.run(args, input=stdin, capture_output=True, text=True, check=False, timeout=timeout)
    if check and out.returncode:
        sys.exit(f"Error: {' '.join(args[:4])}...: {out.stderr.strip()[-2000:]}")
    return out


def yaml(text=None, *files):
    out = run("yq", "ea", "--yaml-fix-merge-anchor-to-spec", "-o", "json", "-I", "0", "select(. != null) | explode(.)", *(files or ["-"]), stdin=text)
    return [json.loads(line) for line in out.stdout.splitlines() if line.strip()]


def crds(folder):
    """One file with the CRDs that the cases use."""
    path = os.environ.get("CRDS") or f"{folder}/crds.yaml"
    if os.path.exists(path):
        return path
    versions = run("bash", "-c", f"source {ROOT}/scripts/lib/gateway-versions.sh; echo $KGATEWAY_VERSION $GATEWAY_API_VERSION").stdout.split()
    template = ("helm", "template", "x", "--include-crds")
    sources = [[*template, f"{CHARTS}/{chart}"] for chart in ("kagent-crds", "agentgateway-crds", "plugin-barman-cloud", "cloudnative-pg-operator", "external-secrets")]
    sources += [[*template, "--set", "crds.enabled=true", f"{CHARTS}/cert-manager"]]
    sources += [[*template, "oci://cr.kgateway.dev/kgateway-dev/charts/kgateway-crds", "--version", versions[0]],
                ["curl", "-fsSL", f"https://github.com/kubernetes-sigs/gateway-api/releases/download/{versions[1]}/experimental-install.yaml"]]
    files = [f"{ROOT}/infrastructure/products/keycloak/operator/keycloak-operator.yaml", f"{CHARTS}/kube-prometheus-stack/charts/crds/crds/crd-podmonitors.yaml",
             *glob.glob(f"{CHARTS}/strimzi-kafka-operator/crds/*.yaml"), *glob.glob(f"{CHARTS}/spark-kubernetes-operator/crds/sparkapplications*.yaml"),
             *glob.glob(f"{CHARTS}/argo-workflows/files/crds/minimal/*workflow*.yaml")]
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        items = [item for found in pool.map(lambda source: yaml(run(*source).stdout), sources) for item in found] + yaml(None, *files)
    objects = {}
    for item in items:
        if item.get("kind") == "CustomResourceDefinition":
            item.pop("status", None)
            objects[item["metadata"]["name"]] = item
    with open(path, "w", encoding="utf-8") as file:
        for item in objects.values():
            file.write(f"---\n{json.dumps(item)}\n")
    return path


def tenants(folder, where=CASES):
    """{tenant: what the chart renders for it}, both parts."""
    result = {}
    for path in sorted(glob.glob(f"{where}/tenants/*/tenant.yaml")):
        document = yaml(None, path)[0]
        result[document["metadata"]["name"]] = objects = []
        for part in ("base", "delivery"):
            values = f"{folder}/values.json"
            with open(values, "w", encoding="utf-8") as file:
                json.dump({**VALUES, "part": part, "tenant": document}, file)
            objects += yaml(run("helm", "template", "x", f"{CHARTS}/platform-tenant", "-f", values).stdout)
    return result


def cases(folder=CASES):
    found = []
    for path in sorted(glob.glob(f"{folder}/*.yaml")):
        name = os.path.basename(path).removesuffix(".yaml")
        if name == "kind":
            continue
        for case in yaml(None, path)[0]:
            found.append({"policy": name, "operation": "create", "refused": None, "live": False, **case})
    return found


def caller(name):
    if name == "admin":
        return ADMIN
    if name == "break-glass":
        return {"username": "somebody", "groups": ["karchistrate:break-glass", "system:masters", "system:authenticated"]}
    if name.startswith("step:"):  # a pod with its token, as the API server sees it
        namespace, pod = name[5:].split("/")
        return {**caller(f"pod:{namespace}"), "extra": {"authentication.kubernetes.io/pod-name": [pod]}}
    if name.startswith("pod:"):
        name = f"system:serviceaccount:{name[4:]}:default"
    elif ":" not in name:
        name = f"system:serviceaccount:tenant-{name}:deployer"
    return {"username": name, "groups": ["system:serviceaccounts", f"system:serviceaccounts:{name.split(':')[2]}", "system:authenticated"]}


def key(item):
    return item["kind"], item["metadata"].get("namespace", ""), item["metadata"]["name"]


def is_policy(item):
    return item["kind"].startswith("ValidatingAdmissionPolicy")


def kyverno(folder, crd_file, policies, objects, user, namespaces):
    """[(policy, object, "pass" | "fail" | "error", message)]"""
    work = tempfile.mkdtemp(dir=folder)
    # The CLI (1.20.0) ignores the rules of a policy (matchConstraints) and runs it on every kind, but it follows the same
    # rules in the binding. Kubernetes needs both to match, so a copy there changes nothing.
    rules = {item["metadata"]["name"]: item["spec"]["matchConstraints"]["resourceRules"] for item in policies if "matchConstraints" in item["spec"]}
    policies = [item if "policyName" not in item["spec"] else
                {**item, "spec": {**item["spec"], "matchResources": {**item["spec"]["matchResources"], "resourceRules": rules[item["spec"]["policyName"]]}}} for item in policies]

    def write(name, items):
        with open(f"{work}/{name}.yaml", "w", encoding="utf-8") as file:
            file.writelines(f"---\n{json.dumps(item)}\n" for item in items)
        return f"{work}/{name}.yaml"

    out = run("kyverno", "apply", write("policies", policies), "-r", write("objects", objects), "--crd-paths", crd_file, "-p", "--output-format", "json",
              "-u", write("user", [{"apiVersion": "cli.kyverno.io/v1alpha1", "kind": "UserInfo", "metadata": {"name": "user"}, "userInfo": user}]),
              "-f", write("values", [{"apiVersion": "cli.kyverno.io/v1alpha1", "kind": "Values", "metadata": {"name": "values"},
                                      "namespaceSelector": [{"name": name, "labels": labels} for name, labels in namespaces.items()]}]), check=False)
    start = out.stdout.find("{")
    if start < 0:
        sys.exit(f"Error: kyverno: {(out.stdout + out.stderr)[-3000:]}")
    report = json.JSONDecoder().raw_decode(out.stdout[start:])[0]
    return [(result["policy"], tuple(result["resources"][0].get(field, "") for field in ("kind", "namespace", "name")), result["result"], result.get("message", ""))
            for result in report.get("results", [])]


def shared(rendered):
    """The namespaces of products that the chart writes into."""
    used = {item["metadata"].get("namespace") for objects in rendered.values() for item in objects}
    return sorted(used - {item["metadata"]["name"] for objects in rendered.values() for item in objects if item["kind"] == "Namespace"} - {None, "argocd"} | {"kafka", "keycloak"})


def labels(rendered):
    """{namespace: its labels}, for the bindings."""
    found = {name: {"kubernetes.io/metadata.name": name} for name in shared(rendered)}
    for objects in rendered.values():
        found |= {item["metadata"]["name"]: {"kubernetes.io/metadata.name": item["metadata"]["name"], **item["metadata"]["labels"]} for item in objects if item["kind"] == "Namespace"}
    return found


def verdict(case, messages):
    """Print it, and say if it is as expected. messages: why it was refused, none if it was allowed."""
    what = f"{case['policy']}: {case['as']}, {case['operation']}: {case['case']}"
    if case["refused"] is None and not messages:
        print(f"  ok    {what}: allowed")
    elif case["refused"] and any(case["refused"] in message for message in messages):
        print(f"  ok    {what}: refused")
    else:
        print(f"  FAIL  {what}: expected {'`' + case['refused'] + '`' if case['refused'] else 'that it is allowed'}, got {messages or 'that it is allowed'}")
        return False
    return True


def example(folder, crd_file, policies, rendered):
    """How many objects of the example of a database are refused, at the beginning and after each pull request."""
    source, states = f"{ROOT}/infrastructure/examples/tenant-database", {}
    for state, patches in {"at the beginning": [], "restore": ["1-restore"], "switch": ["1-restore", "2-switch"], "back": ["1-restore", "2-switch", "back"],
                           "sleep": ["1-restore", "2-switch", "3-sleep"], "remove": ["1-restore", "2-switch", "3-sleep", "4-remove"]}.items():
        work = tempfile.mkdtemp(dir=folder)
        run("cp", "-R", f"{source}/deploy", work)
        for patch in patches:
            run("git", "-C", work, "apply", f"{source}/pull-requests/{patch}.patch")
        text = json.dumps(yaml(None, *sorted(glob.glob(f"{work}/deploy/envs/kind/*.yaml"))))
        states[state] = json.loads(text.replace("registry.example.com/platform", "registry.example.test/platform"))
        for item in states[state]:
            item["metadata"]["namespace"] = "acme-orders"
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        results = list(pool.map(lambda objects: kyverno(folder, crd_file, policies, objects, caller("acme"), labels(rendered)), states.values()))
    bad = 0
    for (state, objects), found in zip(states.items(), results):
        refused = [f"{' '.join(item)}: {message}" for _, item, status, message in found if status in ("fail", "error")]
        checked = {item for _, item, status, _ in found if status == "pass"}
        bad += len(refused) + (not checked)
        print(f"  {'FAIL' if refused or not checked else 'ok  '}  the example of a database, {state}: {len(objects)} objects, {len(checked)} checked by a policy" + "".join(f"\n        {line}" for line in refused))
    return bad


def cli(folder, other=None):
    crd_file, rendered = crds(folder), tenants(folder, other or CASES)
    policies = [item for objects in rendered.values() for item in objects if is_policy(item)]
    everything = cases(other or CASES)
    todo = [case for case in everything if case["operation"] == "create" and not case["live"] and not (other and case["refused"])]
    batches = {}
    for case in todo:
        batches.setdefault(case["as"], []).append(case)
    names = [(case["as"], *key(case["object"])) for case in todo]
    double = {name for name in names if names.count(name) > 1}
    if double:
        sys.exit(f"Error: two cases create the same object: {double}")
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        results = pool.map(lambda item: (item[0], kyverno(folder, crd_file, policies, [case["object"] for case in item[1]], caller(item[0]), labels(rendered))), batches.items())
        results = dict(results)
    bad, used = 0, set()
    for who, batch in batches.items():
        for case in batch:
            hits = [result for result in results[who] if result[1] == key(case["object"])]
            used |= {result[0] for result in hits if result[2] in ("pass", "fail")}
            messages = [message or status for _, _, status, message in hits if status in ("fail", "error")]
            bad += not verdict(case, messages)
            if case["refused"] is None and not case["as"].startswith("system:") and not any(status == "pass" for *_, status, _ in hits):
                print("  FAIL  ... no policy looked at it")
                bad += 1
    print(f"\n{len(todo) - bad} ok, {bad} failed. {len(everything) - len(todo)} left out: {'refused there' if other else 'changes and deletions, only on a cluster: test-policies.py live'}")
    if not other:
        # One that only looks at changes and deletions has its cases in `live`.
        unused = {item["metadata"]["name"] for item in policies if "acme" in item["metadata"]["name"] and any("CREATE" in rule["operations"]
                  for rule in item["spec"].get("matchConstraints", {}).get("resourceRules", []))} - used
        if unused:
            print(f"FAIL  policies without a case: {', '.join(sorted(unused))}")
        bad += example(folder, crd_file, policies, rendered)
    return bool(bad) or (not other and bool(unused))


def manifests(folder, out):
    crd_file, rendered = crds(folder), tenants(folder)
    policies = [item for objects in rendered.values() for item in objects if is_policy(item)]
    known = {(item["spec"]["group"], item["spec"]["names"]["kind"]) for item in yaml(None, crd_file)}
    objects, left_out = {}, {}
    for path in sorted(glob.glob(f"{out}/manifests/*.json")):
        namespace = json.load(open(path.replace("/manifests/", "/apps/"), encoding="utf-8"))["spec"]["destination"].get("namespace", "")
        for line in open(path, encoding="utf-8"):
            item = json.loads(line)
            item["metadata"].setdefault("namespace", namespace)
            objects.setdefault(key(item), item)
    platform = len(objects)
    for items in rendered.values():
        for item in items:
            if not is_policy(item):
                objects.setdefault(key(item), item)
    for name, item in list(objects.items()):
        group = item["apiVersion"].rpartition("/")[0]
        # The CLI has to know a kind. Without a policy for its group there is nothing to look at.
        if "." in group and not group.endswith("k8s.io") and (group, item["kind"]) not in known or item["kind"].startswith(("CustomResourceDefinition", "MutatingAdmissionPolicy")):
            left_out[item["kind"]] = left_out.get(item["kind"], 0) + 1
            del objects[name]
    controller = caller("system:serviceaccount:argocd:argocd-application-controller")
    results = kyverno(folder, crd_file, policies, list(objects.values()), controller, labels(rendered))
    refused = [result for result in results if result[2] in ("fail", "error")]
    for policy, item, _, message in refused:
        print(f"  FAIL  {policy} refuses {' '.join(item)}: {message}")
    # The same run has to see something that isn't allowed, or it proves nothing.
    control = {"apiVersion": "v1", "kind": "Service", "metadata": {"name": "control", "namespace": "acme-shop"}, "spec": {"type": "ExternalName", "externalName": "x.example.test"}}
    seen = [result for result in kyverno(folder, crd_file, policies, [control], controller, labels(rendered)) if result[2] == "fail"]
    if not seen:
        print("  FAIL  the control wasn't refused")
    print(f"{len(objects)} objects ({platform} of the platform, the others for the dummy tenants), {len(refused)} refused, {len({r[1] for r in results if r[2] == 'pass'})} checked by a policy and allowed.")
    if left_out:
        print(f"Left out, because the CLI doesn't know the kind: {', '.join(f'{count} {kind}' for kind, count in sorted(left_out.items()))}")
    return bool(refused) or not seen


def kubectl(*args, item=None, user=None):
    who = [] if user is None else [f"--as={user['username']}", *(f"--as-group={group}" for group in user["groups"]),
                                     *(f"--as-user-extra={key}={value}" for key, values in user.get("extra", {}).items() for value in values)]
    return run("kubectl", *args, *who, *(["-f", "-"] if item else []), stdin=json.dumps(item) if item else None, check=False)


def live(folder):
    context = run("kubectl", "config", "current-context").stdout.strip()
    if not context.startswith("kind-") or kubectl("get", "namespace", "argocd").returncode == 0:
        sys.exit(f"Error: {context} isn't an empty kind cluster.")
    rendered, everything = tenants(folder), cases()

    def apply(items, what):
        out = kubectl("apply", "--server-side", "--force-conflicts", item={"apiVersion": "v1", "kind": "List", "items": items})
        if out.returncode:
            sys.exit(f"Error: {what}: {out.stderr[-3000:]}")

    print("==> CRDs, namespaces, policies and rights...")
    definitions = yaml(None, crds(folder))
    apply([{**item, "spec": {**item["spec"], "conversion": {"strategy": "None"}}} for item in definitions], "the CRDs")
    run("kubectl", "wait", "crd", "--all", "--for=condition=Established", "--timeout=90s")
    apply([{"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": name}} for name in shared(rendered)], "namespaces")
    # The jobs for data would wait for products that aren't here: test-grants.py runs them.
    items = [item for objects in rendered.values() for item in objects if item["kind"] not in ("AppProject", "ApplicationSet", "Job", "WorkerPool")]
    for wave in sorted({int(item["metadata"].get("annotations", {}).get("argocd.argoproj.io/sync-wave", 0)) for item in items}):
        apply([item for item in items if int(item["metadata"].get("annotations", {}).get("argocd.argoproj.io/sync-wave", 0)) == wave], f"wave {wave}")
    accounts = {case["as"] for case in everything if case["as"].startswith("system:serviceaccount:")}
    subject = lambda name: {"kind": "ServiceAccount", "namespace": name.split(":")[2], "name": name.split(":")[3]}
    apply([{"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": "test-platform"}, "subjects": [subject(name) for name in sorted(accounts)],
            "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"}},
           # The pods of a gate, as if RBAC had failed: who makes a request can't get the right to change it.
           {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "test-gate", "namespace": "acme-gate"}, "subjects": [subject(caller("pod:acme-gate")["username"]),
            subject(caller("pod:acme-shop")["username"]), subject(caller("pod:globex-gate")["username"])], "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"}},
           {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "test-gate", "namespace": "globex-gate"}, "subjects": [subject(caller("pod:globex-gate")["username"])],
            "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"}},
           # A pod with all the rights that the tenant can give it, and the tenants without a grant.
           {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "test-pod", "namespace": "acme-shop"}, "subjects": [subject(caller("pod:acme-shop")["username"])],
            "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "tenant-deployer"}},
           # The same for the content of the realm: in the namespace keycloak a tenant's account has no right to ConfigMaps.
           {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "test-realm-content", "namespace": "keycloak"}, "subjects": [subject(caller("acme")["username"])],
            "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "edit"}},
           # Kubernetes refuses a pod whose account doesn't exist, before the policies.
           {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": "orders", "namespace": "acme-shop"}},
           *({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "test-no-grant", "namespace": name}, "subjects": [subject(caller("umbrella")["username"])],
              "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"}} for name in ("kafka", "keycloak"))], "rights")

    warnings = 0
    for _ in range(20):
        found = json.loads(run("kubectl", "get", "validatingadmissionpolicies", "-o", "json").stdout)["items"]
        if all(item.get("status", {}).get("observedGeneration") == item["metadata"]["generation"] for item in found):
            break
        time.sleep(1)
    for item in found:
        for warning in item.get("status", {}).get("typeChecking", {}).get("expressionWarnings", []):
            if item["metadata"]["name"].startswith("tenant-acme-"):
                print(f"  warning of the type check: {item['metadata']['name']} {warning['fieldRef']}: {warning['warning'][:600]}")
                warnings += 1
    time.sleep(5)  # until the API server uses them
    # A limit on a custom resource counts only after the quota controller has found the CRD, which it looks for every 30 seconds.
    # Before that, everything of the kind is refused. An old quota is counted again after minutes, a new one at once.
    quotas = [item for item in items if item["kind"] == "ResourceQuota" and any(name.startswith("count/") for name in item["spec"]["hard"])]
    for _ in range(30):
        status = [json.loads(kubectl("-n", item["metadata"]["namespace"], "get", "resourcequota", item["metadata"]["name"], "-o", "json").stdout).get("status", {}) for item in quotas]
        late = [item for item, found in zip(quotas, status) if set(item["spec"]["hard"]) - set(found.get("used", {}))]
        if not late:
            break
        for item in late:
            kubectl("-n", item["metadata"]["namespace"], "delete", "resourcequota", item["metadata"]["name"])
        apply(late, "quotas")
        time.sleep(4)
    else:
        sys.exit("Error: Kubernetes doesn't count the workflows of a gate.")

    def attempt(case):
        user, operation = caller(case["as"]), case["operation"]
        if operation != "create":
            out = kubectl("create", item=case["old"], user=caller(case["by"]) if "by" in case else None)
            if out.returncode:
                return [f"BEFORE THE TEST: {out.stderr.strip()}"]
        if operation == "create":
            out = kubectl("create", "--dry-run=server", item=case["object"], user=user)
        elif operation == "update":
            out = kubectl("replace", item=case["object"], user=user)
        elif operation == "deletecollection":  # all of a kind at once; the label keeps the others out of it
            out = kubectl("delete", "--raw", f"{case['path']}?labelSelector=case%3D{case['old']['metadata']['name']}", user=user)
        else:
            out = kubectl("delete", "--wait=false", item=case["old"], user=user)
        return [] if out.returncode == 0 else [out.stderr.strip()]

    print("==> The cases...")
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        results = list(pool.map(attempt, everything))
    bad = 0
    for case, messages in zip(everything, results):
        if messages and case["refused"] and "ValidatingAdmissionPolicy" not in messages[0]:
            messages = [f"refused, but not by a policy: {messages[0]}"]
            case = {**case, "refused": "ValidatingAdmissionPolicy '"}
        bad += not verdict(case, messages)

    print("==> Deleting a namespace with a database...")
    database = next(case["old"] for case in everything if case["policy"] == "databases" and case["operation"] == "delete" and case["refused"])
    there = kubectl("-n", "acme-shop", "get", "clusters.postgresql.cnpg.io", database["metadata"]["name"], "-o", "name").stdout.strip()
    out = kubectl("delete", "namespace", "acme-shop", "--timeout=60s", user=ADMIN)
    if there and out.returncode == 0:
        print(f"  ok    acme-shop is gone, with {there}")
    else:
        print(f"  FAIL  acme-shop: database {there or 'missing before'}, {out.stderr.strip()}")
        bad += 1
    print(f"\n{len(everything) + 1 - bad} ok, {bad} failed, {warnings} warnings")
    return bool(bad)


if __name__ == "__main__":
    action, arguments = (sys.argv[1:2] or [""])[0], sys.argv[2:]
    if (action, len(arguments)) not in (("cli", 0), ("cli", 1), ("manifests", 1), ("live", 0)):
        sys.exit(__doc__)
    with tempfile.TemporaryDirectory() as folder_:
        sys.exit(1 if {"cli": cli, "manifests": manifests, "live": live}[action](folder_, *arguments) else 0)
