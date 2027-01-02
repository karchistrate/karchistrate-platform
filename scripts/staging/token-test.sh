#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Prove that a token of Keycloak works only at the service it is meant for, with only the roles for it (docs/adr/0020).
# Run it with every upgrade of Keycloak, agentgateway, kgateway, OpenSearch, Polaris, RustFS and oauth2-proxy (infrastructure/UPGRADING.md).
#
# Usage:
#   scripts/staging/token-test.sh check      # on any cluster with the platform. What isn't deployed is skipped. Half a minute
#   scripts/staging/token-test.sh session    # kagent's and Agent Registry's sign-in stay usable while their tokens expire. 11 minutes
#   scripts/staging/token-test.sh setup      # an empty kind cluster gets what the two need. About three minutes:
#       kind create cluster --name tokens --kubeconfig /tmp/tokens.kubeconfig --config scripts/golden-path/chainsaw/kind.yaml
#       export KUBECONFIG=/tmp/tokens.kubeconfig
#
# check adds three people, three clients and a tenant's role to the realm, all with the name token-test-*, and takes them away again.
# It goes through the public gateway and through agentgateway, with port-forwards, as an administrator of the cluster.
#
# setup deploys the platform's own files for kind, and stand-ins for the rest: PostgreSQL without an operator, Secrets instead of vaults, and a
# small web server as kagent, Agent Registry and Spark Connect. So their own behavior is tested only on the full platform.
#
# KUBECONFIG has to lead to the cluster. Needs kubectl, python3 and yq; setup also helm, openssl, curl and jq.
# ---------------------------------------------------------------------------
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
case "${1:-}:$#" in check:1 | session:1 | setup:1) ;; *) sed -n '/^# Usage:/,/^# setup deploys/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2 ;; esac
[[ "$1" == setup ]] || exec python3 -B "$HERE/token-test/check.py" "$1"

CONTEXT="$(kubectl config current-context)"
if [[ "$CONTEXT" != kind-* ]] || kubectl get namespace keycloak >/dev/null 2>&1; then echo "Error: $CONTEXT isn't an empty kind cluster." >&2; exit 1; fi
# shellcheck source=SCRIPTDIR/../lib/gateway-versions.sh
source "$ROOT/scripts/lib/gateway-versions.sh"
CHARTS="$ROOT/infrastructure/charts" KIND="$ROOT/infrastructure/environments/kind"
# shellcheck source=SCRIPTDIR/../lib/settings.sh
REGISTRY="$(source "$ROOT/scripts/lib/settings.sh"; setting registry)" # in a shell of its own: that file has a function settings, too
DOMAIN=kind.example.test
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

apply() { kubectl apply --server-side --force-conflicts -f - >/dev/null; }
again() { local _; for _ in $(seq 1 40); do ! "$@" 2>"$WORK/again.$BASHPID" || return 0; sleep 3; done; cat "$WORK/again.$BASHPID" >&2; return 1; }
settings() { sed -e "s/\${settings.domain}/$DOMAIN/g" -e "s#\${settings.registry}#$REGISTRY#g" -e "s/\${settings.namePrefix}/tokens/g"; }
# <file> [<expression>]: a file of the platform, without what nothing here could bring up
platform() {
  # shellcheck disable=SC2016 # yq's
  settings <"$KIND/$1" | yq "select(.kind != \"ExternalSecret\" and .kind != \"SecretStore\" and .kind != \"NetworkPolicy\" and .kind != \"PodDisruptionBudget\") | ${2:-.}" | apply
}
secret() { kubectl create secret generic "$2" -n "$1" "${@:3}" --dry-run=client -o yaml | apply; } # <namespace> <name> --from-...
word() { openssl rand -hex 16; }
together() { # <function>...: all at the same time. What one of them says is shown if it fails.
  local one failed="" pids=()
  for one in "$@"; do "$one" >"$WORK/$one.log" 2>&1 & pids+=("$!"); done
  for one in "$@"; do wait "${pids[0]}" || { failed=1; echo "FAIL  $one" >&2; tail -20 "$WORK/$one.log" >&2; }; pids=("${pids[@]:1}"); done
  [[ -z "$failed" ]] || exit 1
}

crds() {
  kubectl apply --server-side -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/$GATEWAY_API_VERSION/experimental-install.yaml"
  helm template x oci://cr.kgateway.dev/kgateway-dev/charts/kgateway-crds --version "$KGATEWAY_VERSION" --include-crds | apply
}
more_crds() {
  helm template x "$CHARTS/agentgateway-crds" --include-crds | apply
  yq 'select(.kind == "CustomResourceDefinition")' "$ROOT/infrastructure/products/keycloak/operator/keycloak-operator.yaml" | apply
}
certificates() { # one CA for the gateway, OpenSearch's clients and RustFS
  local names="DNS:*.$DOMAIN,DNS:rustfs-svc.rustfs.svc.cluster.local"
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout "$WORK/ca.key" -out "$WORK/ca.crt" -subj "/CN=token-test" -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign"
  openssl req -new -newkey rsa:2048 -nodes -keyout "$WORK/tls.key" -subj "/CN=platform" |
    openssl x509 -req -days 30 -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -set_serial 1 -extfile <(printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\n' "$names") -out "$WORK/tls.crt"
}
namespaces() {
  local name
  for name in keycloak keycloak-system kgateway-system agentgateway agentgateway-system opensearch kagent-system agentregistry polaris spark rustfs; do printf -- '---\napiVersion: v1\nkind: Namespace\nmetadata: {name: %s}\n' "$name"; done | apply
  # The platform's own storage class, here the one that kind brings.
  kubectl get storageclass standard -o json | jq '.metadata = {name: "local-path"}' | apply
  # So that a service can read the keys of the cluster's ServiceAccounts, as on the platform.
  printf 'apiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRoleBinding\nmetadata: {name: token-test-issuer}\nroleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: "system:service-account-issuer-discovery"}\nsubjects: [{apiGroup: rbac.authorization.k8s.io, kind: Group, name: "system:unauthenticated"}]\n' | apply
}
dns() { # as kind/scripts/deploy-kgateway.sh does it
  kubectl -n kube-system get configmap coredns -o json | jq --arg line "    rewrite name iam.$DOMAIN platform-gateway.kgateway-system.svc.cluster.local" \
    '.data.Corefile |= sub("\\.:53 \\{\n"; ".:53 {\n" + $line + "\n") | del(.metadata.managedFields, .metadata.resourceVersion)' | apply
  kubectl -n kube-system rollout restart deployment coredns
}
kgateway() {
  helm template kgateway oci://cr.kgateway.dev/kgateway-dev/charts/kgateway -n kgateway-system --no-hooks --version "$KGATEWAY_VERSION" | kubectl apply -n kgateway-system --server-side --force-conflicts -f -
  kubectl -n kgateway-system create secret tls platform-tls --cert="$WORK/tls.crt" --key="$WORK/tls.key" --dry-run=client -o yaml | apply
  apply <"$ROOT/kind/scripts/gatewayclass-kgateway.yaml"
  settings <"$ROOT/kind/scripts/platform-gateway.yaml" | yq '.spec.listeners |= map(select(.name == "http" or .name == "https"))' | apply
}
agentgateway() {
  helm template agentgateway "$CHARTS/agentgateway" -n agentgateway-system --no-hooks | kubectl apply -n agentgateway-system --server-side --force-conflicts -f -
  platform agentgateway/manifests/gateway.yaml
  platform agentgateway/manifests/keycloak-jwt-policy.yaml
}
keycloak() {
  local password admin operator realm
  password="$(word)" admin="$(word)" operator="$(word)" realm="$(word)"
  secret keycloak keycloak-db-app --from-literal=username=keycloak --from-literal=password="$password"
  secret keycloak keycloak-bootstrap-admin --from-literal=username=admin --from-literal=password="$admin"
  secret keycloak keycloak-admin --from-literal=client-id=keycloak-operator --from-literal=client-secret="$operator" --from-literal=clientId=keycloak-operator --from-literal=clientSecret="$operator"
  secret keycloak keycloak-realm-seed --from-literal=platform-admin-password="$(word)" --from-literal=limited-user-password="$(word)" --from-literal=argocd-oidc-client-secret="$(word)" --from-literal=realm-reconciler-client-secret="$realm"
  secret keycloak keycloak-realm-reconciler --from-literal=client-secret="$realm"
  apply <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: {name: keycloak-db, namespace: keycloak}
spec:
  selector: {matchLabels: {app: keycloak-db}}
  template:
    metadata: {labels: {app: keycloak-db}}
    spec:
      containers: [{name: pg, image: "postgres:18-alpine", env: [{name: POSTGRES_USER, value: keycloak}, {name: POSTGRES_DB, value: keycloak}, {name: POSTGRES_PASSWORD, valueFrom: {secretKeyRef: {name: keycloak-db-app, key: password}}}]}]
---
apiVersion: v1
kind: Service
metadata: {name: keycloak-db-rw, namespace: keycloak}
spec: {selector: {app: keycloak-db}, ports: [{port: 5432}]}
YAML
  kubectl kustomize "$KIND/keycloak/manifests/operator" | settings | apply
  platform keycloak/manifests/keycloak-instance.yaml
  platform keycloak/manifests/realm-import.yaml
  platform keycloak/manifests/networking.yaml
  kubectl kustomize "$KIND/keycloak/manifests/realm-reconciler" | settings | yq 'select(.kind != "NetworkPolicy")' | apply
  clients
}
clients() { # each product's own, and the secrets that the vaults would give
  local file client namespace name key value
  for file in agentgateway opensearch kagent agentregistry spark rustfs clickhouse; do platform "$file/manifests/keycloak-client.yaml" 'select(.kind == "KeycloakOIDCClient")'; done
  for client in agentgateway agentgateway-ui opensearch-dashboards data-prepper kagent agentregistry spark spark-history rustfs clickhouse; do
    value="$(word)"
    secret keycloak "$client-oidc-client" --from-literal=client-secret="$value"
    case "$client" in
      agentgateway) namespace=opensearch name=agentgateway-oidc-client key=clientSecret ;;
      kagent) namespace=kagent-system name=kagent-oauth2-proxy key=client-secret ;;
      agentregistry) namespace=agentregistry name=agentregistry-oauth2-proxy key=client-secret ;;
      rustfs) namespace=rustfs name=rustfs-oidc key=client-secret ;;
      *) continue ;;
    esac
    secret "$namespace" "$name" --from-literal="$key=$value" --from-literal=client-id="$client" --from-literal=cookie-secret="$(word)"
  done
}
opensearch() {
  platform opensearch/manifests/security/securityconfig.yaml 'select(.metadata.name == "opensearch-securityconfig")'
  kubectl create configmap platform-ca-bundle -n opensearch --from-file=ca.crt="$WORK/ca.crt" --dry-run=client -o yaml | apply
  apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: opensearch, namespace: opensearch}
spec:
  strategy: {type: Recreate}
  selector: {matchLabels: {app: opensearch}}
  template:
    metadata: {labels: {app: opensearch}}
    spec:
      initContainers: [{name: sysctl, image: "busybox:1.37.0", command: [sysctl, -w, vm.max_map_count=262144], securityContext: {privileged: true}}]
      containers:
        - name: opensearch
          image: opensearchproject/opensearch:3.9.0
          env: [{name: discovery.type, value: single-node}, {name: OPENSEARCH_JAVA_OPTS, value: "-Xms768m -Xmx768m"}, {name: OPENSEARCH_INITIAL_ADMIN_PASSWORD, value: "Only-for-this-test-1!"}, {name: DISABLE_PERFORMANCE_ANALYZER_AGENT_CLI, value: "true"}]
          readinessProbe: {tcpSocket: {port: 9200}, periodSeconds: 3}
          volumeMounts: [{name: kube, mountPath: /usr/share/opensearch/config/kube-root-ca}, {name: security, mountPath: /security}]
      volumes: [{name: kube, configMap: {name: kube-root-ca.crt}}, {name: security, secret: {secretName: opensearch-securityconfig}}]
---
apiVersion: v1
kind: Service
metadata: {name: opensearch, namespace: opensearch}
spec: {selector: {app: opensearch}, ports: [{port: 9200}]}
YAML
  # The certificate of OpenSearch's demo setup is for another name.
  platform opensearch/manifests/mcp-server.yaml '(select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "OPENSEARCH_SSL_VERIFY") | .value) = "false"'
  # What the exchange needs. The routes for agents need Substrate.
  platform opensearch/manifests/agentgateway-mcp.yaml 'select(.metadata.name == "keycloak-token" or .metadata.name == "opensearch-mcp" or .metadata.name == "opensearch-mcp-access")'
}
opensearch_security() { # what OpenSearch's operator does
  kubectl -n opensearch rollout status deployment/opensearch --timeout=300s
  # shellcheck disable=SC2016 # for the shell in the pod
  again kubectl -n opensearch exec deployment/opensearch -- sh -c 'cd /usr/share/opensearch/config && export OPENSEARCH_JAVA_HOME=/usr/share/opensearch/jdk
    for file in config:config roles:roles roles_mapping:rolesmapping; do
      bash ../plugins/opensearch-security/tools/securityadmin.sh -f "/security/${file%:*}.yml" -t "${file#*:}" -icl -nhnv -cacert root-ca.pem -cert kirk.pem -key kirk-key.pem || exit 1
    done'
}
edge_sign_ins() { # the two sign-in proxies as they are deployed, and a web server in place of what they protect
  local namespace
  for namespace in kagent-system agentregistry spark; do
    kubectl -n "$namespace" create configmap echo --from-file="$HERE/token-test/echo.py" --dry-run=client -o yaml | apply
    kubectl -n "$namespace" create configmap kind-gateway-ca --from-file=ca.crt="$WORK/ca.crt" --dry-run=client -o yaml | apply
  done
  echo_server kagent-system kagent-controller 8083; echo_server kagent-system kagent-ui 8080
  echo_server agentregistry agentregistry 12121; echo_server spark spark-connect 15002
  settings <"$KIND/kagent/values.yaml" >"$WORK/kagent.yaml"
  # Its chart writes its objects into the namespace kagent-system.
  helm template kagent "$CHARTS/kagent" -n kagent-system --no-hooks -f "$WORK/kagent.yaml" | yq 'select(.metadata.name | test("oauth2-proxy")) | select(.kind != "PodDisruptionBudget" and .kind != "ServiceMonitor")' | apply
  platform kagent/manifests/controller-gateway.yaml
  platform kagent/manifests/networking.yaml 'select(.kind == "HTTPRoute")'
  platform agentregistry/manifests/oauth2-proxy.yaml
  platform agentregistry/manifests/agentgateway.yaml 'select(.metadata.name | test("^agentregistry-api"))'
  platform agentregistry/manifests/networking.yaml 'select(.kind == "HTTPRoute")'
  platform spark/manifests/spark-connect/gateway.yaml
}
echo_server() { # <namespace> <name> <port>
  cat <<YAML | apply
apiVersion: apps/v1
kind: Deployment
metadata: {name: $2, namespace: $1}
spec:
  selector: {matchLabels: {app: $2}}
  template:
    metadata: {labels: {app: $2}}
    spec:
      terminationGracePeriodSeconds: 1
      containers: [{name: echo, image: "python:3.13-slim", command: [python3, /echo/echo.py, "$3"], readinessProbe: {tcpSocket: {port: $3}, periodSeconds: 2}, volumeMounts: [{name: echo, mountPath: /echo}]}]
      volumes: [{name: echo, configMap: {name: echo}}]
---
apiVersion: v1
kind: Service
metadata: {name: $2, namespace: $1}
spec: {selector: {app: $2}, ports: [{port: $3}]}
YAML
}
polaris() {
  secret polaris polaris-root-credentials --from-literal=client-id=root --from-literal=client-secret=only-for-this-test
  # The sign-in is the platform's. The data is in memory.
  settings <"$KIND/polaris/polaris-values.yaml" | yq '{"authentication": .authentication, "oidc": .oidc, "realmContext": .realmContext, "advancedConfig": .advancedConfig,
    "image": {"repository": "docker.io/apache/polaris", "tag": .image.tag}, "persistence": {"type": "in-memory"},
    "extraEnv": [{"name": "POLARIS_BOOTSTRAP_CREDENTIALS", "value": "POLARIS,root,only-for-this-test"}]} | del(.authentication.tokenBroker.secret)' >"$WORK/polaris.yaml"
  helm template polaris "$CHARTS/polaris" -n polaris --no-hooks -f "$WORK/polaris.yaml" | kubectl apply -n polaris --server-side --force-conflicts -f -
  platform polaris/manifests/networking.yaml 'select(.kind == "HTTPRoute")'
  kubectl kustomize "$KIND/polaris/manifests/config" | settings | apply
}
rustfs() {
  secret rustfs rustfs-root-credentials --from-literal=RUSTFS_ACCESS_KEY=root --from-literal=RUSTFS_SECRET_KEY="$(word)"
  kubectl -n kube-public get configmap kube-root-ca.crt -o jsonpath='{.data.ca\.crt}' | cat "$WORK/ca.crt" - >"$WORK/rustfs-ca.crt"
  kubectl -n rustfs create secret tls rustfs-tls --cert="$WORK/tls.crt" --key="$WORK/tls.key" --dry-run=client -o json | jq --rawfile ca "$WORK/ca.crt" '.type = "Opaque" | .data["ca.crt"] = ($ca | @base64)' | apply
  secret rustfs rustfs-oidc-ca --from-file=ca.crt="$WORK/rustfs-ca.crt"
  settings <"$KIND/rustfs/rustfs-values.yaml" | yq 'del(.affinity.nodeAffinity, .mode.standalone.existingClaim)' >"$WORK/rustfs.yaml"
  helm template rustfs "$CHARTS/rustfs" -n rustfs --no-hooks -f "$WORK/rustfs.yaml" | kubectl apply -n rustfs --server-side --force-conflicts -f -
}
up() {
  local namespace name
  kubectl -n keycloak wait keycloakrealmimport/platform-realm --for=condition=Done --timeout=400s
  again kubectl -n kgateway-system get deployment platform-gateway
  again kubectl -n agentgateway get deployment agentgateway
  for namespace in keycloak kgateway-system agentgateway-system agentgateway opensearch polaris spark; do kubectl -n "$namespace" wait deployment --all --for=condition=Available --timeout=300s; done
  # These read Keycloak's public address when they start. The proxies try again at ever longer intervals, and RustFS gives up if the realm isn't there yet.
  for namespace in kagent-system agentregistry rustfs; do kubectl -n "$namespace" rollout restart deployment; done
  for namespace in kagent-system agentregistry rustfs; do
    for name in $(kubectl -n "$namespace" get deployment -o name); do kubectl -n "$namespace" rollout status "$name" --timeout=300s; done
  done
}

echo "==> $(date +%T) CRDs, certificates and namespaces..."; together crds more_crds certificates namespaces dns
echo "==> $(date +%T) The platform's files and the stand-ins..."; together kgateway agentgateway keycloak opensearch edge_sign_ins polaris rustfs
echo "==> $(date +%T) Waiting until everything runs..."; together up opensearch_security
echo "==> $(date +%T) Ready: $0 check"
