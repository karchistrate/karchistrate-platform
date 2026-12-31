#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Delete what is left of a tenant, after it was taken out of Git (docs/adr/0014).
#
# Taking a folder, a namespace or a tenant out of Git deletes nothing: everything stays on the cluster, with its data.
# This is the second step, on purpose. It shows what it will delete, and asks. THERE IS NO WAY BACK: back up first.
#
# Usage:
#   scripts/bootstrap/clean-tenant.sh unit <tenant> <unit>
#       An Application of the tenant with everything that it made, also topics and clients in namespaces of products.
#       First take its folder out of the tenant's repo, or it comes back.
#   scripts/bootstrap/clean-tenant.sh namespace <namespace>
#       A namespace of a tenant with everything in it. First clean its units, take it out of the tenant's document, and
#       run deploy-argo-cd.sh.
#   scripts/bootstrap/clean-tenant.sh tenant <tenant>
#       All of the tenant: its units, namespaces, rights and project, and its account last, because Argo CD deletes with
#       it. First take its document out of the configuration repo, and run deploy-argo-cd.sh.
#
# To stop a tenant at once, without deleting its data, take away its document and run deploy-argo-cd.sh. Then:
#   kubectl delete namespace tenant-<tenant>
#
# Uses KUBECONFIG and its current context, which it shows. --yes: don't ask (scripts/staging/tenancy-test.sh).
# Not deleted, because the platform doesn't make them yet (step 1.4b): buckets, roles in OpenSearch.
# Needs kubectl, jq, yq and git.
# ---------------------------------------------------------------------------
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/../lib/tenants.sh
source "$SCRIPT_DIR/../lib/tenants.sh"
TIMEOUT="${CLEAN_TIMEOUT:-600}"
FINALIZER=resources-finalizer.argocd.argoproj.io

usage() { sed -n '/^# Usage:/,/^# To stop/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
die() { echo "Error: $*" >&2; exit 1; }
YES=""; ARGS=()
for arg in "$@"; do case "$arg" in --yes) YES=1 ;; -*) usage ;; *) ARGS+=("$arg") ;; esac; done
set -- ${ARGS[@]+"${ARGS[@]}"}
argo() { kubectl -n argocd "$@"; }

# Substrate keeps the state of a session until somebody deletes it, also when its agent is gone.
sessions() { ! grep -q "^ *Agent " <<<"$1" || echo "Note: first delete the kagent sessions of its agents, or their state is left over: platforms/kagent/README.md, \"Teardown\""; }
confirm() { # <what has to be typed>
  local answer
  [[ -z "$YES" ]] || return 0
  echo
  echo "Cluster: $(kubectl config current-context) ($(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}'))"
  read -r -p "This can't be undone. Is there a backup of what you need? To delete it, type $1: " answer </dev/tty || die "nothing was deleted."
  [[ "$answer" == "$1" ]] || die "nothing was deleted."
}
# The tenants that the root Application has: what deploy-argo-cd.sh was last run with.
documents() {
  argo get applications.argoproj.io -o json | jq -c '[.items[] | select(.metadata.name | endswith("-applicationsets"))
    | .spec.source.helm.valuesObject.tenants // [] | .[]]'
}
application() { argo get applications.argoproj.io "$1" --ignore-not-found -o json; }
# What an Application made, one line each.
made() {
  jq -r '.status.resources // [] | sort_by(.kind, .namespace, .name)[] | "      \(.kind) \(.name)\(if .namespace then " in \(.namespace)" else "" end)"'
}
# <Application>: is its folder still in the tenant's repo? "yes", "no", or nothing if the repo can't be read from here.
in_repo() {
  application "$1" | jq -r '[.metadata.labels["'"$TENANT_LABEL"'"], .spec.source.repoURL, .spec.source.targetRevision, .spec.source.path] | @tsv' | {
    IFS=$'\t' read -r tenant url revision path
    dir="$(mktemp -d)"
    if git init -q --bare "$dir/repo" && tenant_git "$tenant" "$url" -C "$dir/repo" fetch -q --depth 1 --filter=blob:none "$url" "$revision" 2>/dev/null; then
      if [[ -n "$(git -C "$dir/repo" ls-tree FETCH_HEAD -- "$path" 2>/dev/null)" ]]; then echo yes; else echo no; fi
    fi
    rm -rf "$dir"
  }
}
# <Application>...: delete them with all that they made, and wait.
delete_with_objects() {
  local app deadline=$((SECONDS + TIMEOUT))
  for app in "$@"; do
    argo patch applications.argoproj.io "$app" --type merge -p "{\"metadata\": {\"finalizers\": [\"$FINALIZER\"]}, \"operation\": null}" >/dev/null
    argo delete applications.argoproj.io "$app" --wait=false >/dev/null
  done
  for app in "$@"; do
    until [[ -z "$(argo get applications.argoproj.io "$app" --ignore-not-found -o json | jq -r 'select(.metadata.deletionTimestamp) | .metadata.name')" ]]; do
      if ((SECONDS >= deadline)); then
        application "$app" | jq -r '.status.conditions[]? | "  \(.type): \(.message)"' >&2
        die "$app isn't deleted yet. Its objects may still be there: kubectl -n argocd get application $app. Then run this again."
      fi
      sleep 2
    done
  done
}
# <namespace>: what is in it, with the data by name.
contents() {
  local kinds
  kinds="$(kubectl api-resources --namespaced --verbs=list -o name | grep -vE '^(events|endpoints|endpointslices|leases|pods|replicasets|controllerrevisions|localsubjectaccessreviews|.*\.metrics\.k8s\.io$)' \
    | grep -vE '^(events|endpointslices|leases|replicasets|controllerrevisions|podmetrics|pods)\.' | paste -sd, -)"
  kubectl -n "$1" get "$kinds" --ignore-not-found -o json 2>/dev/null | jq -r '
    [.items[] | select(.metadata.ownerReferences == null) | select(.metadata.name | IN("kube-root-ca.crt", "default") | not)]
    | group_by(.kind)[] | "      \(.[0].kind): \(map(.metadata.name) | join(", "))"'
}
delete_namespaces() { [[ $# -eq 0 ]] || kubectl delete namespace "$@" --timeout="${TIMEOUT}s"; }
# <tenant>: its Applications, without the platform's two.
units() { argo get applications.argoproj.io -l "$TENANT_LABEL=$1" -o json | jq -r --arg base "tenant-$1-" '.items[].metadata.name | select(startswith($base) | not)'; }

case "${1:-}:$#" in
  unit:3)
    tenant="$2" app="$2-$3"
    there="$(application "$app")"
    [[ -n "$there" && "$(jq -r --arg key "$TENANT_LABEL" '.metadata.labels[$key]' <<<"$there")" == "$tenant" ]] \
      || die "the tenant $tenant has no unit $3. It has: $(units "$tenant" | sed "s/^$tenant-//" | paste -sd' ' -)"
    kubectl get namespace "tenant-$tenant" >/dev/null 2>&1 || die "the account of $tenant is gone, and Argo CD can't delete without it. Put the document back first, and run deploy-argo-cd.sh."
    case "$(in_repo "$app")" in
      yes) die "$(jq -r '.spec.source | "\(.path) is still in \(.repoURL)"' <<<"$there"), so the unit would come back. Take it out first." ;;
      "") echo "Note: the repo can't be read from here. If the unit's folder is still in it, the unit comes back." ;;
    esac
    echo "This deletes the Application $app, and all that it made:"
    objects="$(made <<<"$there")"; echo "$objects"; sessions "$objects"
    confirm "$app"
    delete_with_objects "$app"
    echo "Done. Its namespace is still there, with what the unit didn't make itself."
    ;;
  namespace:2)
    namespace="$2"
    tenant="$(kubectl get namespace "$namespace" -o json | jq -r --arg key "$TENANT_LABEL" '.metadata.labels[$key] // ""')"
    [[ -n "$tenant" ]] || die "$namespace isn't a namespace of a tenant."
    [[ "$namespace" != "tenant-$tenant" ]] || die "$namespace has the account of $tenant, which goes last: $0 tenant $tenant"
    if documents | jq -e --arg namespace "$namespace" 'any(.[].spec.grants.namespaces.names[]; .name == $namespace)' >/dev/null; then
      die "$namespace is still in the document of $tenant, so it would come back. Take it out, and run deploy-argo-cd.sh first."
    fi
    apps="$(argo get applications.argoproj.io -l "$TENANT_LABEL=$tenant" -o json | jq -r --arg namespace "$namespace" '[.items[] | select(.spec.destination.namespace == $namespace) | .metadata.name] | join(" ")')"
    [[ -z "$apps" ]] || die "$apps deploys into $namespace. Clean the unit first: $0 unit $tenant ${apps#"$tenant"-}"
    echo "This deletes the namespace $namespace of $tenant, with its data. In it:"
    contents "$namespace"
    confirm "$namespace"
    delete_namespaces "$namespace"
    echo "Done."
    ;;
  tenant:2)
    tenant="$2"
    if documents | jq -e --arg tenant "$tenant" 'any(.[]; .metadata.name == $tenant)' >/dev/null; then
      die "$tenant still has a document, so the platform would make it again. Take it out of the configuration repo, and run deploy-argo-cd.sh first."
    fi
    namespaces=()
    while read -r name; do [[ -z "$name" ]] || namespaces+=("$name"); done < <(kubectl get namespaces -l "$TENANT_LABEL=$tenant" -o json \
      | jq -r --arg account "tenant-$tenant" '.items[].metadata.name | select(. != $account)')
    apps=()
    while read -r name; do [[ -z "$name" ]] || apps+=("$name"); done < <(units "$tenant")
    if [[ ${#apps[@]} -gt 0 ]]; then
      kubectl get namespace "tenant-$tenant" >/dev/null 2>&1 \
        || die "the account of $tenant is gone, but it still has units, and Argo CD can't delete without it. Put the document back, run deploy-argo-cd.sh, and take it away again."
    elif [[ ${#namespaces[@]} -eq 0 ]] && ! kubectl get namespace "tenant-$tenant" >/dev/null 2>&1; then
      die "there is nothing of a tenant $tenant."
    fi
    echo "This deletes the tenant $tenant, with its data:"
    for name in ${apps[@]+"${apps[@]}"}; do
      echo "  the unit $name, and all that it made:"; objects="$(application "$name" | made)"; echo "$objects"; sessions "$objects"
    done
    for name in ${namespaces[@]+"${namespaces[@]}"}; do echo "  the namespace $name:"; contents "$name"; done
    echo "  and its ApplicationSet, project, rights, repository credentials, and last its account (tenant-$tenant)"
    confirm "$tenant"
    # What would make the rest again goes first, and leaves its objects: Applications without a finalizer.
    argo delete applications.argoproj.io "tenant-$tenant-delivery" "tenant-$tenant-base" --ignore-not-found
    argo delete applicationsets.argoproj.io "tenant-$tenant" --ignore-not-found --cascade=orphan
    [[ ${#apps[@]} -eq 0 ]] || delete_with_objects "${apps[@]}"
    delete_namespaces ${namespaces[@]+"${namespaces[@]}"}
    kubectl get roles,rolebindings -A -l "$TENANT_LABEL=$tenant" -o json \
      | jq -r --arg account "tenant-$tenant" '.items[] | select(.metadata.namespace != $account) | "\(.metadata.namespace) \(.kind) \(.metadata.name)"' \
      | while read -r namespace kind name; do kubectl -n "$namespace" delete "$kind" "$name" </dev/null; done
    argo delete appprojects.argoproj.io "tenant-$tenant" --ignore-not-found
    argo delete secrets -l "$TENANT_LABEL=$tenant,argocd.argoproj.io/secret-type=repository" --ignore-not-found
    kubectl delete namespace "tenant-$tenant" --ignore-not-found --timeout="${TIMEOUT}s"
    echo "Done."
    ;;
  *) usage ;;
esac
