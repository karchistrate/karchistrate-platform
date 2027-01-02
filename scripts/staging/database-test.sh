#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Prove on a running kind cluster that a tenant's database is backed up, restored and switched with pull requests (docs/adr/0016).
# Run it with every upgrade of CloudNativePG, the Barman plugin, Argo CD and Argo Workflows (infrastructure/UPGRADING.md).
#
# It adds a dummy tenant, dbtest, with a private Git repo in the cluster. Its units are the example in infrastructure/examples/tenant-database,
# which uses the chart platform-db, and the patches there are its pull requests. The chart is the one of this checkout, in the unit's folder
# charts/, and not the one in the registry. At the end the tenant is taken away again.
#
# Usage:
#   scripts/staging/database-test.sh run [--keep]       # backup, drill, restore, switch, back, sleep, remove. About 20 minutes
#   scripts/staging/database-test.sh rebuilt <folder>   # after `run --keep`, and after the cluster was made again with the same local_mount/:
#                                                       # the same repos on the new cluster. <folder> is what `run` named. About 10 minutes
#   scripts/staging/database-test.sh down               # take away what a run left
#
# KUBECONFIG has to be of a kind cluster with at least rustfs, postgres, argo-workflows and shared-infra. deploy-argo-cd.sh runs, so export the same
# SETTINGS_FILE, BOOTSTRAP_VALUES_EXTRA, TENANTS_DIR, ARGOCD_TARGET_REVISION and ARGOCD_REPO_PUBLIC/_TOKEN that the cluster was deployed with.
# Needs what deploy-argo-cd.sh needs, and openssl. The Git server in the cluster installs git from Alpine's repo.
# ---------------------------------------------------------------------------
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DEPLOY="$REPO_ROOT/scripts/bootstrap/deploy-argo-cd.sh"
CLEAN="$REPO_ROOT/scripts/bootstrap/clean-tenant.sh"
EXAMPLE="$REPO_ROOT/infrastructure/examples/tenant-database"
T=dbtest                                # the tenant. Its units: orders, which goes all the way, and stock, for the rebuilt cluster
GIT_NS=database-test GIT_HOST=git.database-test.svc
LABEL=platform.karchistrate.dev/tenant
PASSED=0 FAILED=0

usage() { sed -n '/^# Usage:/,/^# KUBECONFIG/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
ACTION="${1:-}" KEEP=""
case "$ACTION:$#:${2:-}" in run:1:) ;; run:2:--keep) KEEP=1 ;; rebuilt:2:*) ;; down:1:) ;; *) usage ;; esac
[[ "$(kubectl config current-context)" == kind-* ]] || { echo "Error: KUBECONFIG isn't of a kind cluster." >&2; exit 1; }
# shellcheck source=SCRIPTDIR/../lib/settings.sh
source "$REPO_ROOT/scripts/lib/settings.sh"
REGISTRY="$(setting registry)"
if [[ "$ACTION" == rebuilt ]]; then WORK="$(cd "$2" && pwd)"; else WORK="$(mktemp -d)"; fi
echo "Files of this run: $WORK"
argo() { kubectl -n argocd "$@"; }
ok() { echo "  ok    $(date +%T) $1"; PASSED=$((PASSED + 1)); }
bad() { echo "  FAIL  $(date +%T) $1"; FAILED=$((FAILED + 1)); }
# <seconds> <what> <command>...: until it succeeds. The command may say something: it is shown.
await() {
  local deadline=$((SECONDS + $1)) what="$2" start=$SECONDS said; shift 2
  while ! said="$("$@" 2>&1)"; do
    if ((SECONDS >= deadline)); then bad "$what: not after $((SECONDS - start)) s. $(tail -3 <<<"$said")"; return 1; fi
    sleep 2
  done
  ok "$what${said:+: $(tail -1 <<<"$said")} ($((SECONDS - start)) s)"
}
is() { if [[ "$2" == "$3" ]]; then ok "$1: $2"; else bad "$1: ${2:-nothing}, not $3"; fi; }   # <what> <got> <expected>
has() { if grep -qE "$3" <<<"$2"; then ok "$1: $(grep -m1 -oE "$3" <<<"$2")"; else bad "$1: expected /$3/, got: $(tail -3 <<<"$2")"; fi; } # <what> <text> <pattern>

# --- the repo of the tenant ------------------------------------------------------
folder() { echo "$WORK/$T/apps/$1/deploy/envs/kind"; } # <unit>
unit() { # <unit>: the example, with other names
  mkdir -p "$(folder "$1")/templates" "$(folder "$1")/charts"
  local file
  for file in "$EXAMPLE"/deploy/envs/kind/*.yaml; do named "$1" <"$file" >"$(folder "$1")/${file##*/}"; done
  "$REPO_ROOT/scripts/golden-path/package.sh" "$(folder "$1")/charts" platform-db >/dev/null
}
named() { sed "s/acme/$T/g; s/orders/$1/g"; }
pull_request() { # <unit> <patch> [<sed on the values>]: one of the example's
  echo "==> The pull request $2 for $1"
  named "$1" <"$EXAMPLE/pull-requests/$2.patch" | git -C "$WORK/$T" apply --directory="apps/$1" -
  [[ -z "${3:-}" ]] || edit "$1" "$3"
  push "$2 for $1"
}
edit() { sed "$2" "$(folder "$1")/values.yaml" >"$WORK/values.yaml"; mv "$WORK/values.yaml" "$(folder "$1")/values.yaml"; } # <unit> <sed>
push() { # <message>
  git -C "$WORK/$T" add -A
  git -C "$WORK/$T" -c user.name=database-test -c user.email=database-test@example.com -c commit.gpgsign=false commit -q --allow-empty -m "$1"
  rm -rf "$WORK/repos/$T.git"; git clone -q --bare "$WORK/$T" "$WORK/repos/$T.git"
  tar -C "$WORK/repos" -cf - . | kubectl -n "$GIT_NS" exec -i git -- tar -C /repos -xf -
  argo annotate --overwrite applications.argoproj.io -l "$LABEL=$T" argocd.argoproj.io/refresh=hard >/dev/null 2>&1 || true
  argo annotate --overwrite applicationsets.argoproj.io -l "$LABEL=$T" argocd.argoproj.io/application-set-refresh=true >/dev/null 2>&1 || true
}
git_server() { # as in tenancy-test.sh
  echo "==> A Git server with a private repo for the tenant ($GIT_HOST)..."
  openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj "/CN=$GIT_HOST" -addext "subjectAltName=DNS:$GIT_HOST" -keyout "$WORK/tls.key" -out "$WORK/tls.crt" 2>/dev/null
  kubectl create namespace "$GIT_NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$GIT_NS" create secret tls git --cert="$WORK/tls.crt" --key="$WORK/tls.key" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$GIT_NS" create configmap git --from-file="$SCRIPT_DIR/tenancy-test/git-server.py" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  argo patch configmap argocd-tls-certs-cm --type merge -p "$(jq -n --arg host "$GIT_HOST" --rawfile cert "$WORK/tls.crt" '{data: {($host): $cert}}')" >/dev/null
  kubectl -n "$GIT_NS" delete pod git --now --ignore-not-found >/dev/null
  kubectl apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: git, namespace: $GIT_NS, labels: {app: git}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
    - name: git
      image: docker.io/library/alpine:3.22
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
}
document() {
  mkdir -p "$WORK/with/$T" "$WORK/without"
  if [[ -n "${TENANTS_DIR:-}" ]]; then cp -R "$TENANTS_DIR"/. "$WORK/with"; cp -R "$TENANTS_DIR"/. "$WORK/without"; fi
  cat >"$WORK/with/$T/tenant.yaml" <<YAML
apiVersion: config.autonomous.karchistrate.dev/v1alpha1
kind: Tenant
metadata: {name: $T}
spec:
  description: A dummy of scripts/staging/database-test.sh
  environment: kind
  sources: [{repoURL: "https://$GIT_HOST:8443/$T.git", revision: main, units: ["apps/*"]}]
  grants:
    autonomy: A0
    namespaces:
      prefixes: [$T-]
      names: [{name: $T-orders}, {name: $T-stock}]
      quota: {pods: 20, cpu: "2", memory: 4Gi, storage: 10Gi}
    buckets:
      - {name: $T-orders-db, databases: [$T-orders/orders]}
      - {name: $T-stock-db, databases: [$T-stock/stock]}
    secrets:
      - {name: orders, namespaces: [$T-orders]}
      - {name: stock, namespaces: [$T-stock]}
YAML
}
deploy() { # <with|without>
  echo "==> deploy-argo-cd.sh kind, $1 the tenant $T..."
  # deploy-argo-cd.sh reads the tenant's repo too, for the names of its databases, and can't reach the Git server in the cluster: it gets the same
  # repo from here.
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$WORK/repos/$T.git.insteadOf" GIT_CONFIG_VALUE_0="https://$GIT_HOST:8443/$T.git" \
  TENANTS_DIR="$WORK/$1" TENANT_REPO_CREDENTIAL_DBTEST="$(cat "$WORK/repos/$T.token" 2>/dev/null || true)" "$DEPLOY" kind >"$WORK/deploy.log" 2>&1 || { tail -30 "$WORK/deploy.log"; exit 1; }
}
password() { # <unit>: as the operator of the installation writes it. After a rebuild, local-vaults.sh has brought it back
  local _
  for _ in $(seq 1 90); do ! kubectl get namespace "tenant-$T-vault" >/dev/null 2>&1 || break; sleep 2; done
  kubectl -n "tenant-$T-vault" get secret "$1" >/dev/null 2>&1 && return
  openssl rand -hex 24 | tr -d '\n' | kubectl -n "tenant-$T-vault" create secret generic "$1" --from-literal=username="$1" --from-file=password=/dev/stdin >/dev/null
}
shop() { # <unit>: a program of the tenant, with an account of its own. It has the address of the database, its password, and its CA
  kubectl apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: shop, namespace: $T-$1, labels: {app.kubernetes.io/name: shop}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
    - name: main
      image: $REGISTRY/postgresql:18.4
      command: [sleep, infinity]
      env:
        - {name: PGHOST, value: $1.$T-$1.svc}
        - {name: PGDATABASE, value: $1}
        - {name: PGSSLMODE, value: verify-full}
        - {name: PGSSLROOTCERT, value: /ca/ca.crt}
        - {name: PGCONNECT_TIMEOUT, value: "5"}
        - {name: PGUSER, valueFrom: {secretKeyRef: {name: $T-$1, key: username}}}
        - {name: PGPASSWORD, valueFrom: {secretKeyRef: {name: $T-$1, key: password}}}
      resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {memory: 128Mi}}
      securityContext: {allowPrivilegeEscalation: false, runAsNonRoot: true, capabilities: {drop: [ALL]}, seccompProfile: {type: RuntimeDefault}}
      volumeMounts: [{name: ca, mountPath: /ca}]
  volumes: [{name: ca, secret: {secretName: $1-tls, items: [{key: ca.crt, path: ca.crt}]}}]
YAML
  kubectl -n "$T-$1" wait pod/shop --for=condition=Ready --timeout=180s >/dev/null
}
# --- questions ---------------------------------------------------------------------
sql() { kubectl -n "$T-$1" exec shop -- psql -v ON_ERROR_STOP=1 -Atqc "$2"; }                                  # <unit> <SQL>: as the program, over its address
in_generation() { kubectl -n "$T-$1" exec "$2-1" -c postgres -- psql -v ON_ERROR_STOP=1 -Atqc "$3" "${4:-$1}"; } # <unit> <generation> <SQL>: as postgres, in this one
health() { argo get applications.argoproj.io "$T-$1" -o json | jq -r '.status.health.status // "none"'; }
healthy() { [[ "$(health "$1")" == "$2" ]]; } # <unit> <health>
says() { argo get applications.argoproj.io "$T-$1" -o json | jq -r '[.status.operationState.message, .status.operationState.syncResult.resources[]?.message, .status.conditions[]?.message] | .[] | select(.)'; }
# <unit>: Argo CD has deployed the last commit, all of it, and sees no difference to Git.
synced() {
  argo get applications.argoproj.io "$T-$1" -o json | jq -er --arg commit "$(git -C "$WORK/$T" rev-parse HEAD)" \
    '.status | select(.sync.status == "Synced" and .operationState.phase == "Succeeded" and .operationState.syncResult.revision == $commit) | .operationState.message' \
    || { argo get applications.argoproj.io "$T-$1" -o json | jq -r '.status.resources[]? | select(.status != "Synced") | "\(.kind) \(.name) is \(.status)"'; argo annotate --overwrite applications.argoproj.io "$T-$1" argocd.argoproj.io/refresh=normal >/dev/null; says "$1"; return 1; }
}
cluster() { kubectl -n "$T-$1" get clusters.postgresql.cnpg.io "$2" -o json; } # <unit> <generation>
ready() { cluster "$1" "$2" | jq -e '.status.readyInstances == 1' >/dev/null; }
backed_up() { kubectl -n "$T-$1" get objectstores.barmancloud.cnpg.io "$1" -o json | jq -er --arg name "$2" '.status.serverRecoveryWindow[$name].firstRecoverabilityPoint // empty | "can be restored since \(.)"'; }
archived() { # <unit> <generation>: what was written until now is in the archive. Without this it takes up to five minutes
  local wal
  in_generation "$1" "$2" "SELECT pg_create_restore_point('database-test')" >/dev/null # without anything new, there would be no file to archive
  wal="$(in_generation "$1" "$2" "SELECT pg_walfile_name(pg_switch_wal())")"
  await 120 "the archive of $2 has all until now" archive_has "$1" "$2" "$wal"
}
archive_has() { [[ ! "$(in_generation "$1" "$2" "SELECT coalesce(last_archived_wal, '') FROM pg_stat_archiver")" < "$3" ]]; }
selected() { kubectl -n "$T-$1" get service "$1" -o json | jq -r '.spec.selector["cnpg.io/cluster"]'; }
# A program with a connection that stays open, and that comes back when it ends.
writer() { # <unit>
  kubectl -n "$T-$1" exec shop -- bash -c 'nohup bash -c "while :; do while :; do echo \"INSERT INTO writes DEFAULT VALUES;\"; sleep 0.2; done | psql -v ON_ERROR_STOP=1 -q; sleep 0.3; done" >/tmp/writer.log 2>&1 &'
}
writes() { in_generation "$1" "$2" "SELECT count(*) FROM writes WHERE at > now() - interval '5 seconds'"; }
writing() { [[ "$(writes "$1" "$2")" -gt 0 ]]; }
# <unit> <old> <new>: the old one had stopped before the Service changed, and the program goes on in the new one.
switched() {
  local stopped moved
  await 300 "Argo CD has deployed all of it" synced "$1" || says "$1"
  is "the Service $1 leads to" "$(selected "$1")" "$3"
  stopped="$(kubectl -n "$T-$1" get pod "$2-1" -o json | jq -r '.status.conditions[] | select(.type == "Ready" and .status == "False") | .lastTransitionTime')"
  moved="$(kubectl -n "$T-$1" get service "$1" -o json --show-managed-fields | jq -r '[.metadata.managedFields[] | select(.manager | test("argocd")) | .time] | max')"
  if [[ -n "$stopped" && ! "$moved" < "$stopped" ]]; then ok "$2 had stopped ($stopped) before the Service changed ($moved)"; else bad "$2 stopped at ${stopped:-no time}, and the Service changed at $moved"; fi
  await 60 "the program, whose connection was open, writes into $3 now" writing "$1" "$3"
  await 60 "the unit is Healthy, with the fenced $2" healthy "$1" Healthy
}

# --- the parts of the test -----------------------------------------------------------
begin() { # the database, its backup, and a drill that comes by its schedule
  local at
  echo "--- a database with a backup"
  await 300 "Argo CD has deployed the unit" synced orders || says orders
  await 400 "orders-g1 runs" ready orders orders-g1
  await 300 "its first base backup" backed_up orders orders-g1
  await 60 "the unit is Healthy" healthy orders Healthy
  shop orders
  sql orders "CREATE TABLE orders (id int PRIMARY KEY, created timestamptz DEFAULT now()); CREATE TABLE writes (at timestamptz DEFAULT clock_timestamp()); INSERT INTO orders SELECT generate_series(1, 1000)"
  is "a program with its own account reads over TLS, and checks the certificate (verify-full)" "$(sql orders "SELECT count(*) FROM orders")" 1000
  archived orders orders-g1
  # By its schedule, and not by hand. In three minutes, so that Argo CD has it in time.
  at="$(date -u -d "+3 minutes" "+%-M %-H" 2>/dev/null || date -u -v+3M "+%-M %-H")"
  printf '    schedule: "%s * * *"\n' "$at" >>"$(folder orders)/values.yaml" # the last key there is `drill`
  push "The drill at $at UTC"
  await 120 "the drill is planned for $at UTC" synced orders
}
drilled() { kubectl -n "$T-orders" get workflows.argoproj.io -l platform.karchistrate.dev/restore-drill,workflows.argoproj.io/cron-workflow=orders-drill -o json | jq -er '
  [.items[] | select(.status.finishedAt)][0] // empty | "\(.status.phase) \(.metadata.annotations["workflows.argoproj.io/scheduled-time"]) \([.status.nodes[] | .outputs.parameters[]? | select(.name == "result") | .value][0])"'; }
drill() { # <rows that it has to find>
  local said objects
  echo "--- the restore drill"
  if await 720 "a drill has run on its schedule" drilled; then
    said="$(drilled)"
    has "it ended well, and its query found the data" "$said" "^Succeeded .* $1 orders, the last one from .*"
  else kubectl -n "$T-orders" get workflows.argoproj.io -o json | jq -r '.items[].status | .message, (.nodes // {} | .[] | "\(.displayName) \(.phase) \(.message // "")")'; fi
  is "its database is gone, without the owner" "$(kubectl -n "$T-orders" get clusters.postgresql.cnpg.io orders-drill --ignore-not-found -o name)" ""
  objects="$(kubectl -n "$T-orders" get objectstores.barmancloud.cnpg.io orders -o json | jq -r '.status.serverRecoveryWindow | keys | join(" ")')"
  if [[ "$objects" != *drill* ]]; then ok "and it archived nothing: the archive has $objects"; else bad "the drill archived something: $objects"; fi
}
restore() {
  local when uid
  echo "--- a mistake, and a restore to just before it"
  when="$(in_generation orders orders-g1 "SELECT now()")"; sleep 2
  uid="$(kubectl -n "$T-orders" get pod orders-g1-1 -o json | jq -r .metadata.uid)"
  sql orders "DELETE FROM orders WHERE id > 10"
  archived orders orders-g1
  writer orders
  pull_request orders 1-restore "s/2027-01-15 09:30:00+00/$when/"
  await 120 "Argo CD has deployed it, and doesn't wait for the restore" synced orders
  if ready orders orders-g2; then echo "        (orders-g2 was ready by then already)"; fi
  await 400 "orders-g2 runs" ready orders orders-g2
  is "it has what was there before the mistake" "$(in_generation orders orders-g2 "SELECT count(*) FROM orders")" 1000
  is "orders-g1 has run on" "$(in_generation orders orders-g1 "SELECT count(*) FROM orders") $(kubectl -n "$T-orders" get pod orders-g1-1 -o json | jq -r .metadata.uid)" "10 $uid"
  await 300 "its first base backup" backed_up orders orders-g2
  await 60 "the program writes into orders-g1" writing orders orders-g1
}
switch() {
  echo "--- the switch, and back, and again"
  pull_request orders 2-switch
  switched orders orders-g1 orders-g2
  is "a program finds all that was there before the mistake" "$(sql orders "SELECT count(*) FROM orders")" 1000
  git -C "$WORK/$T" tag -f switched >/dev/null
  pull_request orders back
  switched orders orders-g2 orders-g1
  git -C "$WORK/$T" checkout -q switched -- apps; push "The switch again"
  switched orders orders-g1 orders-g2
}
clean_up() {
  local said
  echo "--- the old generation"
  pull_request orders 3-sleep
  await 180 "Argo CD has deployed it, and doesn't wait for a sleeping database" synced orders
  await 240 "orders-g1 sleeps, and the unit is Suspended" healthy orders Suspended
  is "it has no pod" "$(kubectl -n "$T-orders" get pods -l cnpg.io/cluster=orders-g1 -o name)" ""
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: later, annotations: {argocd.argoproj.io/sync-wave: "-5"}}\n' >"$(folder orders)/templates/later.yaml"; push "Something else, while it sleeps"
  await 180 "a later sync goes through while it sleeps" synced orders
  said="$("$CLEAN" backups "$T-orders" orders/orders-g1 --yes 2>&1 || true)"
  has "clean-tenant.sh backups refuses while the database is there" "$said" "orders-g1 is still there"
  pull_request orders 4-remove
  await 180 "Argo CD leaves it there, and shows that it isn't in Git any more" left orders orders-g1
  said="$(kubectl -n "$T-orders" delete clusters.postgresql.cnpg.io orders-g1 --dry-run=server 2>&1 || true)"
  has "and nobody may delete it just like that" "$said" "The Cluster orders-g1 is a database .*has to confirm its deletion"
  said="$("$CLEAN" confirm "$T-orders" cluster/orders-g1 --yes 2>&1 && "$CLEAN" confirm "$T-orders" scheduledbackup/orders-g1 --yes 2>&1)" || true
  is "after the owner's confirmation it is gone" "$(kubectl -n "$T-orders" get clusters.postgresql.cnpg.io,scheduledbackups.postgresql.cnpg.io,persistentvolumeclaims -o json | jq -r '[.items[].metadata.name | select(startswith("orders-g1"))] | join(" ")')" ""
  await 180 "and Argo CD is content" synced orders
  await 120 "the unit is Healthy" healthy orders Healthy
  is "the program goes on" "$(sql orders "SELECT count(*) FROM orders")" 1000

  said="$("$CLEAN" backups "$T-orders" orders/orders-g1 --yes 2>&1 || true)"
  has "its backups stay as long as orders-g2 doesn't have the whole retention time" "$said" "orders-g2 can be restored only since .* \(7d\)"
  # As if eight days had gone by.
  kubectl -n "$T-orders" patch objectstores.barmancloud.cnpg.io orders --subresource=status --type merge -p "$(jq -nc '{status: {serverRecoveryWindow: {"orders-g2": {firstRecoverabilityPoint: (now - 8 * 86400 | todate)}}}}')" >/dev/null
  said="$("$CLEAN" backups "$T-orders" orders/orders-g1 --yes 2>&1 || true)"
  has "after that, clean-tenant.sh backups shows the folder" "$said" "$T-orders-db/orders-g1/ has [0-9]+ objects, [0-9]+ MiB"
  has "and deletes it" "$said" "^Done"
  is "the folder of orders-g2 is there, that of orders-g1 isn't" "$(folders orders)" "orders-g2"
}
# <unit> <generation>: the sync of the last commit went well, and only this generation is too much on the cluster.
left() {
  argo annotate --overwrite applications.argoproj.io "$T-$1" argocd.argoproj.io/refresh=normal >/dev/null
  argo get applications.argoproj.io "$T-$1" -o json | jq -er --arg commit "$(git -C "$WORK/$T" rev-parse HEAD)" --arg name "$2" '.status
    | select(.operationState.phase == "Succeeded" and .operationState.syncResult.revision == $commit)
    | [.resources[] | select(.status != "Synced")] | select(length > 0 and all(.[]; .requiresPruning and .name == $name)) | map(.kind) | sort | join(", ")'
}
# <unit>: the folders in its bucket, from RustFS's files.
folders() { kubectl -n rustfs exec deployment/rustfs -c rustfs -- find "/data/$T-$1-db" -name xl.meta | cut -d/ -f4 | sort -u | paste -sd' ' -; }
backup_check() { # <what> <pattern>...: what the hourly check of all databases says
  local job said what="$1" pattern; shift
  job="database-backups-test-$RANDOM"
  kubectl -n cnpg-system create job "$job" --from=cronjob/database-backups >/dev/null
  for _ in $(seq 1 60); do said="$(kubectl -n cnpg-system logs "job/$job" 2>/dev/null || true)"; ! grep -q " databases, " <<<"$said" || break; sleep 2; done
  for pattern in "$@"; do has "$what" "$said" "$pattern"; done
  CHECKED="$said"
  kubectl -n cnpg-system delete job "$job" --wait=false >/dev/null
}
checks_of_all() {
  echo "--- the check of all databases"
  backup_check "a database without an archive is named, although CloudNativePG says that archiving works" "WRONG $T-stock/bare has no backup"
  if grep -qE "WRONG $T-orders/|WRONG $T-stock/stock" <<<"$CHECKED"; then bad "it names a database that is fine: $CHECKED"; else ok "and the others of the tenant aren't"; fi
  has "one that needs none is left out, with its reason" "$CHECKED" "argo-workflows-db has no backup on purpose"
  has "the platform's own" "$CHECKED" "^[0-9]+ databases, [0-9]+ problems"
  grep '^WRONG' <<<"$CHECKED" | sed 's/^/        /' || true
  is "and the platform's Application stays" "$(argo get applications.argoproj.io kind-postgres-backup-check -o json | jq -r .status.health.status)" Healthy
}

rebuilt() {
  local said
  echo "--- the same repos on a cluster that was made again"
  said="$(sed -n '/before they were deployed/,/^Done/p' "$WORK/deploy.log")"
  has "deploy-argo-cd.sh names the database that would start empty" "$said" "$T-stock/stock-g1 was used before"
  has "and the one that would be restored again" "$said" "$T-orders/orders-g2 was used before"
  await 400 "stock-g1 runs" ready stock stock-g1
  await 300 "and Argo CD shows that it isn't the old one: Degraded" healthy stock Degraded
  # Argo CD's text and that of the hourly check say where to look (test-health.py): both depend on this message, and on that line of the log.
  has "what CloudNativePG says about it" "$(cluster stock stock-g1 | jq -r '.status.conditions[] | select(.type == "ContinuousArchiving") | .message')" "exit status 1$"
  has "and Barman, in its log" "$(kubectl -n "$T-stock" logs stock-g1-1 -c plugin-barman-cloud | jq -rR 'fromjson? | .msg')" "Expected empty archive"
  is "it is empty" "$(in_generation stock stock-g1 "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")" 0
  if ! ready orders orders-g2 && ! healthy orders Healthy; then ok "orders-g2, which began with a restore, doesn't run: $(cluster orders orders-g2 | jq -r .status.phase), and the unit is $(health orders)"; else bad "orders-g2 runs"; fi
  backup_check "the check of all databases names it, too" "WRONG $T-stock/stock-g1 can't archive: .*another database had this name before"

  echo "--- restored from what it had before, away from a database whose archiving fails"
  shop stock
  pull_request stock 1-restore '/targetTime/d'
  await 180 "Argo CD has deployed it, although stock-g1 is Degraded" synced stock
  await 400 "stock-g2 runs" ready stock stock-g2
  is "it has all that the old cluster had" "$(in_generation stock stock-g2 "SELECT count(*) FROM stock")" 500
  await 300 "its first base backup" backed_up stock stock-g2
  writer stock
  pull_request stock 2-switch
  switched stock stock-g1 stock-g2
  is "a program finds its data again" "$(sql stock "SELECT count(*) FROM stock")" 500
  pull_request stock 3-sleep
  await 180 "Argo CD has deployed it" synced stock
  await 400 "stock-g1 sleeps, although its archiving fails" healthy stock Suspended
}
down() {
  echo "==> Taking the dummy tenant away..."
  if [[ -n "$(argo get applications.argoproj.io -l "$LABEL=$T" -o name)" ]]; then deploy without; fi
  [[ -z "$(kubectl get namespaces -l "$LABEL=$T" -o name)" ]] || "$CLEAN" tenant "$T" --yes >"$WORK/clean.log" 2>&1 || { tail -20 "$WORK/clean.log"; bad "clean-tenant.sh tenant $T"; }
  kubectl delete namespace "$GIT_NS" --ignore-not-found >/dev/null
  argo patch configmap argocd-tls-certs-cm --type json -p "[{\"op\": \"remove\", \"path\": \"/data/$GIT_HOST\"}]" >/dev/null 2>&1 || true
  is "nothing of it is left" "$(kubectl get namespaces,validatingadmissionpolicies -l "$LABEL=$T" -o name | paste -sd' ' -)" ""
}

case "$ACTION" in
  down) mkdir -p "$WORK/without" "$WORK/repos"; [[ -z "${TENANTS_DIR:-}" ]] || cp -R "$TENANTS_DIR"/. "$WORK/without"; down ;;
  run)
    "$DEPLOY" kind --check >"$WORK/check.log" 2>&1 || { cat "$WORK/check.log"; echo "Error: these variables aren't those that the cluster was deployed with. Nothing was changed." >&2; exit 1; }
    mkdir -p "$WORK/$T" "$WORK/repos"; git -C "$WORK/$T" init -q -b main; openssl rand -hex 20 | tr -d '\n' >"$WORK/repos/$T.token"
    unit orders; unit stock
    # No pod comes of it, because the quota has no room for its volume.
    printf 'apiVersion: postgresql.cnpg.io/v1\nkind: Cluster\nmetadata: {name: bare, labels: {app.kubernetes.io/name: bare}, annotations: {argocd.argoproj.io/sync-wave: "3"}}\nspec: {instances: 1, imageName: "%s/postgresql:18.4", storage: {size: 100Gi}}\n' "$REGISTRY" >"$(folder stock)/templates/bare.yaml"
    # A tenant may write anything into this file, also what the ApplicationSet calls its own values. The unit is deployed from where it is.
    printf 'path: {path: other, segments: [apps, other]}\nvalues: {repoURL: "https://example.test/other.git", revision: other, folder: other}\n' >>"$(folder stock)/Chart.yaml"
    git_server; push "The units"; document; deploy with
    password orders; password stock
    begin
    await 400 "stock-g1 runs" ready stock stock-g1
    shop stock; sql stock "CREATE TABLE stock (id int PRIMARY KEY, created timestamptz DEFAULT now()); CREATE TABLE writes (at timestamptz DEFAULT clock_timestamp()); INSERT INTO stock SELECT generate_series(1, 500)"
    await 300 "its first base backup" backed_up stock stock-g1
    archived stock stock-g1
    drill 1000; restore; switch; clean_up; checks_of_all
    rm "$(folder stock)/templates/bare.yaml"; push "Without the database that has no backup"
    if [[ -n "$KEEP" ]]; then
      archived orders orders-g2; archived stock stock-g1
      "$REPO_ROOT/scripts/bootstrap/local-vaults.sh" snapshot kind >/dev/null # the passwords, as after every secret that the operator writes
      echo "The tenant is still there. Make the cluster again, with the same local_mount/, and then: $0 rebuilt $WORK"
    else down; fi ;;
  rebuilt)
    git_server; push "On the new cluster"; deploy with
    password orders; password stock
    rebuilt
    [[ -z "${DATABASE_TEST_KEEP:-}" ]] || { echo; echo "$PASSED ok, $FAILED failed"; exit "$((FAILED > 0))"; }
    down ;;
esac
echo; echo "$PASSED ok, $FAILED failed"
((FAILED == 0))
