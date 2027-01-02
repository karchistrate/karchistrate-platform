#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Delete what is left of a tenant, after it was taken out of Git (docs/adr/0014).
#
# Taking a folder, a namespace or a tenant out of Git deletes nothing: everything stays on the cluster, with its data.
# This is the second step, on purpose. It shows what it will delete, and asks. THERE IS NO WAY BACK: back up first.
#
# Usage:
#   scripts/bootstrap/clean-tenant.sh confirm <namespace> <kind>/<name>
#       One database, its backup schedule, its volume or the ObjectStore of its backups (cluster/ledger-db). Without this,
#       the platform refuses to delete it, also for an administrator. First take its file out of the tenant's repo.
#   scripts/bootstrap/clean-tenant.sh backups <namespace> <ObjectStore>/<database>
#       The backups of an old generation of a database, which nobody deletes otherwise: its folder in the bucket (orders/orders-g1). Only
#       when the database itself is gone, and when the next generation has backups for the whole retention time (docs/adr/0016). On kind.
#   scripts/bootstrap/clean-tenant.sh unit <tenant> <unit>
#       An Application of the tenant with everything that it made, also topics and clients in namespaces of products.
#       First take its folder out of the tenant's repo, or it comes back.
#   scripts/bootstrap/clean-tenant.sh namespace <namespace>
#       A namespace of a tenant with everything in it, and the policies of an approval gate. First clean its units, take it
#       out of the tenant's document, and run deploy-argo-cd.sh.
#   scripts/bootstrap/clean-tenant.sh tenant <tenant>
#       All of the tenant: its units, namespaces, data, rights, project, account and policies. The account goes after the
#       units, because Argo CD deletes with it. First take its document out of the configuration repo, and run
#       deploy-argo-cd.sh.
#       Its data, also what was taken out of its document before: buckets on kind, catalogs in Polaris, databases and SQL
#       users in ClickHouse, indices in OpenSearch, and its organization in Grafana with the dashboards (docs/adr/0017).
#       On kind also the vault of its secrets, and what local-vaults.sh has saved of it on this machine (docs/adr/0018).
#
# To stop a tenant at once, without deleting its data, take away its document and run deploy-argo-cd.sh. Then:
#   kubectl delete namespace tenant-<tenant>
#
# Without this script, for example while Argo CD doesn't work, an administrator confirms a deletion like this:
#   kubectl -n <namespace> annotate <kind>/<name> platform.karchistrate.dev/confirm-delete=<name>
#   kubectl -n <namespace> delete <kind>/<name>
# In an emergency, the group karchistrate:break-glass needs no confirmation:
#   kubectl --as="$USER" --as-group=karchistrate:break-glass --as-group=system:masters -n <namespace> delete <kind>/<name>
#
# Uses KUBECONFIG and its current context, which it shows. --yes: don't ask (scripts/staging/tenancy-test.sh).
# Not deleted: on EKS, the files of its catalogs in S3, and its secrets in AWS Secrets Manager. It says where they are.
# Needs kubectl, jq, yq and git.
# ---------------------------------------------------------------------------
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/../lib/tenants.sh
source "$SCRIPT_DIR/../lib/tenants.sh"
TIMEOUT="${CLEAN_TIMEOUT:-600}"
FINALIZER=resources-finalizer.argocd.argoproj.io
CONFIRM=platform.karchistrate.dev/confirm-delete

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
# An object of kubectl as JSON: does the policy "databases" protect it? (charts/platform-tenant/templates/_policies-tenant.tpl)
protected() {
  jq -e '(.apiVersion | split("/")[0]) as $group | [$group, .kind] | . == ["postgresql.cnpg.io", "Cluster"] or . == ["postgresql.cnpg.io", "ScheduledBackup"]
    or . == ["postgresql.cnpg.io", "Backup"] or . == ["barmancloud.cnpg.io", "ObjectStore"]' >/dev/null <<<"$1" \
    || jq -e '.kind == "PersistentVolumeClaim" and .metadata.labels["cnpg.io/cluster"]' >/dev/null <<<"$1"
}
# <Application>: "<namespace> <kind>.<group> <name>" of each object that it made and that is still there. What it only names, but
# what belongs to another one, isn't in the list: Argo CD writes the owner on each object.
own_objects() {
  local namespace resource name
  application "$1" | jq -r '.status.resources // [] | .[] | select(.namespace) | "\(.namespace) \(.kind)\(if .group then ".\(.version).\(.group)" else "" end) \(.name)"' \
    | while read -r namespace resource name; do
      # Also a kind that this cluster doesn't have, or something without a namespace, can be in the list: nothing came of it.
      { kubectl -n "$namespace" get "$resource" "$name" --ignore-not-found -o json </dev/null 2>/dev/null || true; } \
        | jq -r --arg app "$1:" --arg resource "$resource" 'select(.metadata.annotations["argocd.argoproj.io/tracking-id"] // "" | startswith($app))
          | "\(.metadata.namespace) \($resource) \(.metadata.name)"'
    done
}
# <namespace>: may the tenant's account still delete what its units made here? In a namespace that all tenants share, it may only
# delete what its grants still have, and in one that was taken out of the document nothing.
account_deletes() {
  [[ -n "$(kubectl get namespace "$1" -o json </dev/null | jq -r --arg key "$TENANT_LABEL" '.metadata.labels[$key] // ""')" \
    && -n "$(kubectl -n "$1" get role tenant-deployer --ignore-not-found -o name </dev/null)" ]]
}
# <Application>...: delete them with all that they made, and wait. Somebody has confirmed it before.
delete_with_objects() {
  local app namespace resource name objects all="" deadline=$((SECONDS + TIMEOUT))
  for app in "$@"; do
    objects="$(own_objects "$app")"; all+="$objects"$'\n'
    # Argo CD deletes as the tenant's account, which may not delete a database without this.
    while read -r namespace resource name; do
      if [[ -n "$name" ]] && protected "$(kubectl -n "$namespace" get "$resource" "$name" -o json </dev/null)"; then
        kubectl -n "$namespace" annotate --overwrite "$resource" "$name" "$CONFIRM=$name" </dev/null >/dev/null
      fi
    done <<<"$objects"
    argo patch applications.argoproj.io "$app" --type merge -p "{\"metadata\": {\"finalizers\": [\"$FINALIZER\"]}, \"operation\": null}" >/dev/null
    argo delete applications.argoproj.io "$app" --wait=false >/dev/null
    # Argo CD deletes with the tenant's account. Where that may not, this does it, or Argo CD would wait forever.
    while read -r namespace resource name; do
      if [[ -n "$name" ]] && ! account_deletes "$namespace"; then
        kubectl -n "$namespace" delete "$resource" "$name" --ignore-not-found --wait=false </dev/null >/dev/null
      fi
    done <<<"$objects"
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
  # Argo CD leaves what has Delete=false, as the databases and topics of the golden-path charts do. Here a person has confirmed it.
  while read -r namespace resource name; do
    [[ -n "$name" ]] || continue
    if kubectl -n "$namespace" get "$resource" "$name" --ignore-not-found -o json </dev/null \
      | jq -e '.metadata.annotations["argocd.argoproj.io/sync-options"] // "" | contains("Delete=false")' >/dev/null; then
      kubectl -n "$namespace" delete "$resource" "$name" --ignore-not-found --timeout="${TIMEOUT}s" </dev/null
    fi
  done <<<"$all"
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

# <tenant>: its policies and their bindings.
policies() { kubectl get validatingadmissionpolicybindings,validatingadmissionpolicies -l "$TENANT_LABEL=$1" -o name; }
# <namespace>: those of its approval gate. They stay until the namespace is gone: without them, what still runs in it could
# make a request that says it is approved already.
gate_policies() { kubectl get validatingadmissionpolicybindings,validatingadmissionpolicies -l "platform.karchistrate.dev/gate=$1" -o name; }
# <tenant>: what its grant `keycloak` made besides the clients: "<role|group> <name>" in the realm (charts/platform-tenant/templates/_keycloak.tpl).
# A role that was taken out of the document before isn't in the list: delete it in Keycloak's console.
realm_content() {
  kubectl -n keycloak get configmap "tenant-$1-realm" --ignore-not-found -o json 2>/dev/null | jq -r '.data["realm.json"] // "{}" | fromjson
    | (.groups // [] | .[] | "group \(.name)"), (.roles // [] | .[] | "role \(.name)")'
}
# What the realm has to keep: "<role|group> <name>" of the platform and of the other tenants.
realm_content_of_others() {
  kubectl -n keycloak get keycloakrealmimports.k8s.keycloak.org -o json | jq -r '.items[].spec.realm | (.groups // [] | .[] | "group \(.name)"), (.roles.realm // [] | .[] | "role \(.name)")' || return 1
  kubectl -n keycloak get configmaps -l platform.karchistrate.dev/realm-content=true -o json | jq -r --arg own "tenant-$1-realm" '.items[] | select(.metadata.name != $own)
    | .data["realm.json"] // "{}" | fromjson | (.groups // [] | .[] | "group \(.name)"), (.roles // [] | .[] | "role \(.name)")'
}
# <tenant> <more of it, which the ConfigMap doesn't have>: delete them. First the ConfigMap, or keycloak-realm-reconciler would
# make them again. What can't be deleted is named, and stops nothing else: once the ConfigMap is gone, nothing knows the names
# any more.
delete_realm_content() {
  local content others pod kind name id left="" config=/tmp/kcadm-clean-tenant.config
  content="$({ realm_content "$1"; echo "$2"; } | awk 'NF && !seen[$0]++')"
  kubectl -n keycloak delete externalsecrets.external-secrets.io,passwords.generators.external-secrets.io -l "$TENANT_LABEL=$1" --ignore-not-found 2>/dev/null || true
  # What lets the gateway read Keycloak's keys for the tenant's routes. A tenant without a grant for Keycloak has it, too.
  kubectl -n keycloak delete referencegrants.gateway.networking.k8s.io -l "$TENANT_LABEL=$1" --ignore-not-found 2>/dev/null || true
  [[ -n "$content" ]] || return 0
  others="$(realm_content_of_others "$1")" || die "can't read which roles and groups of the realm belong to others. Nothing was deleted in Keycloak; run this again."
  kubectl -n keycloak delete configmaps -l "$TENANT_LABEL=$1" --ignore-not-found || die "the ConfigMap tenant-$1-realm in keycloak can't be deleted. Nothing was deleted in Keycloak; run this again."
  pod="$(kubectl -n keycloak get pods -l app.kubernetes.io/name=keycloak -o json | jq -r '[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))][0].metadata.name // ""')"
  kcadm() { kubectl -n keycloak exec -i "$pod" -- /opt/keycloak/bin/kcadm.sh "$@" --config "$config"; }
  # A pass that began before can still add one, so wait for it to end. The password goes through stdin.
  sleep 5
  if [[ -z "$pod" ]] || ! kubectl -n keycloak get secret keycloak-bootstrap-admin -o json | jq -rj '.data.password | @base64d' | kubectl -n keycloak exec -i "$pod" -- sh -c \
    'KC_CLI_PASSWORD="$(cat)" /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master --user admin --config "$0"' "$config" >/dev/null 2>&1; then
    pod=""
  fi
  while read -r kind name; do
    if grep -qxF "$kind $name" <<<"$others"; then
      echo "realm platform: $kind $name stays, because it isn't only this tenant's"
    elif [[ -z "$pod" ]]; then
      left+="${left:+, }$kind $name"
    else
      # An answer without the name is "not there"; no answer is a failure.
      if ! id="$(kcadm get "${kind}s" -r platform -q "search=$name" </dev/null 2>/dev/null | jq -r --arg name "$name" '.[] | select(.name == $name) | .id')"; then
        left+="${left:+, }$kind $name"
      elif [[ -z "$id" ]]; then
        echo "realm platform: $kind $name isn't there"
      elif kcadm delete "$([[ "$kind" == group ]] && echo "groups/$id" || echo "roles-by-id/$id")" -r platform </dev/null >/dev/null 2>&1; then
        echo "realm platform: $kind $name deleted"
      else
        left+="${left:+, }$kind $name"
      fi
    fi
  done <<<"$content"
  [[ -z "$left" ]] || echo "Note: Keycloak didn't delete these. Delete them in the realm platform yourself, because this script won't find them again: $left" >&2
  [[ -z "$pod" ]] || kubectl -n keycloak exec "$pod" -- rm -f "$config" </dev/null >/dev/null 2>&1 || true
}
# <tenant>: the jobs of its data grants, one line of JSON each (charts/platform-tenant/templates/_data.tpl).
data_jobs() { kubectl get jobs -A -l "$TENANT_LABEL=$1,platform.karchistrate.dev/grant" -o json | jq -c '.items[]'; }
# <list|delete|...> <job> [<FOLDER>]: the same job once more, for this. Prints what it found or did.
data_job() {
  local action="$1" job="$2" folder="${3:-}" name namespace state="" said deadline=$((SECONDS + 300))
  name="$(jq -r .metadata.name <<<"$job")-$action" namespace="$(jq -r .metadata.namespace <<<"$job")"
  kubectl -n "$namespace" delete job "$name" --ignore-not-found >/dev/null || return 1
  # Without the label of the grant: it isn't one of those jobs itself. And without passwords, which may be gone already.
  jq --arg name "$name" --arg action "$action" --arg folder "$folder" --arg key "$TENANT_LABEL" '{apiVersion, kind,
      metadata: {name: $name, namespace: .metadata.namespace, labels: {($key): .metadata.labels[$key]}},
      spec: {backoffLimit: 2, ttlSecondsAfterFinished: 600, template: (.spec.template
        | .metadata = {labels: (.metadata.labels | with_entries(select(.key | test("controller-uid|job-name") | not)))}
        | .spec.volumes |= map(if .name | IN("passwords", "lake", "user") then {name, emptyDir: {}} else . end)
        | .spec.containers[0].env += [{name: "ACTION", value: $action}] + if $folder == "" then [] else [{name: "FOLDER", value: $folder}] end)}}' <<<"$job" \
    | kubectl create -f - >/dev/null || return 1
  until [[ -n "$state" ]]; do
    sleep 1
    state="$(kubectl -n "$namespace" get job "$name" -o json </dev/null | jq -r '.status.conditions // [] | .[] | select(.status == "True" and (.type == "Complete" or .type == "Failed")) | .type')"
    ((SECONDS < deadline)) || state="${state:-Late}"
  done
  said="$(kubectl -n "$namespace" logs "job/$name" </dev/null 2>/dev/null | grep -vE '^(waiting for |done$)' || true)"
  [[ -z "$said" ]] || echo "$said"
  kubectl -n "$namespace" delete job "$name" --ignore-not-found --wait=false </dev/null >/dev/null
  [[ "$state" == Complete ]]
}
# curl in a pod of OpenSearch, as its administrator. The password goes through stdin.
opensearch() {
  kubectl -n opensearch get secret opensearch-admin-credentials -o json | jq -rj '.data | "user = \"\(.username | @base64d):\(.password | @base64d)\""' \
    | kubectl -n opensearch exec -i "$(kubectl -n opensearch get pods -l opensearch.org/opensearch-cluster=opensearch -o json | jq -r '[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))][0].metadata.name')" \
      -c opensearch -- curl -sfk -K - "$@"
}
# <tenant>: its indices, "<name> <number of documents>". Each index pattern of a tenant begins with one of its prefixes.
indices() {
  local prefixes
  kubectl -n opensearch get secret opensearch-admin-credentials >/dev/null 2>&1 || return 0
  # From its namespace, which a run that failed has left. Or from its Application, if somebody deleted the namespace.
  prefixes="$(kubectl get namespace "tenant-$1" --ignore-not-found -o json | jq -r '.metadata.annotations["platform.karchistrate.dev/prefixes"] // ""')"
  [[ -n "$prefixes" ]] || prefixes="$(application "tenant-$1-delivery" | jq -r '.spec.source.helm.valuesObject.tenant.spec.grants.namespaces.prefixes // [] | join(",")')"
  [[ -n "$prefixes" ]] || return 1
  opensearch "https://localhost:9200/_cat/indices/${prefixes//,/*,}*?h=index,docs.count&expand_wildcards=all"
}
# <tenant> <folder>: what it has in the products, into a file of each. At the same time, because each is a pod.
data_list() {
  local job
  while read -r job; do
    [[ -n "$job" ]] || continue
    { data_job list "$job" </dev/null || echo "$(jq -r .metadata.name <<<"$job") can't say what there is. It is tried again when it is deleted"; } >"$2/$(jq -r .metadata.name <<<"$job")" &
  done <<<"$(data_jobs "$1")"
  { indices "$1" || echo "OpenSearch can't say which indices there are"; } | awk 'NF == 2 {print "the index " $1 " in OpenSearch, with " $2 " documents"; next} {print}' >"$2/opensearch" &
  wait
}
# <tenant> <its indices> <its jobs>: delete it all, and then what the grants made in the namespaces of the products.
delete_data() {
  local name job index failed="" namespace
  for name in grafana clickhouse polaris buckets; do
    job="$(jq -c --arg name "$name" 'select(.metadata.labels["platform.karchistrate.dev/grant"] == $name)' <<<"$3")"
    [[ -z "$job" ]] || data_job delete "$job" </dev/null || failed+=" $name"
  done
  while read -r index _; do
    [[ -n "$index" ]] || continue
    if opensearch -X DELETE "https://localhost:9200/$index" </dev/null >/dev/null; then echo "deleted the index $index"; else failed+=" $index"; fi
  done <<<"$2"
  [[ -z "$failed" ]] || die "this couldn't be deleted:$failed. The rest of the tenant is still there. Run this again."
  for namespace in clickhouse monitoring polaris rustfs; do
    kubectl get namespace "$namespace" >/dev/null 2>&1 || continue
    kubectl -n "$namespace" delete jobs,externalsecrets.external-secrets.io,secretstores.external-secrets.io,passwords.generators.external-secrets.io,configmaps,serviceaccounts \
      -l "$TENANT_LABEL=$1" --ignore-not-found | grep -v "^No resources found" || true
  done
}
# <tenant>: what local-vaults.sh has saved of its vault. Otherwise a later tenant with this name would get the old secrets.
forget_vault() {
  local file dir="${LOCAL_VAULTS_DIR:-$SCRIPT_DIR/../../local_mount/local-vaults}"
  for file in "$dir/tenant-$1-vault".*.yaml; do
    [[ ! -e "$file" ]] || { rm -f "$file"; echo "deleted the saved ${file##*/} on this machine"; }
  done
}
delete_each() { while read -r name; do kubectl delete "$name" --ignore-not-found </dev/null; done; }

case "${1:-}:$#" in
  confirm:3)
    namespace="$2" name="${3#*/}" kind="${3%%/*}"
    [[ "$3" == */* ]] || usage
    # `cluster` can be something else, too: the full names of what is protected.
    case "$(tr '[:upper:]' '[:lower:]' <<<"$kind")" in
      cluster | clusters | cluster.*) kind=clusters.postgresql.cnpg.io ;;
      scheduledbackup | scheduledbackups | scheduledbackup.*) kind=scheduledbackups.postgresql.cnpg.io ;;
      backup | backups | backup.*) kind=backups.postgresql.cnpg.io ;;
      objectstore | objectstores | objectstore.*) kind=objectstores.barmancloud.cnpg.io ;;
      persistentvolumeclaim | persistentvolumeclaims | pvc) kind=persistentvolumeclaims ;;
      *) die "$kind needs no confirmation: only cluster, scheduledbackup, backup, objectstore, and persistentvolumeclaim of a database." ;;
    esac
    tenant="$(kubectl get namespace "$namespace" -o json | jq -r --arg key "$TENANT_LABEL" '.metadata.labels[$key] // ""')"
    [[ -n "$tenant" ]] || die "$namespace isn't a namespace of a tenant, so nothing in it needs a confirmation."
    object="$(kubectl -n "$namespace" get "$kind" "$name" -o json)"
    protected "$object" || die "$3 doesn't belong to a database, so it needs no confirmation."
    app="$(jq -r '.metadata.annotations["argocd.argoproj.io/tracking-id"] // "" | split(":")[0]' <<<"$object")"
    if [[ -n "$app" && -n "$(application "$app")" ]]; then
      argo annotate --overwrite applications.argoproj.io "$app" argocd.argoproj.io/refresh=normal >/dev/null
      for _ in $(seq 1 30); do
        [[ -n "$(application "$app" | jq -r '.metadata.annotations["argocd.argoproj.io/refresh"] // ""')" ]] || break
        sleep 1
      done
      application "$app" | jq -e --arg kind "$(jq -r .kind <<<"$object")" --arg name "$name" --arg namespace "$namespace" \
        'any(.status.resources[]?; .kind == $kind and .name == $name and .namespace == $namespace and .requiresPruning)' >/dev/null \
        || die "$3 is still in the repo of $tenant (Application $app), so it would come back, empty. Take its file out first."
    fi
    echo "This deletes $3 in $namespace, of the tenant $tenant:"
    jq -r '"      since \(.metadata.creationTimestamp)", (.status.phase // empty | "      \(.)"),
      (.spec.storage.size // empty | "      storage: \(.)"), (.spec.configuration.destinationPath // empty | "      backups in \(.), which stay there")' <<<"$object"
    [[ "$kind" != clusters.* ]] || echo "      with its volumes: $(kubectl -n "$namespace" get persistentvolumeclaims -l "cnpg.io/cluster=$name" -o json | jq -r '[.items[].metadata.name] | join(", ")')"
    confirm "$name"
    kubectl -n "$namespace" annotate --overwrite "$kind" "$name" "$CONFIRM=$name" >/dev/null
    kubectl -n "$namespace" delete "$kind" "$name" --ignore-not-found --timeout="${TIMEOUT}s"
    echo "Done."
    ;;
  backups:3)
    namespace="$2" store="${3%%/*}" old="${3#*/}"
    [[ "$3" == */* && -n "$store" && "$old" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || usage
    tenant="$(kubectl get namespace "$namespace" -o json | jq -r --arg key "$TENANT_LABEL" '.metadata.labels[$key] // ""')"
    [[ -n "$tenant" ]] || die "$namespace isn't a namespace of a tenant."
    object="$(kubectl -n "$namespace" get objectstores.barmancloud.cnpg.io "$store" -o json)"
    databases="$(kubectl -n "$namespace" get clusters.postgresql.cnpg.io -o json)"
    ! jq -e --arg old "$old" 'any(.items[]; .metadata.name == $old)' <<<"$databases" >/dev/null \
      || die "the database $old is still there. First take it out of the repo, and then: $0 confirm $namespace cluster/$old"
    drills=""
    if [[ -n "$(kubectl get crd cronworkflows.argoproj.io --ignore-not-found -o name)" ]]; then
      drills="$(kubectl -n "$namespace" get cronworkflows.argoproj.io -o json | jq -r --arg old "$old" '[.items[]
        | select(any(.. | strings; test("serverName: *[\"\u0027]?" + ($old | gsub("\\."; "[.]")) + "[\"\u0027]?\\s"))) | .metadata.name] | join(", ")')"
    fi
    [[ -z "$drills" ]] || die "$drills still restores from $old. Let it restore from the newest generation first."
    # The next generation: orders-g2 for orders-g1. It runs, archives there, and can be restored since:
    next="$(jq -r --arg old "$old" --arg store "$store" --argjson window "$(jq '.status.serverRecoveryWindow // {}' <<<"$object")" '
      def generation: capture("^(?<base>.+?)(-g(?<number>[0-9]+))?$") | {base, number: (.number // "0" | tonumber)};
      ($old | generation) as $before
      | [.items[] | . as $database | select((.metadata.annotations // {}) | (."cnpg.io/hibernation" == "on" or (."cnpg.io/fencedInstances" // "" | contains("*"))) | not)
        | select(any(.status.conditions[]?; .type == "ContinuousArchiving" and .status == "True"))
        | .spec.plugins[]? | select(.name == "barman-cloud.cloudnative-pg.io" and .isWALArchiver and .enabled != false and .parameters.barmanObjectName == $store)
        | {name: $database.metadata.name, folder: (.parameters.serverName // $database.metadata.name)} | . + (.name | generation) | select(.base == $before.base and .number > $before.number)]
      | sort_by(.number) | last // empty | "\(.name) \($window[.folder].firstRecoverabilityPoint // "-")"' <<<"$databases")"
    [[ -n "$next" ]] || die "no newer generation of $old runs in $namespace and archives into $store. So these may be the only backups, and they stay."
    read -r next since <<<"$next"
    retention="$(jq -r '.spec.retentionPolicy // ""' <<<"$object")"
    [[ "$retention" =~ ^([1-9][0-9]*)([dwm])$ ]] || die "the ObjectStore $store has no retentionPolicy: it keeps everything, so these backups stay, too."
    days="${BASH_REMATCH[1]}"
    case "${BASH_REMATCH[2]}" in w) days=$((days * 7)) ;; m) days=$((days * 30)) ;; esac
    [[ "$since" != - ]] || die "$next has no backup yet. The backups of $old stay."
    jq -en --arg since "$since" --argjson days "$days" 'now - ($since | sub("\\.[0-9]+"; "") | fromdate) >= $days * 86400' >/dev/null \
      || die "$next can be restored only since $since, and not for the whole retention time ($retention). Until then the backups of $old are needed."
    job="$(data_jobs "$tenant" | jq -c 'select(.metadata.labels["platform.karchistrate.dev/grant"] == "buckets")')"
    [[ -n "$job" ]] || die "the platform doesn't manage the buckets of $tenant here. On EKS, roadmap step D.6 adds this."
    folder="$(jq -r '.spec.configuration.destinationPath | sub("^s3://"; "") | sub("/+$"; "")' <<<"$object")/$old/"
    found="$(data_job folder "$job" "$folder")" || die "$found"
    ! grep -q "is empty$" <<<"$found" || die "$found. There is nothing to delete."
    echo "This deletes the backups of $old in $namespace, of the tenant $tenant:"
    awk '{print "      " $0}' <<<"$found"
    echo "  $next goes on from it, and can be restored to any time since $since."
    confirm "$old"
    data_job delete-folder "$job" "$folder" || die "not all of it is deleted. Run this again."
    echo "Done."
    ;;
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
    if documents | jq -e --arg namespace "$namespace" 'any(.[]; any(.spec.grants.namespaces.names[]; .name == $namespace)
      or (.spec.grants.secrets and $namespace == "tenant-\(.metadata.name)-vault"))' >/dev/null; then
      die "$namespace is still in the document of $tenant, so it would come back. Take it out, and run deploy-argo-cd.sh first."
    fi
    apps="$(argo get applications.argoproj.io -l "$TENANT_LABEL=$tenant" -o json | jq -r --arg namespace "$namespace" '[.items[] | select(.spec.destination.namespace == $namespace) | .metadata.name] | join(" ")')"
    [[ -z "$apps" ]] || die "$apps deploys into $namespace. Clean the unit first: $0 unit $tenant ${apps#"$tenant"-}"
    echo "This deletes the namespace $namespace of $tenant, with its data. In it:"
    contents "$namespace"
    gate="$(gate_policies "$namespace")"
    [[ -z "$gate" ]] || echo "  It is an approval gate: requests that wait are gone without an answer, and its policies go last."
    confirm "$namespace"
    delete_namespaces "$namespace"
    [[ "$namespace" != "tenant-$tenant-vault" ]] || forget_vault "$tenant"
    [[ -z "$gate" ]] || delete_each <<<"$gate"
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
    elif [[ ${#namespaces[@]} -eq 0 && -z "$(policies "$tenant")" ]] && ! kubectl get namespace "tenant-$tenant" >/dev/null 2>&1; then
      die "there is nothing of a tenant $tenant."
    fi
    echo "This deletes the tenant $tenant, with its data:"
    for name in ${apps[@]+"${apps[@]}"}; do
      echo "  the unit $name, and all that it made:"; objects="$(application "$name" | made)"; echo "$objects"; sessions "$objects"
    done
    for name in ${namespaces[@]+"${namespaces[@]}"}; do echo "  the namespace $name:"; contents "$name"; done
    found="$(mktemp -d)"
    data_list "$tenant" "$found"
    # Polaris knows the clients that had a catalog before, too: each has the role polaris-<client> in the realm.
    roles="$(cat "$found"/* | sed -n 's/^the client \(.*\) in Polaris$/role polaris-\1/p')"
    content="$({ realm_content "$tenant"; echo "$roles"; } | awk 'NF && !seen[$0]++')"
    [[ -z "$content" ]] || { echo "  in Keycloak, also for the people who have them:"; sed 's/^/      /' <<<"$content"; }
    [[ -z "$(cat "$found"/*)" ]] || { echo "  its data in the products:"; cat "$found"/* | sed 's/^/      /'; }
    rm -rf "$found"
    secrets="$(kubectl get namespace "tenant-$tenant" --ignore-not-found -o json | jq -r '.metadata.annotations["platform.karchistrate.dev/secrets"] // ""')"
    data="$(data_jobs "$tenant")" indices="$(indices "$tenant" || true)" # before what makes them is gone
    echo "  and its ApplicationSet, project, rights, repository credentials, its account (tenant-$tenant), and last its policies"
    confirm "$tenant"
    # What would make the rest again goes first, and leaves its objects: Applications without a finalizer.
    argo delete applications.argoproj.io "tenant-$tenant-delivery" "tenant-$tenant-base" --ignore-not-found
    argo delete applicationsets.argoproj.io "tenant-$tenant" --ignore-not-found --cascade=orphan
    [[ ${#apps[@]} -eq 0 ]] || delete_with_objects "${apps[@]}"
    delete_namespaces ${namespaces[@]+"${namespaces[@]}"}
    forget_vault "$tenant"
    delete_data "$tenant" "$indices" "$data"
    kubectl get roles,rolebindings -A -l "$TENANT_LABEL=$tenant" -o json \
      | jq -r --arg account "tenant-$tenant" '.items[] | select(.metadata.namespace != $account) | "\(.metadata.namespace) \(.kind) \(.metadata.name)"' \
      | while read -r namespace kind name; do kubectl -n "$namespace" delete "$kind" "$name" </dev/null; done
    delete_realm_content "$tenant" "$roles"
    argo delete appprojects.argoproj.io "tenant-$tenant" --ignore-not-found
    argo delete secrets -l "$TENANT_LABEL=$tenant,argocd.argoproj.io/secret-type=repository" --ignore-not-found
    kubectl delete namespace "tenant-$tenant" --ignore-not-found --timeout="${TIMEOUT}s"
    # They limit the account, so they go after it.
    policies "$tenant" | delete_each
    [[ -z "$secrets" ]] || echo "Note: its secrets in AWS Secrets Manager are still there, if it had any. Their names begin with $secrets"
    echo "Done."
    ;;
  *) usage ;;
esac
