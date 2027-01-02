#!/usr/bin/env python3
"""Test the health rules that Argo CD gets from us for databases (infrastructure/bootstrap/values.yaml), without a cluster.

  test-health.py

It runs each case below through the rule with the CLI of the Argo CD version that the chart installs, in a container.
Needs helm, yq and docker.
"""
import concurrent.futures
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
TENANT, PLATFORM = "acme-orders", "kind-keycloak-db"
HEALTHY, EMPTY = "Cluster in healthy state", "rpc error: code = Unknown desc = unexpected failure invoking barman-cloud-wal-archive: exit status 1"
FENCED = {"cnpg.io/fencedInstances": '["*"]'}


def condition(kind, status, message="x"):
    return {"type": kind, "status": str(status), "reason": "x", "message": message, "lastTransitionTime": "2027-01-01T00:00:00Z"}


OK, FAILS = condition("ContinuousArchiving", True), condition("ContinuousArchiving", False, EMPTY)
# what, application, status of the Cluster, more annotations, expected health, part of the message
CASES = [
    ("just created", TENANT, None, {}, "Progressing", "Waiting for the CloudNativePG operator"),
    ("in its first seconds", TENANT, {"phase": "Setting up primary"}, {}, "Progressing", ""),
    ("no room for its volume", TENANT, {"conditions": [condition("Initialized", False)]}, {}, "Progressing", "Waiting for the first instance"),
    ("being restored", TENANT, {"phase": "Setting up primary", "conditions": [condition("Ready", False)]}, {}, "Progressing", ""),
    ("runs and archives", TENANT, {"phase": HEALTHY, "readyInstances": 1, "conditions": [OK]}, {}, "Healthy", ""),
    ("archiving fails", TENANT, {"phase": HEALTHY, "readyInstances": 1, "conditions": [condition("ContinuousArchiving", False, "no route to host")]}, {}, "Degraded", "no route to host"),
    ("empty after a rebuild of the cluster", TENANT, {"phase": HEALTHY, "readyInstances": 1, "conditions": [FAILS]}, {}, "Degraded", "another database had this name before"),
    ("the same, of the platform", PLATFORM, {"phase": HEALTHY, "readyInstances": 1, "conditions": [FAILS]}, {}, "Healthy", "another database had this name before"),
    ("a tenant whose name begins like an environment", "kindred-orders", {"phase": HEALTHY, "readyInstances": 1, "conditions": [FAILS]}, {}, "Degraded", ""),
    ("fenced, Postgres still runs", TENANT, {"phase": HEALTHY, "readyInstances": 1, "conditions": [OK]}, FENCED, "Progressing", "waiting until Postgres has stopped"),
    ("fenced and stopped", TENANT, {"phase": "Waiting for the instances to become active", "conditions": [OK]}, FENCED, "Healthy", "Postgres is stopped"),
    ("fenced and stopped, archiving fails", TENANT, {"phase": HEALTHY, "readyInstances": 0, "conditions": [FAILS]}, FENCED, "Healthy", "Postgres is stopped"),
    ("only one instance fenced", TENANT, {"phase": HEALTHY, "readyInstances": 1, "conditions": [FAILS]}, {"cnpg.io/fencedInstances": '["orders-g1-2"]'}, "Degraded", ""),
    ("going to sleep", TENANT, {"phase": HEALTHY, "conditions": [OK, condition("cnpg.io/hibernation", False, "stopping")]}, {"cnpg.io/hibernation": "on"}, "Progressing", "stopping"),
    ("asleep", TENANT, {"phase": HEALTHY, "conditions": [condition("cnpg.io/hibernation", True, "Cluster has been hibernated")]}, {"cnpg.io/hibernation": "on"}, "Suspended", "hibernated"),
    ("asleep and fenced, its archiving failed", TENANT, {"phase": HEALTHY, "conditions": [FAILS, condition("cnpg.io/hibernation", True, "Cluster has been hibernated")]}, {**FENCED, "cnpg.io/hibernation": "on"}, "Suspended", ""),
    ("of the platform, going to sleep", PLATFORM, {"phase": HEALTHY, "conditions": [condition("cnpg.io/hibernation", False, "stopping")]}, {}, "Degraded", ""),
    ("stopped by hand for the operator", TENANT, {"phase": HEALTHY, "conditions": [FAILS]}, {"cnpg.io/reconciliationLoop": "disabled"}, "Suspended", ""),
]


def run(*args, stdin=None):
    out = subprocess.run(args, input=stdin, capture_output=True, text=True, check=False, timeout=300)
    if out.returncode:
        sys.exit(f"Error: {' '.join(args[:4])}...: {(out.stderr.strip() or out.stdout.strip())[-2000:]}")
    return out.stdout


def main():
    values = json.loads(run("yq", "-o", "json", ".", f"{ROOT}/infrastructure/bootstrap/values.yaml"))
    rules = {name: text for name, text in values["argo-cd"]["configs"]["cm"].items() if name.startswith("resource.customizations.")}
    version = run("yq", ".appVersion", f"{ROOT}/infrastructure/charts/argo-cd/Chart.yaml").strip()
    image = os.environ.get("ARGOCD_IMAGE", f"quay.io/argoproj/argocd:{version}")
    with tempfile.TemporaryDirectory() as folder:
        os.chmod(folder, 0o755)
        with open(f"{folder}/cm.yaml", "w", encoding="utf-8") as file:
            json.dump({"apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": "argocd-cm", "namespace": "argocd", "labels": {"app.kubernetes.io/part-of": "argocd"}}, "data": rules}, file)
        for number, (_, app, status, annotations, *_) in enumerate(CASES):
            item = {"apiVersion": "postgresql.cnpg.io/v1", "kind": "Cluster", "spec": {"instances": 1}, "metadata": {"name": "orders-g1", "namespace": "acme-orders",
                    "annotations": {"argocd.argoproj.io/tracking-id": f"{app}:postgresql.cnpg.io/Cluster:acme-orders/orders-g1", **annotations}}}
            with open(f"{folder}/{number}.yaml", "w", encoding="utf-8") as file:
                json.dump(item if status is None else {**item, "status": status}, file)
        # One container for all cases: starting it takes longer than a case.
        script = f"cd /cases; for i in $(seq 0 {len(CASES) - 1}); do argocd admin settings resource-overrides health $i.yaml --argocd-cm-path cm.yaml >/tmp/$i 2>&1 & done; wait; for i in $(seq 0 {len(CASES) - 1}); do echo \"=== $i\"; cat /tmp/$i; done"
        said = run("docker", "run", "--rm", "--network", "none", "-v", f"{folder}:/cases:ro", "--entrypoint", "bash", image, "-c", script)
    bad = 0
    for part, (what, app, _, _, health, message) in zip(said.split("=== ")[1:], CASES):
        got = {line.partition(":")[0].strip(): line.partition(":")[2].strip() for line in part.splitlines() if ":" in line}
        right = got.get("STATUS") == health and message in part
        bad += not right
        print(f"  {'ok   ' if right else 'FAIL '} {app}: {what}: {got.get('STATUS')}" + ("" if right else f", expected {health} with `{message}`: {part}"))
    print(f"\n{len(CASES) - bad} ok, {bad} failed")
    return bool(bad)


if __name__ == "__main__":
    if sys.argv[1:]:
        sys.exit(__doc__)
    sys.exit(main())
