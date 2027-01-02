#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# ONLY the platform's own six databases, and ONLY on kind (docs/adr/0016). Not
# for the databases of tenants: those are backed up, restored and switched with
# pull requests in the tenant's repo (infrastructure/TENANTS.md).
# Why the six have a script: it decides before Argo CD is installed, and RustFS
# doesn't run yet. So it has to read the files on this host, and a rebuilt kind
# cluster gets its databases back without a person. On dev and prod the
# generation comes from the configuration repo (roadmap, D.6).
#
# CloudNativePG backups on kind: generations, restore-on-bootstrap, restore on
# command. Backups themselves are continuous and declarative (Barman Cloud
# plugin -> RustFS, each tier's db-cluster-values.yaml); this script only
# decides, per cluster LIFETIME, WHERE a cluster archives and WHAT it restores.
#
# Generations. Barman refuses to archive into a folder that already holds
# another cluster's WALs, so every cluster lifetime gets its own archive folder
# (plugin parameter serverName) "<cluster>-<UTC timestamp>" in its bucket
# cnpg-<cluster>. A restored cluster reads the previous generation and writes a
# new one. The choice is a Helm value of the database that only this cluster has.
# It is kept in the root Application (kind-applicationsets, Helm value
# databases.<cluster>), which puts it into the database's Application.
#
# Commands:
#   plan                  Print the Helm values for the bootstrap release: a
#                         generation for every database. What is running keeps its
#                         own. For a new one, if the RustFS data on this host
#                         (local_mount/rustfs-data) holds a COMPLETED base backup,
#                         `mode: recovery` from the newest generation. Run by
#                         scripts/bootstrap/deploy-argo-cd.sh before it installs
#                         Argo CD. CNPG_RESTORE=0 -> fresh databases.
#   restore <cluster|all> [--from <serverName>] [--target-time <RFC3339>] [--yes]
#                         Replace a running cluster with one recovered from
#                         its own archive (or --from another generation), up to
#                         the latest WAL or --target-time (PITR). DESTRUCTIVE:
#                         deletes the Cluster, its PVCs and wipes its local PVs.
#   backup <cluster|all>  Take an on-demand base backup now and wait until it
#                         and its end WAL are archived (safe to delete after).
#   status                Generation, mode, archiving and last backup per cluster.
#   latest <cluster>      Print the newest generation with a completed backup
#                         (from host storage), or nothing.
#
# kind only. dev/prod: same plugin, S3 + Pod Identity; restores are a reviewed
# change to the cluster values (recovery block), not this script.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUSTFS_DATA="${RUSTFS_DATA:-${LOCAL_MOUNT:-$REPO_ROOT/local_mount}/rustfs-data}"
ROOT_APP=kind-applicationsets
PLUGIN="barman-cloud.cloudnative-pg.io"
# shellcheck source=SCRIPTDIR/../lib/settings.sh
. "$REPO_ROOT/scripts/lib/settings.sh"
WIPE_IMAGE="${WIPE_IMAGE:-$(setting registry)/busybox:1.37.0}"

# app | namespace | cluster   (bucket = cnpg-<cluster>, Helm release = <cluster>)
DATABASES="
kind-keycloak-db|keycloak|keycloak-db
kind-kagent-db|kagent-system|kagent-db
kind-monitoring-grafana-db|monitoring|grafana-db
kind-polaris-db|polaris|polaris-db
kind-substrate-db|ate-system|substrate-db
kind-agentregistry-db|agentregistry|agentregistry-db
"

die() { echo "Error: $*" >&2; exit 1; }
log() { echo "==> $*"; }

db_field() {  # <key: app|cluster> <value> <field index 1..3>
  local col=1; [[ "$1" == cluster ]] && col=3
  awk -F'|' -v k="$2" -v c="$col" -v f="$3" 'NF==3 && $c==k {print $f}' <<<"$DATABASES"
}
all_clusters() { awk -F'|' 'NF==3 {print $3}' <<<"$DATABASES"; }

new_generation() { echo "$1-$(date -u +%Y%m%dT%H%M%SZ)"; }

# Newest generation (serverName) in bucket cnpg-<cluster> holding a COMPLETED
# base backup, read straight from the RustFS drive on this host: a single-drive
# RustFS keeps each object at <bucket>/<key>/xl.meta with small payloads
# (barman's backup.info) inline. Backup IDs are timestamps, so sort on them.
latest_generation() {
  local cluster="$1" dir="$RUSTFS_DATA/cnpg-$1" meta id server best="" best_id=""
  [[ -d "$dir" ]] || return 0
  [[ -r "$dir" ]] || { echo "WARN: $dir not readable; cannot detect backups for $cluster" >&2; return 0; }
  while IFS= read -r meta; do
    grep -qa 'status=DONE' "$meta" 2>/dev/null || continue
    id="$(basename "$(dirname "$(dirname "$meta")")")"
    server="$(basename "$(dirname "$(dirname "$(dirname "$(dirname "$meta")")")")")"
    if [[ -z "$best_id" || "$id" > "$best_id" ]]; then best_id="$id"; best="$server"; fi
  done < <(find "$dir" -mindepth 5 -maxdepth 5 -path '*/base/*/backup.info/xl.meta' 2>/dev/null)
  echo "$best"
}

get_json() {  # <namespace> <kind.group> <name> -> JSON, or nothing if it doesn't exist. No answer is an error:
  # "not there" would mean a new database.
  local crd
  crd="$(kubectl get crd "$2" --ignore-not-found -o name)" || die "the cluster doesn't answer."
  [[ -n "$crd" ]] || return 0
  kubectl -n "$1" get "$2" "$3" --ignore-not-found -o json || die "the cluster doesn't answer."
}

databases() {  # what the root Application has: {<cluster>: <values>}
  local root
  root="$(get_json argocd applications.argoproj.io "$ROOT_APP")" || exit 1
  [[ -n "$root" ]] || root='{}'
  jq -c '.spec.source.helm.valuesObject.databases // {}' <<<"$root"
}

current_generation() {  # <app> <ns> <cluster>
  local gen
  gen="$(kubectl -n argocd get application "$1" -o json 2>/dev/null \
    | yq -p json '.spec.sources[0].helm.valuesObject.cluster.plugins[0].parameters.serverName // ""')"
  [[ -n "$gen" ]] || gen="$(kubectl -n "$2" get cluster "$3" -o json 2>/dev/null \
    | yq -p json ".spec.plugins[] | select(.name == \"$PLUGIN\") | .parameters.serverName // \"$3\"")"
  echo "$gen"
}

generation_values() {  # <new generation> [recover-from] [target-time] -> JSON
  jq -cn --arg plugin "$PLUGIN" --arg gen "$1" --arg src "${2:-}" --arg when "${3:-}" '
    {cluster: {plugins: [{name: $plugin, parameters: {serverName: $gen}}]}}
    + if $src == "" then {} else {mode: "recovery", recovery: ({clusterName: $src} + if $when == "" then {} else {pitrTarget: {time: $when}} end)} end'
}

set_values() {  # <app> <cluster> <values> : into the root Application, and wait until the database's Application has them
  local app="$1" cluster="$2" values="$3" now _
  now="$(databases)" || exit 1
  kubectl -n argocd patch application "$ROOT_APP" --type json -p "$(jq -c --arg cluster "$cluster" --argjson values "$values" \
    '[{op: "add", path: "/spec/source/helm/valuesObject/databases", value: (. + {($cluster): $values})}]' <<<"$now")" >/dev/null
  for _ in $(seq 1 60); do
    kubectl -n argocd get application "$app" -o json | jq -e --argjson values "$values" \
      '.spec.sources[0].helm.valuesObject as $now | ($now * $values) == $now' >/dev/null && return 0
    sleep 5
  done
  die "$app doesn't get its new generation after 300 s. Is $ROOT_APP paused or failing? Nothing was deleted."
}

sync_app() {  # <app> : apply changed values now. RollingSync never re-syncs
  # an app that goes OutOfSync after its step (argoproj/argo-cd#30556), so the
  # rollout would stall on it. Waits for a running operation to finish first.
  local app="$1" phase _
  for _ in $(seq 1 60); do
    phase="$(kubectl -n argocd get application "$app" -o jsonpath='{.status.operationState.phase}' 2>/dev/null)"
    [[ "$phase" == Running ]] || break
    sleep 2
  done
  kubectl -n argocd patch application "$app" --type merge -p \
    '{"operation":{"initiatedBy":{"username":"cnpg-backups.sh"},"sync":{"prune":true,"syncOptions":["CreateNamespace=true","ServerSideApply=true"]}}}' >/dev/null
}

cmd_plan() {  # stdout: values, stderr: what was chosen
  local app ns cluster values src plan live running
  plan="$(databases)" || exit 1
  while read -r cluster; do
    app="$(db_field cluster "$cluster" 1)"; ns="$(db_field cluster "$cluster" 2)"
    if jq -e --arg cluster "$cluster" 'has($cluster)' <<<"$plan" >/dev/null; then
      echo "    $cluster: keeps its generation" >&2; continue
    fi
    # A platform from before docs/adr/0013 has them only in the database's Application.
    live="$(get_json argocd applications.argoproj.io "$app")" || exit 1
    running="$(get_json "$ns" clusters.postgresql.cnpg.io "$cluster")" || exit 1
    [[ -n "$live" ]] || live='{}'
    values="$(jq -c '.spec.sources[0].helm.valuesObject // empty | {cluster: {plugins: .cluster.plugins}, mode, recovery} | with_entries(select(.value))' <<<"$live")"
    if [[ -n "$values" ]]; then
      echo "    $cluster: keeps the generation of its Application" >&2
    elif [[ -n "$running" ]]; then
      # Never re-bootstrap a running cluster: only move its archive to a new, empty generation.
      values="$(generation_values "$(new_generation "$cluster")")"
      echo "    WARNING: $cluster runs without a generation: it gets a new one and is NOT restored. If it should have been: $0 restore $cluster" >&2
    else
      src=""; [[ "${CNPG_RESTORE:-1}" == 0 ]] || src="$(latest_generation "$cluster")"
      values="$(generation_values "$(new_generation "$cluster")" "$src")"
      if [[ -n "$src" ]]; then echo "    $cluster: RESTORE from $src" >&2; else echo "    $cluster: fresh database" >&2; fi
    fi
    plan="$(jq -c --arg cluster "$cluster" --argjson values "$values" '. + {($cluster): $values}' <<<"$plan")"
  done < <(all_clusters)
  jq '{applicationSets: {databases: .}}' <<<"$plan"
}

wipe_pv() {  # <pv> : empty a static local PV's host dir and make it Available
  local pv="$1" path node pod
  path="$(kubectl get pv "$pv" -o jsonpath='{.spec.local.path}')"
  node="$(kubectl get pv "$pv" -o jsonpath='{.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}')"
  if [[ -n "$path" && -n "$node" ]]; then
    pod="wipe-${pv:0:40}-$RANDOM"
    kubectl -n default apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: { name: $pod, namespace: default, labels: { app: cnpg-pv-wipe } }
spec:
  nodeName: $node
  restartPolicy: Never
  containers:
    - name: wipe
      image: $WIPE_IMAGE
      command: ["sh", "-c", "rm -rf /data/* /data/.[!.]* 2>/dev/null; ls -A /data | wc -l"]
      volumeMounts: [{ name: data, mountPath: /data }]
  volumes:
    - { name: data, hostPath: { path: $path, type: Directory } }
EOF
    kubectl -n default wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$pod" --timeout=120s >/dev/null \
      || echo "    WARN: wipe pod $pod did not succeed; check $node:$path"
    kubectl -n default delete pod "$pod" --wait=false >/dev/null 2>&1 || true
  fi
  kubectl patch pv "$pv" --type json -p '[{"op":"remove","path":"/spec/claimRef"}]' >/dev/null 2>&1 || true
}

cmd_restore() {
  local target="" from="" when="" yes=""
  while (($#)); do
    case "$1" in
      --from) from="$2"; shift 2 ;;
      --target-time) when="$2"; shift 2 ;;
      --yes|-y) yes=1; shift ;;
      *) target="$1"; shift ;;
    esac
  done
  [[ -n "$target" ]] || die "usage: $0 restore <cluster|all> [--from <serverName>] [--target-time <RFC3339>] [--yes]"
  local clusters=()
  if [[ "$target" == all ]]; then while read -r c; do clusters+=("$c"); done < <(all_clusters)
  else clusters=("$target"); fi
  [[ "$target" == all && -n "$from" ]] && die "--from needs a single cluster"

  local cluster app ns src gen
  for cluster in "${clusters[@]}"; do
    app="$(db_field cluster "$cluster" 1)"; ns="$(db_field cluster "$cluster" 2)"
    [[ -n "$app" ]] || die "unknown cluster '$cluster' (known: $(all_clusters | tr '\n' ' '))"
    kubectl -n argocd get application "$app" >/dev/null 2>&1 || { echo "    $app not deployed — skipped"; continue; }
    src="${from:-$(current_generation "$app" "$ns" "$cluster")}"
    [[ -n "$src" ]] || src="$(latest_generation "$cluster")"
    [[ -n "$src" ]] || die "$cluster: no archive generation found"
    gen="$(new_generation "$cluster")"
    echo "Restore $ns/$cluster from archive '$src'${when:+ to $when} into a NEW cluster (archive $gen)."
    echo "  This DELETES the running cluster, its PVCs and its local data."
    if [[ -z "$yes" ]]; then
      read -r -p "  Type the cluster name to continue: " answer
      [[ "$answer" == "$cluster" ]] || { echo "  aborted"; continue; }
    fi
    set_values "$app" "$cluster" "$(generation_values "$gen" "$src" "$when")"
    local pvs existed=""
    kubectl -n "$ns" get cluster "$cluster" >/dev/null 2>&1 && existed=1
    pvs="$(kubectl -n "$ns" get pvc -l "cnpg.io/cluster=$cluster" -o jsonpath='{range .items[*]}{.spec.volumeName}{"\n"}{end}' 2>/dev/null || true)"
    # Foreground cascade: the Cluster is gone only after its pods and PVCs
    # (owned by it) are, so Argo CD's re-created cluster never meets them. Its
    # new PVCs stay Pending until the wiped PVs below are released.
    if [[ -n "$existed" ]]; then
      log "deleting Cluster $ns/$cluster (pods + PVCs first)"
      kubectl -n "$ns" delete cluster "$cluster" --cascade=foreground --wait=true --timeout=300s >/dev/null 2>&1 \
        || echo "    WARN: Cluster deletion did not finish in 300s; continuing"
    fi
    for pv in $pvs; do
      [[ -n "$pv" ]] || continue
      log "resetting PV $pv"
      wipe_pv "$pv"
    done
    kubectl -n argocd annotate application "$app" argocd.argoproj.io/refresh=hard --overwrite >/dev/null
    # A cluster that existed was synced by its RollingSync step already, which
    # never re-syncs it; one not yet created is left to its step.
    [[ -n "$existed" ]] && sync_app "$app"
    log "$app: Argo CD re-creates $cluster in recovery mode; watch: kubectl -n $ns get cluster $cluster -w"
  done
}

cmd_backup() {
  local target="${1:-}" clusters=() cluster ns name failed=0
  [[ -n "$target" ]] || die "usage: $0 backup <cluster|all>"
  if [[ "$target" == all ]]; then while read -r c; do clusters+=("$c"); done < <(all_clusters)
  else clusters=("$target"); fi
  local names=()
  for cluster in "${clusters[@]}"; do
    ns="$(db_field cluster "$cluster" 2)"; [[ -n "$ns" ]] || die "unknown cluster '$cluster'"
    kubectl -n "$ns" get cluster "$cluster" >/dev/null 2>&1 || { echo "    $cluster not running — skipped"; continue; }
    name="$cluster-manual-$(date -u +%Y%m%d%H%M%S)"
    kubectl -n "$ns" create -f - <<EOF
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: $name
  namespace: $ns
spec:
  cluster: { name: $cluster }
  method: plugin
  pluginConfiguration: { name: $PLUGIN }
EOF
    names+=("$cluster|$ns|$name")
  done
  # A base backup is restorable only once its end WAL is archived too. Deleting
  # the cluster before that (0.8b2: keycloak-db, kagent-db, substrate-db) leaves
  # a backup that cannot be restored, so wait for both.
  local entry phase end_wal primary archived _
  for entry in ${names[@]+"${names[@]}"}; do
    IFS='|' read -r cluster ns name <<<"$entry"
    for _ in $(seq 1 120); do
      phase="$(kubectl -n "$ns" get backup "$name" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
      [[ "$phase" == completed || "$phase" == failed ]] && break
      sleep 5
    done
    if [[ "$phase" != completed ]]; then
      echo "    WARNING: $name: phase '${phase:-none}' — not a usable backup"; failed=1; continue
    fi
    end_wal="$(kubectl -n "$ns" get backup "$name" -o jsonpath='{.status.endWal}')"
    primary="$(kubectl -n "$ns" get cluster "$cluster" -o jsonpath='{.status.currentPrimary}')"
    for _ in $(seq 1 60); do
      archived="$(kubectl -n "$ns" exec "$primary" -c postgres -- \
        psql -Atc 'select last_archived_wal from pg_stat_archiver' 2>/dev/null | cut -c1-24 || true)"
      [[ -n "$archived" && ! "$archived" < "$end_wal" ]] && break
      sleep 5
    done
    if [[ -n "$archived" && ! "$archived" < "$end_wal" ]]; then
      echo "    $cluster: backup $name completed, end WAL $end_wal archived"
    else
      echo "    WARNING: $cluster: end WAL $end_wal not archived yet (last: ${archived:-?}); do not delete the cluster"
      failed=1
    fi
  done
  return "$failed"
}

cmd_status() {
  local cluster app ns
  printf '%-14s %-34s %-10s %-22s %-8s %s\n' CLUSTER GENERATION MODE PHASE ARCHIVE LAST-BACKUP
  while read -r cluster; do
    app="$(db_field cluster "$cluster" 1)"; ns="$(db_field cluster "$cluster" 2)"
    kubectl -n argocd get application "$app" >/dev/null 2>&1 || continue
    local json mode phase arch last
    json="$(kubectl -n "$ns" get cluster "$cluster" -o json 2>/dev/null || echo '{}')"
    mode="$(yq -p json '.spec.bootstrap | keys | .[0] // "-"' <<<"$json")"
    phase="$(yq -p json '.status.phase // "absent"' <<<"$json" | cut -c1-22)"
    arch="$(yq -p json '.status.conditions[] | select(.type == "ContinuousArchiving") | .status' <<<"$json")"
    last="$(kubectl -n "$ns" get backup -l "cnpg.io/cluster=$cluster" -o json 2>/dev/null \
      | yq -p json '.items[] | select(.status.phase == "completed") | .status.stoppedAt' | sort | tail -1)"
    last="${last:--}"
    printf '%-14s %-34s %-10s %-22s %-8s %s\n' "$cluster" "$(current_generation "$app" "$ns" "$cluster")" \
      "$mode" "$phase" "${arch:--}" "$last"
  done < <(all_clusters)
}

command -v kubectl >/dev/null 2>&1 || die "kubectl is required"
command -v yq >/dev/null 2>&1 || die "yq is required"
command -v jq >/dev/null 2>&1 || die "jq is required"
CMD="${1:-}"; shift || true
case "$CMD" in
  plan) cmd_plan ;;
  restore) cmd_restore "$@" ;;
  backup) cmd_backup "$@" ;;
  status) cmd_status ;;
  latest) [[ -n "${1:-}" ]] || die "usage: $0 latest <cluster>"; latest_generation "$1" ;;
  *) sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
