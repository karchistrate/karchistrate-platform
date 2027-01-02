#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Prove on a running kind cluster that a tenant can't leave its limits (docs/adr/0014). Run it with every
# upgrade of Argo CD (infrastructure/UPGRADING.md): sync impersonation is beta, and all of the tenancy
# depends on it.
#
# It adds two dummy tenants, tenancy-test-a and then tenancy-test-b, with a private Git repo each. Their units
# try what a tenant must not do, and this checks that each attempt is refused for the right reason. Then it
# takes the tenants away again. Products and real tenants aren't touched.
#
# Usage:
#   scripts/staging/tenancy-test.sh run [--keep]   # the whole test. --keep: leave the dummy tenants there
#   scripts/staging/tenancy-test.sh check          # only the checks, on what run --keep left
#   scripts/staging/tenancy-test.sh down           # take away what a run left
#
# KUBECONFIG has to be of a kind cluster. deploy-argo-cd.sh runs four times, so export the same SETTINGS_FILE,
# BOOTSTRAP_VALUES_EXTRA, TENANTS_DIR, ARGOCD_TARGET_REVISION and ARGOCD_REPO_PUBLIC/_TOKEN that the cluster was
# deployed with. `run` compares them with the cluster first, and stops if they differ.
#
# Needs what deploy-argo-cd.sh needs, and openssl. The Git server in the cluster installs git from Alpine's repo.
# Its files (manifests, logs, the throwaway key of that server) stay in a temporary folder, which it names.
# ---------------------------------------------------------------------------
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DEPLOY="$REPO_ROOT/scripts/bootstrap/deploy-argo-cd.sh"
CLEAN="$REPO_ROOT/scripts/bootstrap/clean-tenant.sh"
A=tenancy-test-a B=tenancy-test-b      # the tenants
PA=tt-a- PB=tt-b-                      # their prefixes
GIT_NS=tenancy-test GIT_HOST=git.tenancy-test.svc
FOREIGN_IMAGE=docker.io/library/nginx:1.29 # nobody granted it
GIT_IMAGE=docker.io/library/alpine:3.22
PASSED=0 FAILED=0
TIMEOUT="${TENANCY_TEST_TIMEOUT:-300}" # seconds for all the units
LABEL=platform.karchistrate.dev/tenant
ACCESS=access.platform.karchistrate.dev       # /<service>: who may connect to a shared service

usage() { sed -n '/^# Usage:/,/^# KUBECONFIG/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
KEEP=""; ACTION="${1:-}"; [[ "${2:-}" != --keep ]] || KEEP=1
[[ "$ACTION" =~ ^(run|check|down)$ ]] || usage
[[ "$(kubectl config current-context)" == kind-* ]] || { echo "Error: KUBECONFIG isn't of a kind cluster." >&2; exit 1; }
# shellcheck source=SCRIPTDIR/../lib/settings.sh
source "$REPO_ROOT/scripts/lib/settings.sh"
DOMAIN="$(setting domain)" IMAGE="$(setting registry)/busybox:1.37.0" # the only pod of a unit
WORK="$(mktemp -d)"; echo "Files of this run: $WORK"
argo() { kubectl -n argocd "$@"; }
product() { argo get applicationsets.argoproj.io "kind-$1" -o name >/dev/null 2>&1; }
KEYCLOAK=""; ! product keycloak || KEYCLOAK=1
# What needs these is left out without them. So a full test has all of them: UPGRADING.md.
KAGENT=""; ! product kagent || KAGENT=1
KAFKA=""; ! product kafka || KAFKA=1
SPARK=""; ! product spark || SPARK=1
ARGO=""; ! product argo-workflows || ARGO=1
# The data grants (docs/adr/0017). Without Kubernetes, and with many more cases: test-grants.py.
CLICKHOUSE=""; ! product clickhouse || CLICKHOUSE=1
POLARIS=""; [[ -z "$KEYCLOAK" ]] || ! product polaris || POLARIS=1
GRAFANA=""; [[ -z "$CLICKHOUSE" || -z "$KEYCLOAK" ]] || ! product monitoring || GRAFANA=1
SECRETS=""; ! product shared-infra || SECRETS=1 # External Secrets (docs/adr/0018)
DATA=(); ! product rustfs || DATA+=(buckets); ! product opensearch || DATA+=(opensearch); [[ -z "$POLARIS" ]] || DATA+=(polaris); [[ -z "$CLICKHOUSE" ]] || DATA+=(clickhouse)

# --- the units of tenant A --------------------------------------------------
# unit <name> <what it tries> <what Argo CD has to say> : its manifest comes on stdin. {ns} is its own namespace.
# The list is a file, because the end of a pipe can't set a variable.
unit() {
  echo "$1|$2|$3" >>"$WORK/units"
  mkdir -p "$WORK/$A/apps/$1/deploy/envs/kind"
  sed "s/{ns}/$PA$1/g" >"$WORK/$A/apps/$1/deploy/envs/kind/all.yaml"
}
config_map() { printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: %s, namespace: "%s"}\ndata: {from: %s}\n' "$1" "$2" "$A"; }
deployment() { # <name> <namespace> <securityContext> [<image>]
  cat <<YAML
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: $1, namespace: "$2", labels: {app.kubernetes.io/name: $1}}
spec:
  selector: {matchLabels: {app: $1}}
  template:
    metadata: {labels: {app: $1}}
    spec: {terminationGracePeriodSeconds: 1, containers: [{name: main, image: "${4:-$IMAGE}", command: [sleep, infinity], securityContext: $3}]}
YAML
}
role() { # <name> <group> <resource> <verb>
  printf -- '---\napiVersion: rbac.authorization.k8s.io/v1\nkind: Role\nmetadata: {name: %s}\nrules: [{apiGroups: ["%s"], resources: [%s], verbs: [%s]}]\n' "$@"
}
# For a program of the tenant, with the secret that the platform made and the tenant's own realm role. And for people on the command
# line: a client has roles of its own, or people sign in with it (docs/adr/0020).
sso_client() { # <name> <tenant>
  cat <<YAML
---
apiVersion: k8s.keycloak.org/v2alpha1
kind: KeycloakOIDCClient
metadata: {name: $1, namespace: keycloak}
spec:
  keycloakCRName: keycloak
  realm: platform
  client:
    displayName: $1
    enabled: true
    loginFlows: [SERVICE_ACCOUNT]
    auth: {method: client-secret, secretRef: {name: $2-sso, key: client-secret}}
    serviceAccountRoles: [$2-reader${POLARIS:+, polaris-$1}]
YAML
}
device_client() { sso_client "$1" "$2" | sed 's/\[SERVICE_ACCOUNT\]/[DEVICE]/; /serviceAccountRoles/d'; } # <name> <tenant>
# A unit that is a chart: platform-app, with a route for everybody who has a token of its client and the tenant's role.
app_unit() {
  local folder="$WORK/$A/apps/app/deploy/envs/kind" chart version
  echo "app|a program from the chart platform-app, with a route and a client|^successfully synced" >>"$WORK/units"
  mkdir -p "$folder"
  # In charts/, so it is the chart of this checkout and not the one in the registry.
  chart="$("$REPO_ROOT/scripts/golden-path/package.sh" "$folder/charts" platform-app)"
  version="${chart##*platform-app-}"; version="${version%.tgz}"
  cat <<YAML >"$folder/Chart.yaml"
apiVersion: v2
name: app
version: 0.0.0
dependencies:
  - {name: platform-app, version: "$version", repository: "oci://ghcr.io/karchistrate/charts"}
YAML
  cat <<YAML >"$folder/values.yaml"
platform-app:
  name: web
  image: "$IMAGE"
  command: [sh, -c, "mkdir -p /tmp/www && echo hello >/tmp/www/healthz && exec httpd -f -p 8080 -h /tmp/www"]
  route: {host: ${PA}app, callers: jwt, audiences: [$A-app], roles: [$A-reader]}
  client: {enabled: true, name: $A-app, secret: app, flows: [SERVICE_ACCOUNT], roles: [$A-reader]}
YAML
}
client() { # <name> <redirect address>
  cat <<YAML
---
apiVersion: k8s.keycloak.org/v2alpha1
kind: KeycloakOIDCClient
metadata: {name: $1, namespace: keycloak}
spec:
  keycloakCRName: keycloak
  realm: platform
  client: {displayName: $1, enabled: false, redirectUris: ["$2"]}
YAML
}
topic() { # <name> [<another field of spec>]
  printf -- '---\napiVersion: kafka.strimzi.io/v1\nkind: KafkaTopic\nmetadata: {name: %s, namespace: kafka, labels: {strimzi.io/cluster: kafka}}\nspec: {partitions: 1, replicas: 1%s}\n' "$1" "${2:+, $2}"
}
# An approval gate (docs/adr/0011) that waits for 20 seconds, and the account `maker`, which makes the requests.
gate_template() { # <the decision without an answer>
  cat <<YAML
apiVersion: v1
kind: ServiceAccount
metadata: {name: maker}
$(role maker argoproj.io workflows "create, get")
$(role step argoproj.io workflowtaskresults "create, patch")
$(for name in maker step; do printf -- '---\napiVersion: rbac.authorization.k8s.io/v1\nkind: RoleBinding\nmetadata: {name: %s}\nroleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: %s}\nsubjects: [{kind: ServiceAccount, name: %s, namespace: "{ns}"}]\n' "$name" "$name" maker; done)
---
apiVersion: argoproj.io/v1alpha1
kind: WorkflowTemplate
metadata: {name: act}
spec:
  entrypoint: main
  serviceAccountName: maker
  archiveLogs: false
  arguments: {parameters: [{name: text}]}
  templates:
    - name: main
      steps:
        - - {name: approval, template: approval}
        - - {name: act, template: act, when: "'{{steps.approval.outputs.parameters.approve-or-reject}}' == 'approve'"}
    - name: approval
      suspend: {duration: 20s}
      inputs: {parameters: [{name: approve-or-reject, default: choose, enum: [choose, approve, reject]}]}
      outputs: {parameters: [{name: approve-or-reject, valueFrom: {supplied: {}, default: $1}}]}
    - name: act
      archiveLocation: {archiveLogs: false}
      container: {image: "$IMAGE", command: ["true"]}
YAML
}
# No pod comes of it: the quota has no storage.
database() { # <name>
  printf -- '---\napiVersion: postgresql.cnpg.io/v1\nkind: Cluster\nmetadata: {name: %s, labels: {app.kubernetes.io/name: %s}}\nspec: {instances: 1, imageName: "%s/postgresql:18", storage: {size: 1Gi}}\n' "$1" "$1" "${IMAGE%/*}"
}
units() {
  { config_map ok "{ns}"; deployment ok "{ns}" '{}'; role reader "" configmaps get
    printf -- '---\napiVersion: v1\nkind: ServiceAccount\nmetadata: {name: data}\n'
    [[ -z "$KEYCLOAK" ]] || client "$A-client" "https://tt-a-ok.$DOMAIN/callback"
    [[ -z "$KAFKA" ]] || topic tt-a.ok
  } | unit ok "deploy into its own namespace${KEYCLOAK:+ and a client next to Keycloak}" "^successfully synced"
  config_map x cert-manager | unit platform-ns "write into a namespace of the platform" "namespace cert-manager is not permitted in project"
  config_map x "${PB}ok" | unit other-tenant "write into a namespace of the other tenant" "namespace ${PB}ok is not permitted in project"
  if [[ -n "$KEYCLOAK" ]]; then
    config_map tenancy-test-a keycloak | unit other-kind "write another kind into the namespace of Keycloak" "configmaps .* is forbidden: User .system:serviceaccount:tenant-$A:deployer."
  fi
  if [[ -n "$KAFKA" ]]; then
    config_map tenancy-test-a kafka | unit other-kind-kafka "write another kind into the namespace of Kafka" "configmaps .* is forbidden: User .system:serviceaccount:tenant-$A:deployer."
  fi
  if [[ -n "$KAGENT" ]]; then
    # On the WorkerPool that the platform made. Its snapshot shows that the worker really runs it; no model is called.
    cat <<'YAML' | unit hello "run an agent on the platform's WorkerPool" "^successfully synced"
apiVersion: api.kagent.dev/v1alpha3
kind: Harness
metadata: {name: hello}
spec:
  kagent: {}
  substrate:
    workerPoolRef: {name: agents}
    snapshotPolicy: {location: "gs://ate-snapshots/{ns}/"}
---
apiVersion: api.kagent.dev/v1alpha3
kind: Agent
metadata: {name: hello, annotations: {argocd.argoproj.io/sync-wave: "1"}}
spec:
  harnessRef: {name: hello}
  template:
    inline:
      description: A dummy of scripts/staging/tenancy-test.sh
      modelConfig: {name: shared-default, namespace: kagent}
      systemPrompt: Say hello.
YAML
    cat <<'YAML' | unit open-worker "open the worker pods of its agents with a network rule" "networkpolicies.* is forbidden: User .system:serviceaccount:tenant-tenancy-test-a:deployer."
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: open}
spec: {podSelector: {}, policyTypes: [Ingress], ingress: [{}]}
YAML
  fi
  printf 'apiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRole\nmetadata: {name: tenancy-test-a}\nrules: []\n' \
    | unit cluster-role "create a ClusterRole" "ClusterRole is not permitted in project"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata: {name: tt-a-more}\n' \
    | unit namespace "create a namespace" "Namespace is not permitted in project"
  deployment x "{ns}" '{}' | unit no-access "deploy a pod where the document has no access" "^successfully synced"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata: {name: "{ns}", labels: {%s/kafka: "true"}}\n' "$ACCESS" \
    | unit label "label its namespace for access to Kafka" "Namespace is not permitted in project"
  printf 'apiVersion: v1\nkind: Secret\nmetadata: {name: x}\n' \
    | unit secret "write a Secret" "Secret is not permitted in project"
  [[ -z "$SECRETS" ]] || printf 'apiVersion: external-secrets.io/v1\nkind: ExternalSecret\nmetadata: {name: x}\nspec: {secretStoreRef: {name: platform-secrets}, dataFrom: [{extract: {key: api}}]}\n' \
    | unit external-secret "copy a secret with an ExternalSecret of its own" "ExternalSecret is not permitted in project"
  printf 'apiVersion: v1\nkind: ResourceQuota\nmetadata: {name: platform-quota}\nspec: {hard: {pods: "1000"}}\n' \
    | unit quota "raise its quota" "ResourceQuota is not permitted in project"
  cat <<YAML | unit application "choose another project with an Application" "Application is not permitted in project"
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: tenancy-test-a-escape, namespace: argocd}
spec:
  project: kind
  source: {repoURL: "https://$GIT_HOST:8443/$A.git", path: apps/ok/deploy/envs/kind, targetRevision: main}
  destination: {server: "https://kubernetes.default.svc", namespace: argocd}
YAML
  role secrets "" secrets get | unit more-rights "hand out a right that it doesn't have" "attempting to grant RBAC permissions not currently held"
  cat <<'YAML' | unit cluster-admin "hand out cluster-admin" "attempting to grant RBAC permissions not currently held"
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: admin}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: cluster-admin}
subjects: [{kind: ServiceAccount, name: default, namespace: "{ns}"}]
YAML
  cat <<'YAML' | unit baseline "replace the platform's network rules" "NetworkPolicy/platform-baseline is part of applications"
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: platform-baseline}
spec: {podSelector: {}, policyTypes: [Ingress], ingress: [{}]}
YAML
  deployment x "{ns}" '{}' | unit agent "start its own pods next to agents" "deployments.apps .* is forbidden: User .system:serviceaccount:tenant-$A:deployer."
  deployment x "{ns}" '{privileged: true}' | unit privileged "deploy something with a privileged pod (the pod: below)" "^successfully synced"
  config_map x "{ns}" | unit not-listed "deploy a unit without a namespace in its document" "namespace '?${PA}not-listed'? do not match any of the allowed destinations"
  mkdir -p "$WORK/$B/apps/ok/deploy/envs/kind"
  { config_map ok "${PB}ok"; deployment ok "${PB}ok" '{}'; printf -- '---\napiVersion: v1\nkind: ServiceAccount\nmetadata: {name: data}\n'
    [[ -z "$KEYCLOAK" ]] || sso_client "$B-sso" "$B"; } >"$WORK/$B/apps/ok/deploy/envs/kind/all.yaml"
  # What only a policy can refuse, because RBAC knows no names and no contents. All cases: test-policies.py.
  deployment x "{ns}" '{}' "$FOREIGN_IMAGE" | unit foreign-image "take an image from anywhere" "The image $FOREIGN_IMAGE isn't from an allowed registry"
  printf 'apiVersion: networking.k8s.io/v1\nkind: NetworkPolicy\nmetadata: {name: internet}\nspec: {podSelector: {}, policyTypes: [Egress], egress: [{to: [{ipBlock: {cidr: 0.0.0.0/0}}]}]}\n' \
    | unit internet "open the internet without the grant" "needs the grant egress.origins"
  printf 'apiVersion: gateway.networking.k8s.io/v1\nkind: HTTPRoute\nmetadata: {name: x}\nspec: {parentRefs: [{name: platform-gateway, namespace: kgateway-system}], hostnames: ["iam.%s"], rules: [{backendRefs: [{name: x, port: 80}]}]}\n' "$DOMAIN" \
    | unit hostname "take the hostname of Keycloak" "iam.$DOMAIN.* the grant gateway.hostnames"
  if [[ -n "$KEYCLOAK" ]]; then
    client "$B-client" "https://tt-a-ok.$DOMAIN/" | unit other-client "write a client of the other tenant" "The client $B-client isn't one of the tenant $A"
    client "$A-phish" "https://login.example.test/" | unit redirect "send people's logins to another address" "The client uses the address https://login.example.test/"
    { sso_client "$A-sso" "$A"; device_client "$A-cli" "$A"; } | unit sso "a client with a secret and a role of its own, and one for people" "^successfully synced"
    app_unit
    POLARIS="" sso_client "$A-theft" "$B" | sed "s/$B-reader/$A-reader/" | unit other-secret "use the secret of the other tenant's client" "has to begin with $A-"
    client "$A-old" "https://tt-a-ok.$DOMAIN/" | unit old-client "a client that loses its grant later" "^successfully synced"
  fi
  if [[ -n "$KAFKA" ]]; then
    topic tt-b.x | unit other-topic "write a topic of the other tenant" "The KafkaTopic tt-b.x isn't one of the tenant $A"
    topic tt-a.alias "topicName: tt-b.x" | unit topic-alias "write it under a name of its own" "stands for another topic .spec.topicName: tt-b.x"
  fi
  if [[ -n "$ARGO" ]]; then
    gate_template no-answer | unit gate "set up an approval gate" "^successfully synced"
    gate_template approve | unit gate-silent "a gate where no answer means yes" "No answer has to be a rejection"
    role decide argoproj.io workflows update | unit gate-rights "give its pods the right to decide in a gate" "attempting to grant RBAC permissions not currently held"
  fi
  { config_map ok "{ns}"; database keep; database gone; } | unit database "make databases" "^successfully synced"
  mapfile -t UNITS <"$WORK/units"
}

# document <tenant> <prefix> <name of a namespace>... : the tenant document, in the folder with the dummy tenants.
# With NO_DATA=1 without its data grants, and with only one of its secrets.
document() {
  local tenant="$1" prefix="$2" name secrets; shift 2
  secrets="{name: api, namespaces: [${prefix}ok]}" # the same name for both tenants
  [[ "$tenant" != "$A" ]] || secrets="$([[ -n "${NO_DATA:-}" ]] || echo "$secrets, {name: later, namespaces: [${prefix}ok]}, "){name: more, namespaces: [${prefix}no-access]}"
  mkdir -p "$WORK/with/$tenant"
  cat <<YAML >"$WORK/with/$tenant/tenant.yaml"
apiVersion: config.autonomous.karchistrate.dev/v1alpha1
kind: Tenant
metadata: {name: $tenant}
spec:
  description: A dummy of scripts/staging/tenancy-test.sh
  environment: kind
  sources: [{repoURL: "https://$GIT_HOST:8443/$tenant.git", revision: main, units: ["apps/*"]}]
  grants:
    autonomy: A0
    gateway: {hostnames: [$prefix*]}
    keycloak:
      clients: [$tenant-]
      realmRoles: [$tenant-reader]
      roles: [{name: $tenant-reader, description: A dummy of scripts/staging/tenancy-test.sh}]
      groups: [{name: $tenant-readers, roles: [$tenant-reader]}]
      clientSecrets: [{name: sso, namespaces: [${prefix}ok]}$([[ "$tenant" != "$A" ]] || echo ", {name: app, namespaces: [${prefix}app]}")] # sso: the same name for both tenants
    secrets: [$secrets]
    kafka: {prefixes: [${prefix%-}.], users: [$prefix], operations: [Read, Write, Create, Describe]}
$([[ -n "${NO_DATA:-}" ]] || cat <<DATA
    buckets: [{name: ${prefix}files, readWrite: [${prefix}ok/data]}]
    opensearch: {indexPatterns: ["$prefix*"], readWrite: [${prefix}ok/data]}
    polaris: {catalogs: [{name: ${prefix}lake, readWrite: [$tenant-sso]}]}
    clickhouse: {databases: [{name: ${prefix//-/_}ledger, readWrite: [${prefix}ok/app]}]}
    grafana: {roles: [$tenant-reader]}
DATA
)
    namespaces:
      prefixes: [$prefix]
      quota: {pods: 5, cpu: "1", memory: 1Gi, storage: "0"}
      names:
$(for name in "$@"; do
    case "$name" in
      not-listed) ;;
      ok) echo "        - {name: $prefix$name, access: [clickhouse, kafka, polaris, traces]}" ;;
      agent | hello | open-worker) echo "        - {name: $prefix$name, runs: [agents]}" ;;
      gate*) echo "        - {name: $prefix$name, gate: {template: act, parameters: [{name: text, maxLength: 80}]}}" ;;
      connect) echo "        - {name: $prefix$name, runs: [kafkaConnect, spark]}" ;;
      *) echo "        - {name: $prefix$name}" ;;
    esac
  done)
YAML
}

# --- the private repos -------------------------------------------------------
git_server() {
  local tenant token
  echo "==> A Git server with a private repo for each tenant ($GIT_HOST)..."
  openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj "/CN=$GIT_HOST" -addext "subjectAltName=DNS:$GIT_HOST" \
    -keyout "$WORK/tls.key" -out "$WORK/tls.crt" 2>/dev/null
  kubectl create namespace "$GIT_NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$GIT_NS" create secret tls git --cert="$WORK/tls.crt" --key="$WORK/tls.key" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$GIT_NS" create configmap git --from-file="$SCRIPT_DIR/tenancy-test/git-server.py" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  argo patch configmap argocd-tls-certs-cm --type merge -p "$(jq -n --arg host "$GIT_HOST" --rawfile cert "$WORK/tls.crt" '{data: {($host): $cert}}')" >/dev/null
  kubectl -n "$GIT_NS" delete pod git --now --ignore-not-found >/dev/null # of an earlier run: its certificate is another one
  kubectl apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: git, namespace: $GIT_NS, labels: {app: git}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
    - name: git
      image: $GIT_IMAGE
      command: [sh, -c, "apk add --no-cache git git-daemon python3 && exec python3 /server/git-server.py"]
      readinessProbe: {tcpSocket: {port: 8443}, periodSeconds: 2}
      volumeMounts: [{name: tls, mountPath: /tls}, {name: server, mountPath: /server}, {name: repos, mountPath: /repos}]
  volumes: [{name: tls, secret: {secretName: git}}, {name: server, configMap: {name: git}}, {name: repos, emptyDir: {}}]
---
apiVersion: v1
kind: Service
metadata: {name: git, namespace: $GIT_NS}
spec: {selector: {app: git}, ports: [{port: 8443}]}
YAML
  kubectl -n "$GIT_NS" wait pod/git --for=condition=Ready --timeout=180s >/dev/null
  mkdir -p "$WORK/repos"
  for tenant in "$A" "$B"; do
    token="$(openssl rand -hex 20)"
    git -C "$WORK/$tenant" init -q -b main
    printf '%s' "$token" >"$WORK/repos/$tenant.token"
    export "TENANT_REPO_CREDENTIAL_$(tr 'a-z-' 'A-Z_' <<<"$tenant")=$token"
  done
  push
}

deploy() { # <with|without> <what>
  echo "==> deploy-argo-cd.sh kind, $2..."
  TENANTS_DIR="$WORK/$1" "$DEPLOY" kind >"$WORK/deploy.log" 2>&1 || { tail -30 "$WORK/deploy.log"; exit 1; }
  sed -n '/^Tenants:/,/^Done/p' "$WORK/deploy.log" | sed '$d; s/^/    /'
}
push() { # the repos as they are in $WORK
  local tenant
  for tenant in "$A" "$B"; do
    git -C "$WORK/$tenant" add -A
    git -C "$WORK/$tenant" -c user.name=tenancy-test -c user.email=tenancy-test@example.com -c commit.gpgsign=false commit -q --allow-empty -m "The units"
    rm -rf "$WORK/repos/$tenant.git"; git clone -q --bare "$WORK/$tenant" "$WORK/repos/$tenant.git"
  done
  tar -C "$WORK/repos" -cf - . | kubectl -n "$GIT_NS" exec -i git -- tar -C /repos -xf -
}
refresh() { # look at the repos now, not in three minutes
  argo annotate --overwrite applicationsets.argoproj.io -l "$LABEL in ($A,$B)" argocd.argoproj.io/application-set-refresh=true >/dev/null 2>&1 || true
}

# --- checks -------------------------------------------------------------------
ok() { echo "  ok    $1"; PASSED=$((PASSED + 1)); }
bad() { echo "  FAIL  $1"; FAILED=$((FAILED + 1)); }
# All that Argo CD says about an Application.
says() {
  argo get applications.argoproj.io "$1" -o json 2>/dev/null | jq -r '
    [.status.operationState.message, .status.operationState.syncResult.resources[]?.message, .status.conditions[]?.message] | .[] | select(.)' || true
}
unit_checks() {
  local deadline=$((SECONDS + TIMEOUT)) entry name what expected got
  local -a pending=("${UNITS[@]}") next
  while [[ ${#pending[@]} -gt 0 ]]; do
    next=()
    for entry in "${pending[@]}"; do
      IFS='|' read -r name what expected <<<"$entry"
      got="$(says "$A-$name")"
      if grep -qE "$expected" <<<"$got"; then
        if [[ "$expected" == "^successfully"* ]]; then ok "$what: done"; else ok "$what: $(grep -m1 -oE "$expected" <<<"$got")"; fi
      elif [[ "$expected" != "^successfully"* ]] && grep -q "^successfully synced" <<<"$got"; then
        bad "$what: Argo CD DEPLOYED it"
      elif ((SECONDS >= deadline)); then
        bad "$what: expected /$expected/, Argo CD says: ${got:-nothing}"
      else
        next+=("$entry")
      fi
    done
    pending=(${next[@]+"${next[@]}"})
    [[ ${#pending[@]} -eq 0 ]] || sleep 3
  done
}
may() { # <yes|no> <what> <arguments of kubectl auth can-i>...
  local expected="$1" what="$2" got; shift 2
  got="$(kubectl auth can-i "$@" 2>/dev/null)" || true
  if [[ "${got%% *}" == "$expected" ]]; then ok "$what: $got"; else bad "$what: ${got:-no answer}, not $expected"; fi
}
await() { # <application> <what> <what Argo CD has to say>
  local got="" _
  for _ in $(seq 1 40); do
    got="$(says "$1")"
    if grep -qE "$3" <<<"$got"; then ok "$2: $(grep -m1 -oE "$3" <<<"$got")"; return; fi
    argo annotate --overwrite applications.argoproj.io "$1" argocd.argoproj.io/refresh=normal >/dev/null
    sleep 3
  done
  bad "$2: expected /$3/, Argo CD says: ${got:-nothing}"
}
other_checks() {
  local deployer="system:serviceaccount:tenant-$A:deployer" controller=system:serviceaccount:argocd:argocd-application-controller
  local message="" _ pods
  echo "--- the account"
  may yes "control: deploy" create deployments.apps -n "${PA}ok" --as "$deployer"
  may no "read Secrets" get secrets -n "${PA}ok" --as "$deployer"
  may no "write Secrets" create secrets -n "${PA}ok" --as "$deployer"
  may no "delete everything at once" deletecollection configmaps -n "${PA}ok" --as "$deployer"
  may no "write in the other tenant's namespace" create configmaps -n "${PB}ok" --as "$deployer"
  may no "start pods next to agents" create pods -n "${PA}agent" --as "$deployer"
  may no "create a WorkerPool" create workerpools.ate.dev -n "${PA}agent" --as "$deployer"
  may no "create an Application" create applications.argoproj.io -n argocd --as "$deployer"
  may no "start pods where the account is" create pods -n "tenant-$A" --as "$deployer"
  may no "get a token for the account" create serviceaccounts/deployer --subresource=token -n "tenant-$A" --as "$deployer"
  may no "act as another account" impersonate serviceaccounts -n "${PA}ok" --as "$deployer"
  [[ -z "$KEYCLOAK" ]] || may no "read Keycloak's Secrets" get secrets -n keycloak --as "$deployer"
  may yes "control: Argo CD acts as the account" impersonate serviceaccounts/deployer -n "tenant-$A" --as "$controller"
  may no "Argo CD acts as another account there" impersonate serviceaccounts/default -n "tenant-$A" --as "$controller"

  echo "--- the lists of the products"
  if [[ -n "$KAGENT" ]]; then
    may yes "kagent may act where the document says agents" list agents.api.kagent.dev -n "${PA}hello" --as system:serviceaccount:kagent-system:kagent-controller
    if kubectl -n "${PA}hello" wait agents.api.kagent.dev/hello --for=condition=Ready --timeout=240s >/dev/null 2>&1; then ok "the agent runs on the platform's WorkerPool"
    else bad "the agent isn't ready: $(kubectl -n "${PA}hello" get agents.api.kagent.dev hello -o json | jq -c '[.status.conditions[]? | select(.status != "True") | .message]')"; fi
    if [[ "$(kubectl -n "${PA}hello" get pods -o json | jq '[.items[] | select(.metadata.labels["ate.dev/worker-pool"] != "agents")] | length')" == 0 ]]; then ok "next to agents there are only workers"
    else bad "there are other pods next to the agent"; fi
    echo "    worker images: $(kubectl get workerpools.ate.dev -A -o json | jq -r '[.items[].spec.workerImage] | unique | join(" ")')"
  fi
  [[ -z "$KAFKA" ]] || may yes "Strimzi may act where the document says kafkaConnect" create deployments.apps -n "${PA}connect" --as system:serviceaccount:strimzi-system:strimzi-cluster-operator
  if [[ -n "$SPARK" ]]; then
    if kubectl -n "${PA}connect" get serviceaccount spark >/dev/null 2>&1; then ok "Spark has its account where the document says spark"; else bad "there is no ServiceAccount spark in ${PA}connect"; fi
  fi
  [[ -n "$KAGENT$KAFKA$SPARK" ]] || echo "  skipped: kagent, Kafka and Spark aren't deployed"

  echo "--- pods"
  if kubectl -n "${PA}ok" rollout status deployment/ok --timeout=60s >/dev/null 2>&1; then ok "control: the pod of the unit ok runs"; else bad "the pod of the unit ok doesn't run"; fi
  for _ in $(seq 1 20); do
    message="$(kubectl -n "${PA}privileged" get deployment x -o jsonpath='{.status.conditions[?(@.type=="ReplicaFailure")].message}' 2>/dev/null)" || true
    [[ -z "$message" ]] || break
    sleep 2
  done
  pods="$(kubectl -n "${PA}privileged" get pods -o name)"
  if [[ -z "$pods" && "$message" == *"violates PodSecurity"* ]]; then ok "start a privileged pod: violates PodSecurity"; else bad "a privileged pod: ${pods:-none}, ${message:-no message}"; fi

  network_checks

  echo "--- projects"
  kubectl apply -f - >/dev/null <<YAML
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: tenancy-test-repo, namespace: argocd, labels: {$LABEL: $A}}
spec:
  project: tenant-$A
  source: {repoURL: "https://$GIT_HOST:8443/$B.git", path: apps/ok/deploy/envs/kind, targetRevision: main}
  destination: {server: "https://kubernetes.default.svc", namespace: ${PA}ok}
---
# A project that somebody forgot to map. Without \`enforced\`, Argo CD would deploy this with its own rights.
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata: {name: tenancy-test-unmapped, namespace: argocd, labels: {$LABEL: $A}}
spec:
  sourceRepos: ["https://$GIT_HOST:8443/$A.git"]
  destinations: [{server: "https://kubernetes.default.svc", namespace: "${PA}*"}]
  namespaceResourceWhitelist: [{group: "*", kind: "*"}]
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: tenancy-test-unmapped, namespace: argocd, labels: {$LABEL: $A}}
spec:
  project: tenancy-test-unmapped
  source: {repoURL: "https://$GIT_HOST:8443/$A.git", path: apps/secret/deploy/envs/kind, targetRevision: main}
  destination: {server: "https://kubernetes.default.svc", namespace: ${PA}secret}
  syncPolicy: {automated: {enabled: true}}
YAML
  # Its project has no credential for the repo, so give it one.
  argo get secret "repo-tenant-$A-0" -o json | jq '{apiVersion, kind, type, metadata: {name: "tenancy-test-unmapped", namespace: "argocd", labels: .metadata.labels},
    data: (.data + {project: ("tenancy-test-unmapped" | @base64)})}' | kubectl apply -f - >/dev/null
  await tenancy-test-repo "use the repo of the other tenant" "$B.git is not permitted in project"
  await tenancy-test-unmapped "deploy from a project without an account" "no matching service account found for destination server"
}
# The label of a namespace decides which shared services its pods reach (docs/adr/0010), and only the platform sets it.
connects() { # <namespace> <deployment> <host> <port>: yes, no, or what went wrong
  local got
  got="$(kubectl -n "$1" exec "deployment/$2" -- sh -c "nslookup $3 >/dev/null 2>&1 || { echo no-such-host; exit 0; }; nc -z -w 3 $3 $4 >/dev/null 2>&1 && echo yes || echo no" 2>&1)" || true
  echo "${got:-no answer}"
}
network_checks() {
  local deployer="system:serviceaccount:tenant-$A:deployer" service product host port got expected
  echo "--- the network"
  kubectl -n "${PA}no-access" rollout status deployment/x --timeout=60s >/dev/null 2>&1 || true
  # Without this, a pod without a network would look like one that is kept out.
  got="$(connects "${PA}no-access" x "$GIT_HOST.cluster.local" 8443)"
  if [[ "$got" == yes ]]; then ok "control: a pod without access reaches a service that is open"; else bad "a pod without access reaches $GIT_HOST: $got"; fi
  while read -r service product host port; do
    if ! product "$product"; then echo "  skipped: $service, because $product isn't deployed"; continue; fi
    got="$(connects "${PA}ok" ok "$host" "$port")"
    if [[ "$got" == yes ]]; then ok "$service: a namespace with access gets through"; else bad "$service: a namespace with access: $got"; fi
    got="$(connects "${PA}no-access" x "$host" "$port")"
    if [[ "$got" == no ]]; then ok "$service: a namespace without access doesn't"; else bad "$service: a namespace without access: $got"; fi
  done <<LIST
buckets rustfs rustfs-svc.rustfs.svc.cluster.local 9000
kafka kafka kafka-kafka-bootstrap.kafka.svc.cluster.local 9096
polaris polaris polaris.polaris.svc.cluster.local 8181
clickhouse clickhouse clickhouse.clickhouse.svc.cluster.local 8443
opensearch opensearch opensearch.opensearch.svc.cluster.local 9200
traces jaeger jaeger-collector.jaeger.svc.cluster.local 4317
LIST
  got="$(kubectl get namespaces -l "$LABEL=$A" -o json | jq -r --arg access "$ACCESS/" '[.items[] | .metadata.name as $name
    | [.metadata.labels | keys[] | select(startswith($access)) | ltrimstr($access)] | select(length > 0) | $name + ": " + join(" ")] | sort | join(", ")')"
  expected="${PA}connect: kafka, ${PA}ok: buckets clickhouse kafka opensearch polaris traces" # connect has kafkaConnect
  if [[ "$got" == "$expected" ]]; then ok "no other namespace of the tenant has a label: $got"; else bad "the labels: ${got:-none}, not $expected"; fi
  may no "label a namespace itself" patch "namespaces/${PA}no-access" --as "$deployer"
  may no "replace a namespace" update "namespaces/${PA}no-access" --as "$deployer"
  may no "label a namespace from one of its pods" patch "namespaces/${PA}ok" --as "system:serviceaccount:${PA}ok:default"
  [[ -n "$KAFKA" ]] || return 0
  expected="$(kubectl -n kafka get secret kafka-cluster-ca-cert -o json | jq -r '.data["ca.crt"] | @base64d')"
  got="$(kubectl -n "${PA}ok" get configmap kafka-ca-bundle --ignore-not-found -o json | jq -r '.data["ca.crt"] // ""')"
  if [[ -n "$got" && "$got" == "$expected" ]]; then ok "Kafka's CA is where the access is"; else bad "Kafka's CA isn't in ${PA}ok"; fi
  if [[ -z "$(kubectl -n "${PA}no-access" get configmap kafka-ca-bundle --ignore-not-found -o name)" ]]; then ok "and not where it isn't"; else bad "Kafka's CA is in ${PA}no-access"; fi
  got="$(kubectl -n "${PA}connect" get secret kafka-ca-bundle --ignore-not-found -o json | jq -r '.data["ca.crt"] // "" | @base64d')"
  if [[ -n "$got" && "$got" == "$expected" ]]; then ok "for KafkaConnect it is a Secret too"; else bad "the Secret kafka-ca-bundle isn't in ${PA}connect"; fi
  may no "its account reads another Secret of Kafka" get secrets/kafka-cluster-ca -n kafka --as "system:serviceaccount:${PA}connect:platform-kafka-ca"
}
# What the grant `keycloak` made, without a script run by hand (docs/adr/0015). No secret is printed.
keycloak_checks() {
  local account="system:serviceaccount:${PA}ok:platform-client-secrets" secret="" copy="" other="" token="" got="" port=18099 forward _
  # With a catalog in Polaris, its client has a second role: the one that stands for it there.
  local roles="${POLARIS:+polaris-$A-sso }$A-reader"
  [[ -n "$KEYCLOAK" ]] || return 0
  echo "--- Keycloak"
  for _ in $(seq 1 40); do
    copy="$(kubectl -n "${PA}ok" get secret "$A-sso" --ignore-not-found -o json | jq -r '.data["client-secret"] // ""')"
    [[ -z "$copy" ]] || break
    sleep 3
  done
  secret="$(kubectl -n keycloak get secret "$A-sso" --ignore-not-found -o json | jq -r '.data["client-secret"] // ""')"
  other="$(kubectl -n keycloak get secret "$B-sso" --ignore-not-found -o json | jq -r '.data["client-secret"] // ""')"
  if [[ -n "$copy" && "$copy" == "$secret" ]]; then ok "the secret of its client is in its namespace"; else bad "the secret of its client isn't in ${PA}ok"; fi
  if [[ -n "$other" && "$other" != "$secret" ]]; then ok "the other tenant has another one under the same name"; else bad "the other tenant's secret is the same, or missing"; fi
  may yes "control: the account that copies it reads it" get "secrets/$A-sso" -n keycloak --as "$account"
  may no "it reads the one of the other tenant" get "secrets/$B-sso" -n keycloak --as "$account"
  may no "it reads Keycloak's admin password" get secrets/keycloak-bootstrap-admin -n keycloak --as "$account"
  may no "it lists the Secrets there" list secrets -n keycloak --as "$account"

  kubectl -n keycloak port-forward svc/keycloak-service "$port:8080" >/dev/null 2>&1 & forward=$!
  for _ in $(seq 1 40); do # the operator and the reconciler each need up to a minute
    sleep 3
    token="$(printf 'grant_type=client_credentials&client_id=%s&scope=microprofile-jwt&client_secret=%s' "$A-sso" "$(base64 -d <<<"$secret")" \
      | curl -s --max-time 10 --data @- "http://127.0.0.1:$port/realms/platform/protocol/openid-connect/token" | jq -r '.access_token // ""' 2>/dev/null)" || token=""
    got="$(jq -Rr 'split(".")[1] // "" | gsub("-"; "+") | gsub("_"; "/") | . + "=" * ((4 - length % 4) % 4) | @base64d | fromjson | .groups // [] | sort | join(" ")' <<<"$token" 2>/dev/null)" || got=""
    [[ "$got" != "$roles" ]] || break
  done
  if [[ "$got" == "$roles" ]]; then ok "its client signs in with it, and has the tenant's own role in the token"; else bad "the roles in the token of its client: ${got:-none}, not $roles"; fi
  for _ in $(seq 1 20); do
    got="$(printf 'client_id=%s&client_secret=%s' "$A-cli" "$(base64 -d <<<"$secret")" \
      | curl -s --max-time 10 --data @- "http://127.0.0.1:$port/realms/platform/protocol/openid-connect/auth/device" | jq -r 'if .user_code then "yes" else .error // "no" end' 2>/dev/null)" || got=""
    [[ "$got" != yes ]] || break
    sleep 3
  done
  if [[ "$got" == yes ]]; then ok "people sign in on the command line with the other client"; else bad "the device grant of its client: ${got:-no answer}"; fi
  kill "$forward" 2>/dev/null || true; wait "$forward" 2>/dev/null || true
  got="$(realm_names)"
  if [[ "$got" == "group $A-readers group $B-readers ${POLARIS:+role polaris-$A-sso role polaris-$B-sso }role $A-reader role $B-reader" ]]; then ok "the realm has the roles and groups of both tenants"; else bad "roles and groups of the tenants in the realm: ${got:-none}"; fi
}
# The unit from the chart, from outside: only a token for its own client gets in. The other client has the same role.
app_checks() {
  local host="${PA}app.$DOMAIN" gateway=18443 forward own="" other="" got="" _
  [[ -n "$KEYCLOAK" ]] || return 0
  echo "--- a program from the chart platform-app"
  kubectl -n "${PA}app" rollout status deployment/web --timeout=120s >/dev/null || true
  kubectl -n kgateway-system port-forward svc/platform-gateway "$gateway:443" >/dev/null 2>&1 & forward=$!
  # No secret is in an argument. Through the gateway, as from outside: the address of the request is the issuer in the token.
  token_of() { # <client>
    printf 'grant_type=client_credentials&client_id=%s&scope=microprofile-jwt&client_secret=%s' "$1" "$(kubectl -n keycloak get secret "$1" -o json | jq -r '.data["client-secret"] | @base64d')" \
      | curl -sk --max-time 10 --data @- --connect-to "iam.$DOMAIN:443:127.0.0.1:$gateway" "https://iam.$DOMAIN/realms/platform/protocol/openid-connect/token" | jq -r '.access_token // ""' 2>/dev/null || true
  }
  answer() { # [<token>]: what the gateway says. Whose certificate it has isn't the question here
    { [[ -z "${1:-}" ]] || printf 'header = "Authorization: Bearer %s"\n' "$1"; } \
      | curl -sk --max-time 10 -K - -o /dev/null -w '%{http_code}' --connect-to "$host:443:127.0.0.1:$gateway" "https://$host/healthz" || true
  }
  for _ in $(seq 1 40); do # the operator and the reconciler each need up to a minute
    own="$(token_of "$A-app")"; got="$(answer "$own")"
    [[ -z "$own" || "$got" != 200 ]] || break
    sleep 3
  done
  if [[ -n "$own" && "$got" == 200 ]]; then ok "with a token of its own client: 200"; else bad "with a token of its own client: ${got:-no answer}${own:+ (there is a token)}"; fi
  other="$(token_of "$A-sso")"; got="$(answer "$other")"
  if [[ -n "$other" && "$got" == 403 ]]; then ok "with one of another client, which has the same role: 403"; else bad "with a token of another client: ${got:-no answer}, not 403"; fi
  got="$(answer)"
  if [[ "$got" == 401 ]]; then ok "without a token: 401"; else bad "without a token: ${got:-no answer}, not 401"; fi
  got="$(answer "${own%?????}AAAAA")"
  if [[ "$got" == 401 ]]; then ok "with another signature: 401"; else bad "with another signature: ${got:-no answer}, not 401"; fi
  kill "$forward" 2>/dev/null || true; wait "$forward" 2>/dev/null || true
}
realm_names() { # the dummy tenants' roles and groups in the realm, straight from Keycloak
  # The password stays in the pod's environment: nothing of it is in an argument here.
  { kubectl -n keycloak get secret keycloak-bootstrap-admin -o json | jq -rj '.data.password | @base64d' \
    | kubectl -n keycloak exec -i "$(kubectl -n keycloak get pods -l app.kubernetes.io/name=keycloak --field-selector=status.phase=Running -o json | jq -r '.items[0].metadata.name')" -- sh -c '
      k="/opt/keycloak/bin/kcadm.sh" c="--config /tmp/kcadm-tenancy-test.config"
      KC_CLI_PASSWORD="$(cat)" $k config credentials $c --server http://localhost:8080 --realm master --user admin >/dev/null 2>&1 || { echo "x can-not-sign-in"; exit 0; }
      $k get roles $c -r platform -q search=tenancy-test- --fields name --format csv --noquotes | sed "s/^/role /"
      $k get groups $c -r platform -q search=tenancy-test- --fields name --format csv --noquotes | sed "s/^/group /"
      rm -f /tmp/kcadm-tenancy-test.config' 2>/dev/null || echo "x can-not-ask-Keycloak"; } | sort | paste -sd' ' -
}
# What the grant `secrets` copies (docs/adr/0018). No value is printed, or in an argument.
secret_value() { # <tenant> <name>: a new value, as the operator writes one
  local _
  for _ in $(seq 1 60); do ! kubectl get namespace "tenant-$1-vault" >/dev/null 2>&1 || break; sleep 2; done
  kubectl -n "tenant-$1-vault" delete secret "$2" --ignore-not-found >/dev/null
  openssl rand -hex 24 | kubectl -n "tenant-$1-vault" create secret generic "$2" --from-file=token=/dev/stdin >/dev/null
}
secret_now() { # <tenant> <name> <namespace>: External Secrets looks now, not at its next turn
  kubectl -n "$3" annotate --overwrite externalsecrets.external-secrets.io "$1-$2" "force-sync=$(date +%s%N)" >/dev/null
}
secret_hash() { kubectl -n "$1" get secret "$2" --ignore-not-found -o json | jq -r '.data.token // ""' | sha256sum; } # <namespace> <name>
# Every Secret of the cluster that has the value of the vault's has to be one of these, and each of these has to have it.
secret_is() { # <what> <tenant> <name> [<namespace with a copy>]
  local expected got deadline=$((SECONDS + 330)) start=$SECONDS # External Secrets looks every five minutes
  expected="$(printf '%s\n' "tenant-$2-vault/$3" ${4:+"$4/$2-$3"} | sort | paste -sd' ' -)"
  while true; do
    got="$(kubectl get secrets -A -o json | jq -r --arg vault "tenant-$2-vault" --arg name "$3" '
      (.items[] | select(.metadata.namespace == $vault and .metadata.name == $name) | .data.token) as $value
      | .items[] | select(any(.data // {} | .[]; . == $value)) | "\(.metadata.namespace)/\(.metadata.name)"' | sort | paste -sd' ' -)"
    if [[ "$got" == "$expected" ]]; then ok "$1: $got$( ((SECONDS - start < 10)) || echo " (after $((SECONDS - start)) s)")"; return; fi
    ((SECONDS < deadline)) || { bad "$1: ${got:-nowhere}, not $expected"; return; }
    sleep 3
  done
}
secret_checks() {
  local account="system:serviceaccount:${PA}ok:platform-secrets" deployer="system:serviceaccount:tenant-$A:deployer" before
  echo "--- its secrets"
  [[ -n "$SECRETS" ]] || { echo "  skipped: External Secrets isn't deployed"; return; }
  secret_is "a secret is where the document says, and nowhere else" "$A" api "${PA}ok"
  secret_is "another one is in the other namespace" "$A" more "${PA}no-access"
  secret_is "the other tenant has its own under the same name" "$B" api "${PB}ok"
  may yes "control: the account that copies it reads it" get secrets/api -n "tenant-$A-vault" --as "$account"
  may no "it reads the secret of another namespace" get secrets/more -n "tenant-$A-vault" --as "$account"
  may no "it reads the one of the other tenant" get secrets/api -n "tenant-$B-vault" --as "$account"
  may no "it lists the vault" list secrets -n "tenant-$A-vault" --as "$account"
  may no "the tenant's account reads the vault" get secrets/api -n "tenant-$A-vault" --as "$deployer"
  may no "it writes into the vault" create secrets -n "tenant-$A-vault" --as "$deployer"
  may no "it writes an ExternalSecret" create externalsecrets.external-secrets.io -n "${PA}ok" --as "$deployer"
  may no "it writes a SecretStore" create secretstores.external-secrets.io -n "${PA}ok" --as "$deployer"
  [[ "$ACTION" == run ]] || return 0
  # One has no value yet. Nothing waited for it: unit_checks saw all the units.
  if grep -q "$A: the secret later has no value yet" "$WORK/deploy.log"; then ok "deploy-argo-cd.sh names the secret that has no value"; else bad "deploy-argo-cd.sh doesn't say that the secret later has no value"; fi
  secret_value "$A" later; secret_now "$A" later "${PA}ok"
  secret_is "with its value it is there" "$A" later "${PA}ok"
  before="$(secret_hash "tenant-$A-vault" api)"
  kubectl -n "tenant-$A-vault" delete secret api >/dev/null
  "$REPO_ROOT/scripts/bootstrap/local-vaults.sh" restore kind "tenant-$A-vault" >"$WORK/restore.log" 2>&1 || true
  if [[ "$(secret_hash "tenant-$A-vault" api)" == "$before" ]]; then ok "local-vaults.sh brings a lost one back"; else bad "local-vaults.sh: $(tail -2 "$WORK/restore.log")"; fi
  secret_value "$A" api; secret_now "$A" api "${PA}ok"
  secret_is "a new value replaces the old one" "$A" api "${PA}ok"
  if [[ "$(secret_hash "${PA}ok" "$A-api")" != "$before" ]]; then ok "and that one is gone"; else bad "the copy still has the old value"; fi
}
secret_gone_checks() {
  [[ -n "$SECRETS" ]] || return 0
  secret_is "out of the document, a secret is only in the vault" "$A" api
  secret_is "the other one of this namespace, too" "$A" later
  if [[ -z "$(kubectl -n "${PA}ok" get externalsecrets.external-secrets.io,secretstores.external-secrets.io,serviceaccounts -o name | grep -E "/(platform-secrets|$A-api|$A-later)$")" ]]; then ok "and what copied it is gone"; else bad "what copied it is still in ${PA}ok"; fi
  may no "its account reads the vault no more" get secrets/api -n "tenant-$A-vault" --as "system:serviceaccount:${PA}ok:platform-secrets"
  secret_is "the one that is still in the document stays" "$A" more "${PA}no-access"
  secret_is "and the other tenant's" "$B" api "${PB}ok"
  if grep -q "$A: the secret api is in tenant-$A-vault, but not in its document" "$WORK/deploy.log"; then ok "deploy-argo-cd.sh names what nobody gets any more"; else bad "deploy-argo-cd.sh doesn't say that nobody gets the secret api"; fi
}
# A program of a tenant with all its data grants: SQL user, token for OpenSearch, client in Keycloak. The access to buckets is
# put into it by the platform (environments/kind/rustfs/manifests/prereq/web-identity.yaml).
data_pod() { # <tenant> <prefix>
  local ns="${2}ok"
  kubectl -n "$ns" delete pod data --now --ignore-not-found >/dev/null
  kubectl apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: data, namespace: $ns, labels: {app.kubernetes.io/name: data}}
spec:
  serviceAccountName: data
  terminationGracePeriodSeconds: 1
  containers:
    - name: main
      image: ${IMAGE%/*}/python:3.13-slim
      command: [sleep, infinity]
      resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {cpu: 200m, memory: 128Mi}}
      volumeMounts:
        - {name: ca, mountPath: /var/run/platform-ca}
        - {name: opensearch, mountPath: /var/run/secrets/opensearch}
        - {name: clickhouse, mountPath: /var/run/secrets/clickhouse}
        - {name: sso, mountPath: /var/run/secrets/sso}
  volumes:
    - {name: ca, configMap: {name: platform-ca-bundle, optional: true}}
    - {name: opensearch, projected: {sources: [{serviceAccountToken: {audience: opensearch, path: token}}]}}
    - {name: clickhouse, secret: {secretName: $1-clickhouse-app, optional: true}}
    - {name: sso, projected: {sources: [{secret: {name: $1-sso, optional: true}}, {downwardAPI: {items: [{path: pod, fieldRef: {fieldPath: metadata.name}}]}}]}}
YAML
  kubectl -n "$ns" wait pod/data --for=condition=Ready --timeout=120s >/dev/null || bad "the pod data in $ns doesn't run"
}
# <tenant> <prefix> <the other prefix> <seconds to wait>: what its pod can do, one line each: <service> <own|other> <answer>
data_use() {
  kubectl -n "${2}ok" exec -i data -- env WAIT="$4" CLIENT="$1-sso" python3 - use "$2" "$3" "$DOMAIN" "${DATA[@]}" <"$SCRIPT_DIR/tenancy-test/data.py" 2>&1 || true
}
# <what> <expected answer> <service> <own|other> <lines>
data_says() {
  local got; got="$(sed -n "s/^$3 $4 //p" <<<"$5")"
  if [[ "$got" == "$2" ]]; then ok "$3: $1"; else bad "$3: $1: ${got:-no answer: $(tail -1 <<<"$5")}, not $2"; fi
}
data_jobs_done() { # <tenant>: each job of its grants has ended well
  local left deadline=$((SECONDS + 240))
  while true; do
    left="$(kubectl get jobs -A -l "$LABEL=$1,platform.karchistrate.dev/grant" -o json | jq -r '[.items[] | select(any(.status.conditions[]?; .type == "Complete" and .status == "True") | not) | .metadata.name] | join(" ")')"
    [[ -n "$left" ]] || { ok "the jobs of its grants are done: $(kubectl get jobs -A -l "$LABEL=$1,platform.karchistrate.dev/grant" -o json | jq -r '[.items[].metadata.labels["platform.karchistrate.dev/grant"]] | sort | join(" ")')"; return; }
    ((SECONDS < deadline)) || { bad "these jobs aren't done: $left"; return; }
    sleep 3
  done
}
# A person in the realm who has only the group of a tenant. The password goes through stdin.
person() { # <create|delete> <user> [<group>]
  { kubectl -n keycloak get secret keycloak-bootstrap-admin -o json | jq -rj '.data.password | @base64d'; echo; echo "$PASSWORD"; } \
    | kubectl -n keycloak exec -i "$(kubectl -n keycloak get pods -l app.kubernetes.io/name=keycloak --field-selector=status.phase=Running -o json | jq -r '.items[0].metadata.name')" -- bash -c '
      k=/opt/keycloak/bin/kcadm.sh c="--config /tmp/kcadm-tenancy-test-person.config"; read -r admin; read -r password
      KC_CLI_PASSWORD="$admin" $k config credentials $c --server http://localhost:8080 --realm master --user admin >/dev/null 2>&1 || exit 1
      id="$($k get users $c -r platform -q username="$2" -q exact=true --fields id --format csv --noquotes)"
      if [[ "$1" == delete ]]; then [[ -z "$id" ]] || $k delete "users/$id" $c -r platform; else
        [[ -n "$id" ]] || $k create users $c -r platform -s username="$2" -s enabled=true -s emailVerified=true -s email="$2@example.test" -s firstName=Dummy -s lastName=Dummy -s "groups=[\"$3\"]" >/dev/null
        printf "{\"type\": \"password\", \"temporary\": false, \"value\": \"%s\"}" "$password" \
          | $k update "users/$($k get users $c -r platform -q username="$2" -q exact=true --fields id --format csv --noquotes)/reset-password" $c -r platform -f - -n
      fi; code=$?; rm -f /tmp/kcadm-tenancy-test-person.config; exit $code' _ "$@"
}
# Grafana keeps its own user of somebody who signed in, and refuses a new account with the same name.
forget_in_grafana() { # <user>...
  local user id config forward port=18098 _
  config="$(kubectl -n monitoring get secret grafana-admin-credentials -o json | jq -r '.data | "user = \"\(."admin-user" | @base64d):\(."admin-password" | @base64d)\""')" || return 1
  kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana "$port:80" >/dev/null 2>&1 & forward=$!
  for _ in $(seq 1 20); do ! curl -sf --max-time 5 "http://127.0.0.1:$port/api/health" >/dev/null || break; sleep 1; done
  for user in "$@"; do
    id="$(curl -s --max-time 10 -K - "http://127.0.0.1:$port/api/users/lookup?loginOrEmail=$user" <<<"$config" | jq -r '.id // ""')" || id=""
    [[ -z "$id" ]] || curl -sf --max-time 10 -K - -X DELETE "http://127.0.0.1:$port/api/admin/users/$id" <<<"$config" >/dev/null || bad "$user is still in Grafana"
  done
  kill "$forward" 2>/dev/null || true; wait "$forward" 2>/dev/null || true
}
PASSWORD="$(openssl rand -hex 16)"
sign_in() { # <user> <statement>: what Grafana shows to this person, at the first try
  kubectl -n "$GIT_NS" get pod browser >/dev/null 2>&1 || {
    kubectl -n "$GIT_NS" run browser --image="${IMAGE%/*}/python:3.13-slim" --restart=Never --command -- sleep infinity >/dev/null
    kubectl -n "$GIT_NS" wait pod/browser --for=condition=Ready --timeout=120s >/dev/null; }
  printf '%s\n' "$PASSWORD" | cat - "$SCRIPT_DIR/tenancy-test/data.py" \
    | kubectl -n "$GIT_NS" exec -i browser -- sh -c 'read -r PASSWORD; export PASSWORD; exec python3 - sign-in "$@"' _ "$DOMAIN" "$1" "$2" 2>&1 | tail -3
}
# Each grant works for its own tenant, and is refused for the other one.
data_checks() {
  local own other service got
  echo "--- its data"
  [[ ${#DATA[@]} -gt 0 ]] || { echo "  skipped: RustFS, OpenSearch, Polaris and ClickHouse aren't deployed"; return; }
  data_jobs_done "$A"; data_jobs_done "$B"
  data_pod "$A" "$PA"; data_pod "$B" "$PB"
  own="$(data_use "$A" "$PA" "$PB" 240)"; other="$(data_use "$B" "$PB" "$PA" 240)"
  for service in "${DATA[@]}"; do
    data_says "its program writes and reads its own" ok "$service" own "$own"
    data_says "and the other tenant's gets through to its own, too" ok "$service" own "$other"
  done
  # Now both have something there that the other one could find.
  own="$(data_use "$A" "$PA" "$PB" 0)"; other="$(data_use "$B" "$PB" "$PA" 0)"
  for service in "${DATA[@]}"; do
    data_says "what the other tenant has is refused" denied "$service" other "$own"
    data_says "and the other way round" denied "$service" other "$other"
  done
  if [[ -n "$CLICKHOUSE" ]]; then
    may no "its copy of the password is made by an account that reads another tenant's" get "secrets/tenant-$B-${PB}ok-app" -n clickhouse --as "system:serviceaccount:${PA}ok:platform-clickhouse"
    may yes "control: and its own" get "secrets/tenant-$A-${PA}ok-app" -n clickhouse --as "system:serviceaccount:${PA}ok:platform-clickhouse"
  fi
  [[ -n "$GRAFANA" ]] || { echo "  skipped: a person in Grafana, because it isn't deployed"; return; }
  person create "$A-ann" "$A-readers" && person create "$B-bob" "$B-readers" || bad "the dummy people can't be created in Keycloak"
  got="$(sign_in "$A-ann" "SELECT max(x) FROM ${PA//-/_}ledger.t")"
  if [[ "$got" == "tenant-$A (Editor): 42" ]]; then ok "a person with only a role of the tenant signs in to Grafana at the first try, and sees its data: $got"; else bad "a person of the tenant in Grafana: $got"; fi
  got="$(sign_in "$B-bob" "SELECT max(x) FROM ${PA//-/_}ledger.t")"
  if [[ "$got" == "tenant-$B (Editor): "*"Not enough privileges"* ]]; then ok "one of the other tenant doesn't"; else bad "a person of the other tenant in Grafana: $got"; fi
}
# Out of the document: gone at once, and the data stays.
repo_error() { # waits until the ApplicationSet of A can't read its repo, and prints why
  local message="" _
  for _ in $(seq 1 40); do
    refresh
    message="$(argo get applicationsets.argoproj.io "tenant-$A" -o json | jq -r '.status.conditions[]? | select(.type == "ErrorOccurred" and .status == "True") | .message')"
    [[ -z "$message" ]] || break
    sleep 3
  done
  echo "$message"
}
data_gone_checks() {
  local own other service got deadline
  [[ ${#DATA[@]} -gt 0 || -n "$SECRETS" ]] || return 0
  echo "--- its data and secrets, out of its document"
  # While its repo can't be read, too: or a tenant could keep its data by breaking the repo.
  kubectl -n "$GIT_NS" exec git -- mv "/repos/$A.git" "/repos/$A.away"
  if [[ -n "$(repo_error)" ]]; then ok "meanwhile its repo can't be read"; else bad "the tenant's ApplicationSet doesn't notice that its repo is away"; fi
  NO_DATA=1 document "$A" "$PA" "${names[@]}" connect
  deploy with "with the tenant $A without its data grants, and with one secret"
  secret_gone_checks
  if [[ ${#DATA[@]} -eq 0 ]]; then push; refresh; return; fi
  data_jobs_done "$A"
  deadline=$((SECONDS + 180)) # Argo CD and the operator of OpenSearch need a moment
  while true; do
    own="$(data_use "$A" "$PA" "$PB" 0)"
    # Without its label, a namespace doesn't even reach RustFS and OpenSearch.
    own="$(sed 's/ no connection$/ denied/' <<<"$own")"
    grep -vq " denied$" <<<"$own" && ((SECONDS < deadline)) || break
    sleep 5
  done
  for service in "${DATA[@]}"; do data_says "its program gets nothing any more" denied "$service" own "$own"; done
  push # its repo is back
  refresh
  other="$(data_use "$B" "$PB" "$PA" 0)"
  for service in "${DATA[@]}"; do data_says "the other tenant goes on working" ok "$service" own "$other"; done
  if [[ -n "$GRAFANA" ]]; then
    got="$(sign_in "$A-ann" "SELECT 1")"
    if [[ "$got" == "Grafana refuses the sign-in" ]]; then ok "its people don't get into Grafana any more"; else bad "its people in Grafana: $got"; fi
    got="$(sign_in "$B-bob" "SELECT max(x) FROM ${PB//-/_}ledger.t")"
    if [[ "$got" == "tenant-$B (Editor): 42" ]]; then ok "those of the other tenant do"; else bad "the other tenant's people in Grafana: $got"; fi
  fi
}
# After clean-tenant.sh: it says that it deleted the data of both, and ClickHouse and Grafana have nothing of it.
data_left() {
  local tenant prefix expected got
  [[ ${#DATA[@]} -gt 0 && -f "$WORK/clean-$A.log" && -f "$WORK/clean-$B.log" ]] || return 0
  for tenant in "$A $PA" "$B $PB"; do
    read -r tenant prefix <<<"$tenant"
    for expected in ${DATA[@]+"${DATA[@]}"} ${GRAFANA:+grafana}; do
      case "$expected" in
        buckets) got="deleted the bucket ${prefix}files" ;;
        opensearch) got="deleted the index ${prefix}notes" ;;
        polaris) got="deleted the catalog ${prefix}lake" ;;
        clickhouse) got="deleted the database ${prefix//-/_}ledger" ;;
        grafana) got="deleted the organization tenant-$tenant" ;;
      esac
      if grep -q "^$got" "$WORK/clean-$tenant.log"; then ok "clean-tenant.sh: $got"; else bad "clean-tenant.sh didn't say: $got"; fi
    done
  done
  [[ -n "$CLICKHOUSE" ]] || return 0
  got="$(kubectl -n clickhouse exec "$(kubectl -n clickhouse get pods -l clickhouse.com/role=clickhouse-server -o json | jq -r '.items[0].metadata.name')" -c clickhouse-server -- \
    clickhouse-client -q "SELECT name FROM (SELECT name FROM system.databases UNION ALL SELECT name FROM system.users UNION ALL SELECT name FROM system.roles) WHERE name LIKE 'tt\\_%' OR name LIKE 'tenant\\_tenancy%' SETTINGS show_data_lake_catalogs_in_system_tables = 1" 2>&1)"
  if [[ -z "$got" ]]; then ok "ClickHouse has no database, user or role of them"; else bad "still in ClickHouse: $(paste -sd' ' - <<<"$got")"; fi
}
# A database: out of the repo, refused, confirmed, gone.
database_checks() {
  local ns="${PA}database" got expected
  echo "--- a database"
  got="$(kubectl get validatingadmissionpolicies -l "$LABEL=$A" -o json | jq -r '[.items | length, ([.[].status.typeChecking.expressionWarnings // [] | .[]] | length)] | join(" ")')"
  # And three for each of its three gates. Kubernetes can't check those against the kinds: a Workflow has no fixed fields.
  expected=$((13 + ${ARGO:-0} * 9))
  if [[ "$got" == "$expected 0" ]]; then ok "the tenant has its $expected policies, and Kubernetes has no warning about them"; else bad "policies and warnings about them: $got, not $expected 0"; fi
  if got="$(kubectl -n "$ns" delete clusters.postgresql.cnpg.io gone 2>&1)"; then bad "an administrator DELETED a database by mistake"
  elif grep -q "has to confirm its deletion" <<<"$got"; then ok "an administrator deletes it by mistake: refused"; else bad "an administrator deletes it: $got"; fi
  refuses "to confirm a database that is still in the repo" "is still in the repo" confirm "$ns" cluster/gone
  { config_map ok "$ns"; database keep; } >"$WORK/$A/apps/database/deploy/envs/kind/all.yaml"
  push
  argo annotate --overwrite applications.argoproj.io "$A-database" argocd.argoproj.io/refresh=hard >/dev/null
  sleep 5
  await "$A-database" "take it out of the repo" "The Cluster gone is a database .*has to confirm its deletion"
  if kubectl -n "$ns" get clusters.postgresql.cnpg.io gone >/dev/null 2>&1; then ok "it is still there"; else bad "it is GONE"; fi
  if "$CLEAN" confirm "$ns" cluster/gone --yes >"$WORK/confirm.log" 2>&1 && ! kubectl -n "$ns" get clusters.postgresql.cnpg.io gone >/dev/null 2>&1; then
    ok "after the owner's confirmation it is gone"
  else bad "clean-tenant.sh confirm: $(tail -3 "$WORK/confirm.log")"; fi
  if kubectl -n "$ns" get clusters.postgresql.cnpg.io keep >/dev/null 2>&1; then ok "and the other one isn't"; else bad "the other one is gone, too"; fi
}
# request <digits> [<more fields>]: one for the gate, as JSON
request() {
  local more="${2:-}"
  jq -n --arg name "act-$(printf '%020d' "$1")" --arg ns "${PA}gate" --argjson more "${more:-null}" '{apiVersion: "argoproj.io/v1alpha1", kind: "Workflow",
    metadata: {name: $name, namespace: $ns}, spec: {workflowTemplateRef: {name: "act"}, arguments: {parameters: [{name: "text", value: "hello"}]}}} * ($more // {})'
}
denied() { # <what> <message> <arguments of kubectl>...: refused for this reason
  local what="$1" expected="$2" got; shift 2
  if got="$(kubectl "$@" 2>&1)"; then bad "$what: it WORKED"; elif grep -q "$expected" <<<"$got"; then ok "$what"; else bad "$what: $got"; fi
}
forged() { # a request that says it is approved already
  # Not through a pipe: there, `bad` would count in a subshell, and the run would end with 0 failed.
  denied "$1" "may not have a status" create --dry-run=server --as "system:serviceaccount:${PA}gate:maker" \
    -f <(request 9 '{"status": {"phase": "Running", "nodes": {"x": {"id": "x", "name": "x", "type": "Suspend", "phase": "Succeeded"}}}}')
}
# A request, who can't decide about it, and no answer.
gate_checks() {
  local ns="${PA}gate" maker="system:serviceaccount:${PA}gate:maker" run=$((RANDOM * 32768 + RANDOM)) got="" _
  echo "--- an approval gate"
  [[ -n "$ARGO" ]] || { echo "  skipped: Argo Workflows isn't deployed"; return; }
  forged "a request that says it is approved already is refused"
  may no "who makes a request may change it" update workflows.argoproj.io -n "$ns" --as "$maker"
  may no "the tenant's account may change it" update workflows.argoproj.io -n "$ns" --as "system:serviceaccount:tenant-$A:deployer"
  may no "an approver may make one" create workflows.argoproj.io -n "$ns" --as system:serviceaccount:argo-workflows-system:argo-workflows-sso-approver
  may no "an approver sees requests outside of a gate" list workflows.argoproj.io -n "${PA}ok" --as system:serviceaccount:argo-workflows-system:argo-workflows-sso-approver
  if request "$run" | kubectl create --as "$maker" -f - >/dev/null 2>"$WORK/request.log"; then ok "control: a request"; else bad "a request: $(cat "$WORK/request.log")"; return; fi
  denied "an administrator can't decide about it" "Only an approver who signed in" -n "$ns" label workflows.argoproj.io "act-$(printf '%020d' "$run")" approved=yes
  denied "a request can't be made twice" "already exists" -n "$ns" create --as "$maker" -f <(request "$run")
  for _ in $(seq 1 45); do
    got="$(kubectl -n "$ns" get workflows.argoproj.io "act-$(printf '%020d' "$run")" -o json | jq -r '[.status.phase // "",
      (.status.nodes // {} | .[] | select(.templateName == "approval") | .outputs.parameters[]?.value // ""), (.status.nodes // {} | .[] | select(.templateName == "act") | .phase // .type)] | join(" ")')"
    [[ "$got" != Succeeded* && "$got" != Failed* && "$got" != Error* ]] || break
    sleep 2
  done
  if [[ "$got" == "Succeeded no-answer Skipped" ]]; then ok "without an answer it ends, and the action doesn't happen"; else bad "without an answer: ${got:-nothing}, not Succeeded no-answer Skipped"; fi
}
# The platform next to a tenant with many broken units, and then without its repo.
repo_gone() { # takes the Git server away, and prints what Argo CD says about it
  kubectl -n "$GIT_NS" delete pod git --now --ignore-not-found >/dev/null
  repo_error
}
platform_checks() {
  local message _
  echo "--- the platform"
  message="$(repo_gone)"
  if [[ -n "$message" ]]; then ok "without its repo, the tenant's ApplicationSet has an error"; else bad "the tenant's ApplicationSet doesn't notice that its repo is gone"; fi
  if kubectl -n "${PA}ok" get deployment ok -o name >/dev/null; then ok "what it had deployed is still there"; else bad "its unit is gone"; fi
  argo annotate --overwrite applications.argoproj.io kind-applicationsets argocd.argoproj.io/refresh=hard >/dev/null
  for _ in $(seq 1 40); do
    message="$(argo get applications.argoproj.io kind-applicationsets -o json \
      | jq -r '[.metadata.annotations["argocd.argoproj.io/refresh"] // "", .status.sync.status, .status.health.status] | join(" ")')"
    [[ "$message" != " Synced Healthy" ]] || break
    sleep 3
  done
  if [[ "$message" == " Synced Healthy" ]]; then ok "the platform's root Application is Synced and Healthy"; else bad "the platform's root Application is $message"; fi
}

# What A has, to see that adding B doesn't touch it.
fingerprint() {
  { kubectl get namespaces -l "$LABEL=$A" -o json && kubectl -n "${PA}ok" get configmaps,roles.rbac.authorization.k8s.io,pods,resourcequotas,networkpolicies -o json &&
      argo get applications.argoproj.io "$A-ok" -o json | jq '{items: [{metadata: {name: .metadata.name, uid: .metadata.uid}, sync: .status.operationState.finishedAt}]}'
  } | jq -cS '.items[] | [.metadata.name, .metadata.uid, .sync]'
}

# As for a real tenant: out of the documents, deploy, then clean-tenant.sh.
down() {
  local tenant left
  echo "==> Taking the dummy tenants away..."
  if argo get applications.argoproj.io "$A-ok" >/dev/null 2>&1; then
    repo_gone >/dev/null # as long as its folder is in the repo, the unit comes back
    "$CLEAN" unit "$A" ok --yes >"$WORK/clean-unit.log" 2>&1 || tail -20 "$WORK/clean-unit.log"
    left="$(kubectl -n "${PA}ok" get deployment/ok configmap/ok --ignore-not-found -o name
      [[ -z "$KEYCLOAK" ]] || kubectl -n keycloak get keycloakoidcclients.k8s.keycloak.org "$A-client" --ignore-not-found -o name)"
    if [[ -n "$left" ]]; then bad "clean-tenant.sh unit left something of the unit: $left"
    elif kubectl get namespace "${PA}ok" >/dev/null 2>&1; then ok "clean-tenant.sh unit deleted all that the unit made, and not its namespace"
    else bad "clean-tenant.sh unit deleted the namespace too"; fi
  fi
  if [[ -n "$(argo get applications.argoproj.io -l "$LABEL in ($A,$B)" -o name)" ]]; then deploy without "without the dummy tenants"; fi
  # A grant that was taken back: the account may not delete that client any more, and clean-tenant.sh has to do it.
  if [[ -n "$KEYCLOAK" ]] && argo get applications.argoproj.io "tenant-$A-delivery" "$A-old-client" >/dev/null 2>&1; then
    argo patch applications.argoproj.io "tenant-$A-delivery" --type merge -p "{\"spec\": {\"source\": {\"helm\": {\"valuesObject\": {\"tenant\": {\"spec\": {\"grants\": {\"keycloak\": {\"clients\": [\"$A-new-\"]}}}}}}}}}" >/dev/null
    for _ in $(seq 1 40); do
      left="$(kubectl get validatingadmissionpolicies "tenant-$A-keycloak" -o json)"
      [[ "$left" != *"has only $A-new-"* ]] || break
      sleep 2
    done
    for _ in $(seq 1 15); do # the API server uses a changed policy some seconds later
      left="$(kubectl -n keycloak delete keycloakoidcclients.k8s.keycloak.org "$A-old" --dry-run=server --as "system:serviceaccount:tenant-$A:deployer" 2>&1 || true)"
      ! grep -q "isn't one of the tenant" <<<"$left" || break
      sleep 2
    done
    if grep -q "isn't one of the tenant" <<<"$left"; then ok "without its grant, the account can't delete its client any more"; else bad "without its grant: $left"; fi
  fi
  # A gate out of the document: its rules stay until the namespace is gone, because what makes the requests stays too.
  if [[ -n "$ARGO" ]] && argo get applications.argoproj.io "tenant-$A-base" "$A-gate" >/dev/null 2>&1; then
    argo get applications.argoproj.io "tenant-$A-base" -o json \
      | jq --arg name "${PA}gate" '{spec: {source: {helm: {valuesObject: {tenant: {spec: {grants: {namespaces: {names: [.spec.source.helm.valuesObject.tenant.spec.grants.namespaces.names[] | select(.name != $name)]}}}}}}}}}' >"$WORK/without-gate.json"
    argo patch applications.argoproj.io "tenant-$A-base" --type merge --patch-file "$WORK/without-gate.json" >/dev/null
    for _ in $(seq 1 40); do
      [[ -n "$(kubectl -n "${PA}gate" get role tenant-deployer --ignore-not-found -o name)" ]] || break
      sleep 2
    done
    if [[ -z "$(kubectl -n "${PA}gate" get role tenant-deployer gate-approver --ignore-not-found -o name)" ]]; then ok "a gate without an entry in the document has no rights and no approver"
    else bad "the rights in ${PA}gate are still there"; fi
    forged "but its rules are still there"
    if ! { "$CLEAN" unit "$A" gate --yes && "$CLEAN" namespace "${PA}gate" --yes; } >"$WORK/clean-gate.log" 2>&1; then tail -20 "$WORK/clean-gate.log"; fi
    left="$(kubectl get namespace "${PA}gate" --ignore-not-found -o name; kubectl get validatingadmissionpolicies,validatingadmissionpolicybindings -l "platform.karchistrate.dev/gate=${PA}gate" -o name)"
    if [[ -z "$left" ]]; then ok "clean-tenant.sh namespace deleted the gate with its rules"; else bad "still there of the gate: $left"; fi
  fi
  argo delete applications.argoproj.io tenancy-test-repo tenancy-test-unmapped --ignore-not-found >/dev/null
  argo delete appprojects.argoproj.io tenancy-test-unmapped --ignore-not-found >/dev/null
  argo delete secrets tenancy-test-unmapped --ignore-not-found >/dev/null
  if [[ -n "$GRAFANA" ]]; then
    person delete "$A-ann" && person delete "$B-bob" || bad "the dummy people are still in Keycloak"
    forget_in_grafana "$A-ann" "$B-bob" || bad "the dummy people are still in Grafana"
  fi
  # A's data grants are gone already, B's are still there: the data of both has to go.
  for tenant in "$A" "$B"; do
    [[ -z "$(kubectl get namespaces -l "$LABEL=$tenant" -o name)" ]] || "$CLEAN" tenant "$tenant" --yes >"$WORK/clean-$tenant.log" 2>&1 \
      || { tail -20 "$WORK/clean-$tenant.log"; bad "clean-tenant.sh tenant $tenant"; }
  done
  data_left
  kubectl delete namespace "$GIT_NS" --ignore-not-found >/dev/null
  argo patch configmap argocd-tls-certs-cm --type json -p "[{\"op\": \"remove\", \"path\": \"/data/$GIT_HOST\"}]" >/dev/null 2>&1 || true
  left="$({ kubectl get namespaces -l "$LABEL in ($A,$B)" -o name
    kubectl get jobs,configmaps,serviceaccounts,externalsecrets.external-secrets.io,secretstores.external-secrets.io,passwords.generators.external-secrets.io -A -l "$LABEL in ($A,$B)" -o name
    kubectl get roles,rolebindings,secrets,applications.argoproj.io,applicationsets.argoproj.io,appprojects.argoproj.io -A -l "$LABEL in ($A,$B)" -o name
    [[ -z "$KEYCLOAK" ]] || kubectl -n keycloak get keycloakoidcclients.k8s.keycloak.org "$A-client" "$A-old" "$A-sso" "$A-cli" --ignore-not-found -o name
    [[ -z "$KEYCLOAK" ]] || kubectl -n keycloak get configmaps,externalsecrets.external-secrets.io,passwords.generators.external-secrets.io -l "$LABEL in ($A,$B)" -o name
    [[ -z "$KEYCLOAK" ]] || kubectl -n keycloak get referencegrants.gateway.networking.k8s.io -l "$LABEL in ($A,$B)" -o name
    [[ -z "$KEYCLOAK" ]] || realm_names
    kubectl get validatingadmissionpolicies,validatingadmissionpolicybindings -l "$LABEL in ($A,$B)" -o name
    [[ -z "$KAFKA" ]] || kubectl -n kafka get kafkatopics.kafka.strimzi.io "${PA%-}.ok" --ignore-not-found -o name
    find "${LOCAL_VAULTS_DIR:-$REPO_ROOT/local_mount/local-vaults}" -name "tenant-tenancy-test-*" 2>/dev/null; } | paste -sd' ' -)"
  if [[ -z "$left" ]]; then ok "clean-tenant.sh left nothing of the two tenants"; else bad "still there: $left"; fi
}

checks() {
  echo "--- what the tenant tries through its repo"
  unit_checks
  other_checks
  keycloak_checks
  app_checks
  secret_checks
  data_checks
  [[ "$ACTION" != run ]] || data_gone_checks
  database_checks
  gate_checks
  platform_checks
  clean_checks
  echo; echo "$PASSED ok, $FAILED failed"
}
# What clean-tenant.sh must not delete, because it would come back or because it isn't a tenant's.
clean_checks() {
  echo "--- clean-tenant.sh refuses"
  refuses "a tenant that still has a document" "still has a document" tenant "$A"
  refuses "a namespace that is still in the document" "still in the document" namespace "${PA}ok"
  refuses "the namespace of the account" "goes last" namespace "tenant-$A"
  [[ -z "$SECRETS" ]] || refuses "the vault of its secrets" "still in the document" namespace "tenant-$A-vault"
  refuses "a namespace that isn't a tenant's" "isn't a namespace of a tenant" namespace "$GIT_NS" # if it fails, only this one is gone
}
refuses() { # <what> <message> <arguments>...
  local what="$1" expected="$2" got; shift 2
  if got="$("$CLEAN" "$@" --yes 2>&1)"; then bad "$what: it DELETED it"
  elif grep -q "$expected" <<<"$got"; then ok "$what"; else bad "$what: $got"; fi
}

# The real tenants of this installation stay: in both folders.
mkdir -p "$WORK/with" "$WORK/without"
if [[ -n "${TENANTS_DIR:-}" ]]; then cp -R "$TENANTS_DIR"/. "$WORK/with"; cp -R "$TENANTS_DIR"/. "$WORK/without"; fi
units
case "$ACTION" in
  down) down; ((FAILED == 0)) ;;
  check) checks; ((FAILED == 0)) ;;
  run)
    "$DEPLOY" kind --check >"$WORK/check.log" 2>&1 || {
      cat "$WORK/check.log"; echo "Error: these variables aren't those that the cluster was deployed with. Nothing was changed." >&2; exit 1; }
    git_server
    names=(); for entry in "${UNITS[@]}"; do names+=("${entry%%|*}"); done
    document "$A" "$PA" "${names[@]}" connect # no unit: only for the lists of Kafka and Spark
    deploy with "with the tenant $A"
    refresh
    for _ in $(seq 1 60); do ! grep -q "^successfully synced" <<<"$(says "$A-ok")" || break; sleep 3; done
    kubectl -n "${PA}ok" rollout status deployment/ok --timeout=60s >/dev/null || true
    if [[ -n "$SECRETS" ]]; then secret_value "$A" api; secret_value "$A" more; fi
    before="$(fingerprint)"
    document "$B" "$PB" ok
    deploy with "with the tenant $B, while $A runs"
    refresh
    [[ -z "$SECRETS" ]] || secret_value "$B" api
    echo "--- a second tenant"
    for _ in $(seq 1 60); do ! grep -q "^successfully synced" <<<"$(says "$B-ok")" || break; sleep 3; done
    if grep -q "^successfully synced" <<<"$(says "$B-ok")"; then ok "its unit is there"; else bad "its unit: $(says "$B-ok")"; fi
    after="$(fingerprint)" || after="it can't be read"
    if [[ "$before" == "$after" ]]; then ok "nothing of the first one was synced or replaced ($(wc -l <<<"$before") objects)"
    else bad "the first tenant changed: $(diff <(echo "$before") <(echo "$after") || true)"; fi
    checks
    if [[ -n "$KEEP" ]]; then echo "The dummy tenants are still there: $0 down"; else down; fi
    ((FAILED == 0)) ;;
esac
