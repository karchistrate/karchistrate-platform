#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Test the golden-path charts on an empty, throwaway kind cluster, with chainsaw: real gateways, CloudNativePG and NetworkPolicies, and
# stand-ins for Keycloak and for Substrate's issuer, which only publish their keys.
#
# Usage:
#   kind create cluster --name golden-path --kubeconfig /tmp/golden-path.kubeconfig --config scripts/golden-path/chainsaw/kind.yaml
#   export KUBECONFIG=/tmp/golden-path.kubeconfig
#   scripts/golden-path/chainsaw.sh run              # setup, and then the tests. About four minutes
#   scripts/golden-path/chainsaw.sh setup|test       # one of them: `test` can run again after a change of a chart
#   kind delete cluster --name golden-path --kubeconfig /tmp/golden-path.kubeconfig
#
#   app      a program behind the platform's gateway: only a token for it, from somebody with the role, comes in
#   database a program with a database: it connects with what the chart gives it, checks the certificate, and has an account of its own
#   mcp      a server behind agentgateway: each agent sees its own tools, and nobody can go around the gateway
#   schemas  the API server takes everything that the cases of test.py make (kubectl apply --dry-run=server)
# Backups and restores need more than this: scripts/staging/database-test.sh.
#
# CRDS=<file> keeps the downloaded CRDs for the next run. Needs helm, kubectl, yq, jq, openssl, python3, curl and chainsaw (scripts/prereqs/install-chainsaw.sh).
# ---------------------------------------------------------------------------
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHARTS="$ROOT/infrastructure/charts"
usage() { sed -n '/^# Usage:/,/^# CRDS/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
[[ $# -eq 1 && "$1" =~ ^(run|setup|test)$ ]] || usage
CONTEXT="$(kubectl config current-context)"
if [[ "$CONTEXT" != kind-* ]] || kubectl get namespace argocd >/dev/null 2>&1; then echo "Error: $CONTEXT isn't an empty kind cluster." >&2; exit 1; fi
# shellcheck source=SCRIPTDIR/../lib/gateway-versions.sh
source "$ROOT/scripts/lib/gateway-versions.sh"
# What the tenant's ApplicationSet passes to a chart. The registry has PostgreSQL, and the programs here are Python from Docker Hub.
export DOMAIN=kind.example.test
export PLATFORM='{"environment":"kind","tenant":"acme","domain":"kind.example.test","registry":"ghcr.io/cloudnative-pg","snapshots":"gs://ate-snapshots/"}'
export FILES="$HERE/chainsaw/files" ROOT
WORK="$(mktemp -d)"; export WORK
trap 'rm -rf "${WORK:?}"' EXIT

# shellcheck source=SCRIPTDIR/chainsaw/files/lib.sh
source "$FILES/lib.sh"
apply() { kubectl apply --server-side --force-conflicts -f - >/dev/null; }
again() { local _; for _ in $(seq 1 30); do ! "$@" 2>"$WORK/again.$BASHPID" || return 0; sleep 3; done; cat "$WORK/again.$BASHPID" >&2; return 1; }
chart() { helm template "$1" "$2" -n "$3" --no-hooks "${@:4}" | into "$3"; } # <release> <chart> <namespace> <flags>...
# <function>...: all at the same time. What one of them says is shown if it fails.
together() {
  local one failed="" pids=()
  for one in "$@"; do "$one" >"$WORK/$one.log" 2>&1 & pids+=("$!"); done
  for one in "$@"; do wait "${pids[0]}" || { failed=1; echo "FAIL  $one" >&2; tail -20 "$WORK/$one.log" >&2; }; pids=("${pids[@]:1}"); done
  [[ -z "$failed" ]] || exit 1
}

crds() { # the same as for test-policies.py live
  python3 - "$ROOT" "$WORK" <<'PY'
import importlib.util, json, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("policies", f"{sys.argv[1]}/scripts/staging/test-policies.py")
policies = importlib.util.module_from_spec(spec); spec.loader.exec_module(policies)
items = policies.yaml(None, policies.crds(sys.argv[2]))
with open(f"{sys.argv[2]}/crds.json", "w", encoding="utf-8") as file:
    json.dump({"apiVersion": "v1", "kind": "List", "items": [{**item, "spec": {**item["spec"], "conversion": {"strategy": "None"}}} for item in items]}, file)
PY
  kubectl apply --server-side --force-conflicts -f "$WORK/crds.json"
  kubectl wait --for=condition=Established --timeout=60s -f "$WORK/crds.json"
}
document() { # the tenant's namespaces with their network rules, and its right to Keycloak's keys, as the platform makes them
  python3 - "$ROOT" "$WORK" <<'PY'
import importlib.util, json, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("policies", f"{sys.argv[1]}/scripts/staging/test-policies.py")
policies = importlib.util.module_from_spec(spec); spec.loader.exec_module(policies)
tenant = [item for item in policies.tenants(sys.argv[2])["acme"] if item["kind"] in ("Namespace", "NetworkPolicy", "ReferenceGrant")]
with open(f"{sys.argv[2]}/tenant.json", "w", encoding="utf-8") as file:
    json.dump({"apiVersion": "v1", "kind": "List", "items": sorted(tenant, key=lambda item: item["kind"])}, file)
PY
}
namespaces() {
  local name
  for name in cert-manager cnpg-system kgateway-system agentgateway-system agentgateway ate-system keycloak kafka; do printf -- '---\napiVersion: v1\nkind: Namespace\nmetadata: {name: %s}\n' "$name"; done | apply
}
keys() { python3 "$FILES/keys.py" "$WORK" "$DOMAIN"; }
certificates() { chart cert-manager "$CHARTS/cert-manager" cert-manager; }
postgres() { chart cnpg "$CHARTS/cloudnative-pg-operator" cnpg-system; }
barman() { again chart plugin-barman-cloud "$CHARTS/plugin-barman-cloud" cnpg-system; } # after cert-manager's webhook
kgateway() {
  chart kgateway oci://cr.kgateway.dev/kgateway-dev/charts/kgateway kgateway-system --version "$KGATEWAY_VERSION"
  kubectl -n kgateway-system create secret tls platform-tls --cert="$WORK/gateway-tls.crt" --key="$WORK/gateway-tls.key" --dry-run=client -o yaml | apply
  kubectl apply --server-side --force-conflicts -f "$ROOT/kind/scripts/gatewayclass-kgateway.yaml"
  apply <<'YAML'
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata: {name: platform-gateway, namespace: kgateway-system}
spec:
  gatewayClassName: kgateway
  listeners: [{name: https, protocol: HTTPS, port: 443, allowedRoutes: {namespaces: {from: All}}, tls: {mode: Terminate, certificateRefs: [{name: platform-tls}]}}]
YAML
}
agentgateway() { # with the platform's own gateway and its rule, which is for Keycloak's tokens
  chart agentgateway "$CHARTS/agentgateway" agentgateway-system
  local file
  for file in gateway keycloak-jwt-policy; do sed "s/\${settings.domain}/$DOMAIN/g" "$ROOT/infrastructure/environments/kind/agentgateway/manifests/$file.yaml" | apply; done
}
tenant() {
  kubectl apply --server-side --force-conflicts -f "$WORK/tenant.json"
  # trust-manager isn't here. On the platform it copies the CA into the namespaces with this label.
  [[ "$(kubectl get namespace acme-shop -o json | jq -r '.metadata.labels["platform.karchistrate.dev/substrate-trust-bundle"]')" == true ]] || { echo "acme-shop doesn't get Substrate's CA"; return 1; }
  kubectl -n acme-shop create configmap substrate-ca-bundle --from-file=ca.crt="$WORK/ca.crt" --dry-run=client -o yaml | apply
  kubectl -n acme-shop create secret generic platform-ca-bundle --from-file=ca.crt="$WORK/ca.crt" --dry-run=client -o yaml | apply # RustFS isn't here, so nothing is archived
  # Another program of the tenant in the same namespace, without a gateway.
  kubectl -n acme-shop create configmap files --from-file="$FILES/server.py" --from-file="$FILES/client.py" --dry-run=client -o yaml | apply
  { pod acme-shop neighbour 8080 '[python3, /files/server.py, shop]' '{name: none, emptyDir: {}}' '{name: none, mountPath: /none}'
    printf -- '---\napiVersion: v1\nkind: Service\nmetadata: {name: neighbour, namespace: acme-shop}\nspec: {selector: {app: neighbour}, ports: [{port: 8080}]}\n'
  } >"$WORK/neighbour.yaml"
  kubectl delete --ignore-not-found --now -f "$WORK/neighbour.yaml" >/dev/null
  again kubectl apply -f "$WORK/neighbour.yaml"
  kubectl -n acme-shop create secret generic acme-orders --type=kubernetes.io/basic-auth --from-literal=username=orders --from-literal=password=only-for-this-test --dry-run=client -o yaml | apply
}
pod() { # <namespace> <name> <port> <what it runs> <volumes> <mounts>
  cat <<YAML
---
apiVersion: v1
kind: Pod
metadata: {name: $2, namespace: $1, labels: {app: $2}}
spec:
  terminationGracePeriodSeconds: 1
  containers: [{name: main, image: "python:3.13-slim", command: $4, env: [{name: PORT, value: "$3"}], volumeMounts: [{name: files, mountPath: /files}, $6]}]
  volumes: [{name: files, configMap: {name: files}}, $5]
YAML
}
stand_ins() { # the two issuers, and a caller: in ate-system, from where the connections of all agents come
  local namespace
  for namespace in keycloak ate-system; do kubectl -n "$namespace" create configmap files --from-file="$FILES/server.py" --from-file="$FILES/client.py" --dry-run=client -o yaml | apply; done
  kubectl -n keycloak create configmap keys --from-file=jwks.json="$WORK/keycloak.json" --dry-run=client -o yaml | apply
  kubectl -n ate-system create configmap keys --from-file=jwks.json="$WORK/substrate.json" --dry-run=client -o yaml | apply
  kubectl -n ate-system create secret tls tls --cert="$WORK/idp-tls.crt" --key="$WORK/idp-tls.key" --dry-run=client -o yaml | apply
  kubectl -n ate-system create secret generic tokens --from-file="$WORK/tokens" --dry-run=client -o yaml | apply
  kubectl -n ate-system create configmap ca --from-file="$WORK/ca.crt" --dry-run=client -o yaml | apply
  { pod keycloak keycloak 8080 '[python3, /files/server.py, keys]' '{name: keys, configMap: {name: keys}}' '{name: keys, mountPath: /keys}'
    pod ate-system idp 8443 '[python3, /files/server.py, keys]' '{name: keys, configMap: {name: keys}}, {name: tls, secret: {secretName: tls}}' '{name: keys, mountPath: /keys}, {name: tls, mountPath: /tls}'
    pod ate-system caller 1 '[sleep, infinity]' '{name: tokens, secret: {secretName: tokens}}, {name: ca, configMap: {name: ca}}' '{name: tokens, mountPath: /tokens}, {name: ca, mountPath: /ca}'
    printf -- '---\napiVersion: v1\nkind: Service\nmetadata: {name: keycloak-service, namespace: keycloak}\nspec: {selector: {app: keycloak}, ports: [{port: 8080}]}\n'
    printf -- '---\napiVersion: v1\nkind: Service\nmetadata: {name: idp, namespace: ate-system}\nspec: {selector: {app: idp}, ports: [{port: 443, targetPort: 8443}]}\n'
  } >"$WORK/pods.yaml"
  kubectl delete --ignore-not-found --now -f "$WORK/pods.yaml" >/dev/null
  again kubectl apply -f "$WORK/pods.yaml" # the ServiceAccount of a new namespace takes a moment
}
up() { # everything runs, and both gateways have an address
  local namespace
  again kubectl -n kgateway-system get deployment platform-gateway
  again kubectl -n agentgateway get deployment agentgateway
  for namespace in cert-manager cnpg-system kgateway-system agentgateway-system agentgateway; do kubectl -n "$namespace" wait deployment --all --for=condition=Available --timeout=300s; done
  kubectl wait pod/keycloak -n keycloak --for=condition=Ready --timeout=120s
  kubectl wait pod/neighbour -n acme-shop --for=condition=Ready --timeout=120s
  kubectl wait pod/idp pod/caller -n ate-system --for=condition=Ready --timeout=120s
}

if [[ "$1" != test ]]; then
  echo "==> $(date +%T) CRDs, keys and namespaces..."; together crds document keys namespaces
  echo "==> $(date +%T) Operators, gateways and stand-ins..."; together certificates postgres barman kgateway agentgateway tenant stand_ins
  echo "==> $(date +%T) Waiting until they run..."; together up
fi
[[ "$1" != setup ]] || exit 0
echo "==> $(date +%T) The tests"
packages() { "$HERE/package.sh" "$WORK/packages"; }
objects() { "$HERE/test.py" objects "$WORK/objects"; }
together packages objects
chainsaw test --no-color --config "$HERE/chainsaw/config.yaml" --test-dir "$HERE/chainsaw"
