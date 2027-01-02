# shellcheck shell=bash
# ---------------------------------------------------------------------------
# The tenants of an installation (docs/adr/0014), for deploy-argo-cd.sh. Source it.
#
# A document per tenant: <folder>/<tenant>/tenant.yaml. Here they are the file with the Helm values
# applicationSets.tenants: [<document>, ...], which tenants_values writes.
#
#   tenants_values <folder>                   that file, on stdout. Check the folder first: check-tenants.py
#   tenants_unused <values file> <products>   name the grants whose product isn't deployed
#   tenants_left <values file>                name the tenants and namespaces on the cluster without a document
#   tenants_secrets <values file>             kind: name the secrets that have no value in their vault yet, and those that no document has
#   tenants_credentials <values file>         create the repository Secret of each private repo whose credential is given
#   tenants_unreadable <values file>          name the repos that can't be read from this machine
#   tenants_names_used <values file>          name the databases in the repos that aren't on the cluster and whose folder in the bucket is
#                                             in use already (docs/adr/0016). On kind it looks at RustFS's files, in its pod or, if it
#                                             doesn't run yet, on the machine of the cluster; otherwise it asks S3, with the AWS CLI.
#                                             Status 1: it found one, 3: it couldn't look at everything
#   tenant_git <tenant> <URL> <arguments>...  git with the credential of this repo
#
# The credential of a tenant's private repos is never in its document. It is in the variable
# TENANT_REPO_CREDENTIAL_<TENANT> (capitals, _ for -): a read-only token for https://, or a private key for ssh://
# and git@. The Secret is only for this tenant's project. Without the variable, a Secret that is there stays.
# Needs kubectl, yq, jq and git. Bash 3.2-safe (macOS).
# ---------------------------------------------------------------------------
TENANT_LABEL=platform.karchistrate.dev/tenant

tenants_values() {
  local -a files=()
  local file
  for file in "$1"/*/tenant.yaml; do [[ ! -f "$file" ]] || files+=("$file"); done
  if [[ ${#files[@]} -eq 0 ]]; then echo "{}"; return; fi
  yq ea -o json '[.]' "${files[@]}" | jq '{applicationSets: {tenants: .}}'
}
_tenants() { yq -o json '.applicationSets.tenants // []' "$1"; }

tenants_unused() {
  _tenants "$1" | jq -r --arg products "$2" '
    ($products | split("\n")) as $there
    | .[] | .metadata.name as $tenant | .spec.grants as $grants
    | ([["kafka", "opensearch", "keycloak", "polaris", "clickhouse"][] | select($grants[.]) | {grant: ., product: .}]
      + (if $grants.grafana then [{grant: "grafana", product: ("monitoring", "clickhouse")}] else [] end)
      + (if $grants.secrets then [{grant: "secrets", product: "shared-infra"}] else [] end)
      + (if $grants.buckets and .spec.environment == "kind" then [{grant: "buckets", product: "rustfs"}] else [] end)
      + ([$grants.namespaces.names[].runs // [] | .[]] | unique
        | map({grant: "namespaces with runs: \(.)", product: {agents: "kagent", kafkaConnect: "kafka", spark: "spark"}[.]}))
      + ([$grants.namespaces.names[].access // [] | .[]] | unique - ["kafka"]
        | map({grant: "namespaces with access: \(.)", product: {clickhouse: "clickhouse", polaris: "polaris", traces: "jaeger"}[.]}))
      + ($grants.namespaces.names | map(select(.gate) | {grant: "namespaces with gate (\(.name))", product: "argo-workflows"})))[]
    | select(.product | IN($there[]) | not)
    | "    \($tenant): the grant \(.grant) has no effect, because \(.product) isn'"'"'t deployed"'
  _tenants "$1" | jq -r '.[] | select(.spec.grants.buckets and .spec.environment != "kind")
    | "    \(.metadata.name): the grant buckets has no effect yet: the platform doesn'"'"'t make buckets in S3"'
}

tenants_left() {
  local there
  there="$(kubectl get namespaces -l "$TENANT_LABEL" -o json)" || return 1
  jq -r --argjson tenants "$(_tenants "$1")" --arg key "$TENANT_LABEL" '
    ($tenants | map({key: .metadata.name, value: ([.spec.grants.namespaces.names[].name]
      + if .spec.grants.secrets then ["tenant-\(.metadata.name)-vault"] else [] end)}) | from_entries) as $documents
    | [.items[] | {name: .metadata.name, tenant: .metadata.labels[$key]}] | group_by(.tenant)[]
    | .[0].tenant as $tenant | map(.name) as $names
    | if $documents[$tenant] == null
      then "    the tenant \($tenant) has no document. It is still there, with its rights and its data: \($names | join(", "))"
      else ($names - $documents[$tenant] - ["tenant-\($tenant)"])[]
        | "    the namespace \(.) isn'"'"'t in the document of \($tenant) any more. It is still there, with its data"
      end' <<<"$there"
}

# Only names: nothing here reads a value (docs/adr/0018).
tenants_secrets() {
  local tenant wanted there name
  while read -r tenant wanted; do
    [[ -n "$tenant" ]] || continue
    there="$(kubectl -n "tenant-$tenant-vault" get secrets -o name 2>/dev/null | sed 's#^secret/##')" || there=""
    for name in $wanted; do
      grep -qxF "$name" <<<"$there" || echo "    $tenant: the secret $name has no value yet. Write it: kubectl -n tenant-$tenant-vault create secret generic $name --from-file=<key>=<file>"
    done
    for name in $there; do
      [[ " $wanted " == *" $name "* ]] || echo "    $tenant: the secret $name is in tenant-$tenant-vault, but not in its document, so nobody gets it"
    done
  done < <(_tenants "$1" | jq -r '.[] | select(.spec.grants.secrets and .spec.environment == "kind") | "\(.metadata.name) \([.spec.grants.secrets[].name] | join(" "))"')
}

# <tenant>: its credential, or nothing.
_tenant_credential() {
  local name
  name="TENANT_REPO_CREDENTIAL_$(tr 'a-z-' 'A-Z_' <<<"$1")"
  printf '%s' "${!name:-}"
}
# One line per private-repo candidate: <tenant> <Secret> <URL> <revision>.
_tenant_repos() {
  _tenants "$1" | jq -r '.[] | .metadata.name as $tenant | .spec.sources | to_entries[]
    | "\($tenant) repo-tenant-\($tenant)-\(.key) \(.value.repoURL) \(.value.revision)"'
}

tenants_credentials() {
  local tenant secret url credential keys
  while read -r tenant secret url _; do
    credential="$(_tenant_credential "$tenant")"
    [[ -n "$credential" ]] || continue
    echo "==> Creating Argo CD's repository credential $secret for $url, only for the project tenant-$tenant..."
    if [[ "$url" == https://* ]]; then keys='{username: "git", password: $credential}'; else keys='{sshPrivateKey: ($credential + "\n")}'; fi
    # Through stdin: an argument of a command is visible to every user of this machine.
    printf '%s' "$credential" | jq -Rs --arg name "$secret" --arg tenant "$tenant" --arg url "$url" --arg key "$TENANT_LABEL" '
      . as $credential | {apiVersion: "v1", kind: "Secret", type: "Opaque",
        metadata: {name: $name, namespace: "argocd", labels: {"argocd.argoproj.io/secret-type": "repository", ($key): $tenant}},
        stringData: ({type: "git", url: $url, project: "tenant-\($tenant)"} + '"$keys"')}' \
      | kubectl apply --server-side --force-conflicts -f - >/dev/null || return 1
  done < <(_tenant_repos "$1")
}

# <tenant> <URL> <arguments of git>...: git with the credential of this repo, given or on the cluster. Without the owner's
# own Git configuration and credentials, because Argo CD doesn't have them.
tenant_git() (
  tenant="$1" url="$2"; shift 2
  umask 077
  dir="$(mktemp -d)"; trap 'rm -rf "$dir"' EXIT
  credential="$(_tenant_credential "$tenant")"
  if [[ "$url" == https://* ]]; then field=password; else field=sshPrivateKey; fi
  [[ -n "$credential" ]] || credential="$(kubectl -n argocd get secrets -l "$TENANT_LABEL=$tenant,argocd.argoproj.io/secret-type=repository" -o json 2>/dev/null \
    | jq -r --arg field "$field" --arg url "$url" '[.items[] | select((.data.url | @base64d) == $url) | .data[$field] // "" | @base64d][0] // ""')" || true
  printf '%s\n' "$credential" >"$dir/credential"
  # Git asks this for the password.
  printf '#!/bin/sh\ncase "$1" in Username*) echo git ;; *) cat "%s/credential" ;; esac\n' "$dir" >"$dir/ask"
  chmod 700 "$dir/ask"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_ASKPASS="$dir/ask"
  export GIT_SSH_COMMAND="ssh -F /dev/null -i $dir/credential -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new"
  git -c http.lowSpeedLimit=1 -c http.lowSpeedTime=15 "$@" </dev/null
)

# <folder> <name of the release> <namespace> <tenant> <environment>: what Argo CD would make of a folder: Kustomize, Helm or plain files. A chart
# gets global.platform, as from the tenant's ApplicationSet. Nobody looks at the domain and the registry here.
_rendered() {
  local file platform
  if [[ -f "$1/kustomization.yaml" || -f "$1/kustomization.yml" || -f "$1/Kustomization" ]]; then kubectl kustomize "$1"
  elif [[ -f "$1/Chart.yaml" ]]; then
    [[ ! -f "$1/Chart.lock" && ( -d "$1/charts" || "$(yq '.dependencies | length' "$1/Chart.yaml")" == 0 ) ]] || helm dependency build "$1" >/dev/null || return 1
    platform="$(jq -nc --arg tenant "$4" --arg environment "$5" '{$tenant, $environment, domain: "example.test", registry: "example.test", snapshots: "gs://example/"}')"
    helm template "$2" "$1" --namespace "$3" --set-json "global.platform=$platform"
  else
    for file in "$1"/*.yaml "$1"/*.yml "$1"/*.json; do [[ ! -f "$file" ]] || { echo ---; cat "$file"; echo; }; done
  fi
}
# One line per database in the repos that has an archive: <tenant> <namespace>/<name> <s3://bucket/path> <its folder there>. What can't be read is
# "! <tenant> <why>".
_tenants_archives() {
  local tenant url revision units environment prefix dir folder unit objects
  dir="$(mktemp -d)"
  while IFS=$'\t' read -r tenant url revision units environment prefix; do
    rm -rf "$dir/repo" "$dir/tree"; mkdir -p "$dir/tree" "$dir/found"
    # Without symbolic links: one in a tenant's repo could lead to a file of this machine.
    if ! { git init -q --bare "$dir/repo" && tenant_git "$tenant" "$url" -C "$dir/repo" fetch -q --depth 1 "$url" "$revision" \
      && GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git --git-dir "$dir/repo" --work-tree "$dir/tree" -c core.bare=false -c core.symlinks=false checkout -q -f FETCH_HEAD -- .; } 2>/dev/null; then
      echo "! $tenant $url can't be read from here"; continue
    fi
    while read -r folder; do
      [[ -n "$folder" ]] || continue
      unit="${folder#"$dir/tree/"}"; unit="$(cut -d/ -f2 <<<"$unit")"
      if ! _rendered "$folder" "$unit" "$prefix$unit" "$tenant" "$environment" >"$dir/rendered.yaml" 2>/dev/null || ! yq -o json -I 0 '.' "$dir/rendered.yaml" >"$dir/objects.json" 2>/dev/null; then
        echo "! $tenant the unit $unit can't be rendered here"; continue
      fi
      jq -c --arg namespace "$prefix$unit" 'select(type == "object") | if .kind == "List" then .items[] else . end | .metadata.namespace //= $namespace
        | select(.kind == "Cluster" or .kind == "ObjectStore")' "$dir/objects.json" >>"$dir/found/$tenant.json"
    done < <(for unit in $units; do compgen -G "$dir/tree/$unit/deploy/envs/$environment" || true; done)
  done < <(_tenants "$1" | jq -r '.[] | .metadata.name as $tenant | .spec as $spec | .spec.sources[]
    | [$tenant, .repoURL, .revision, (.units | join(" ")), $spec.environment, $spec.grants.namespaces.prefixes[0]] | @tsv')
  # The ObjectStore can be in another unit of the tenant.
  for objects in "$dir"/found/*.json; do
    [[ -f "$objects" ]] || continue
    tenant="$(basename "$objects" .json)"
    jq -rs --arg tenant "$tenant" '(map(select(.kind == "ObjectStore") | {key: "\(.metadata.namespace)/\(.metadata.name)", value: .spec.configuration.destinationPath}) | from_entries) as $stores
      | .[] | select(.kind == "Cluster" and (.apiVersion | startswith("postgresql.cnpg.io/"))) | .metadata as $meta
      | ((.spec.plugins // [])[] | select(.name == "barman-cloud.cloudnative-pg.io" and .isWALArchiver and .enabled != false) | .parameters
          | {path: $stores["\($meta.namespace)/\(.barmanObjectName)"], store: .barmanObjectName, folder: (.serverName // $meta.name)}),
        (.spec.backup.barmanObjectStore // empty | {path: .destinationPath, folder: (.serverName // $meta.name)})
      | if .path then "\($tenant) \($meta.namespace)/\($meta.name) \(.path | sub("/+$"; "")) \(.folder)"
        else "! \($tenant) the ObjectStore \(.store) of \($meta.namespace)/\($meta.name) isn\u0027t in its repos" end' "$objects"
  done
  rm -rf "$dir"
}
# Where to look for RustFS's files: "pod" if it runs, which is right from every machine. On a new cluster it doesn't run yet: then the folder on this
# machine, but only if the cluster is here. Another machine's cluster could have other files. Nothing: nobody can look.
_rustfs_files() {
  local name ca
  if [[ -n "${RUSTFS_DATA:-}" ]]; then echo "$RUSTFS_DATA"; return; fi
  if [[ "$(kubectl -n rustfs get deployment rustfs --ignore-not-found -o jsonpath='{.status.readyReplicas}' 2>/dev/null)" == [1-9]* ]]; then echo pod; return; fi
  name="$(kubectl config current-context 2>/dev/null)" || return 0
  ca="$(kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' 2>/dev/null)" || return 0
  [[ -n "$ca" && "$(kind get kubeconfig --name "${name#kind-}" 2>/dev/null | yq '.clusters[0].cluster.certificate-authority-data')" == "$ca" ]] || return 0
  echo "${LOCAL_MOUNT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/local_mount}/rustfs-data"
}
# <environment> <s3://bucket/path> <folder>: is there something in it? "yes", "no", or nothing if nobody can say.
_folder_used() {
  local path="${2#s3://}" files count look
  path="${path%/}/$3"
  if [[ "$1" == kind ]]; then
    # RustFS keeps each object as a folder with the file xl.meta.
    # shellcheck disable=SC2016 # $1 and $2 are those of sh
    look='[ -d "$1" ] && [ -r "$1" ] || exit 0; [ -d "$1/$2" ] || { echo no; exit 0; }
      if found="$(find "$1/$2" -name xl.meta)"; then all=1; else all=""; fi
      if [ -n "$found" ]; then echo yes; elif [ -n "$all" ]; then echo no; fi'
    files="$(_rustfs_files)"
    case "$files" in
      "") ;;
      pod) kubectl -n rustfs exec deployment/rustfs -c rustfs -- sh -c "$look" sh /data "$path" </dev/null 2>/dev/null || true ;;
      *) sh -c "$look" sh "$files" "$path" 2>/dev/null || true ;;
    esac
  elif count="$(aws s3api list-objects-v2 --bucket "${path%%/*}" --prefix "${path#*/}/" --max-keys 1 --output json 2>&1)"; then
    jq -r 'if (.Contents // []) == [] then "no" else "yes" end' <<<"${count:-"{}"}"
  elif grep -q NoSuchBucket <<<"$count"; then echo no; fi
}
tenants_names_used() {
  local environment there tenant database path folder rest found=0 unknown=0
  environment="$(_tenants "$1" | jq -r '.[0].spec.environment // ""')"
  [[ -n "$environment" ]] || return 0
  # What runs already has this folder itself. Argo CD and the health rule look after it.
  there="$(kubectl get crd clusters.postgresql.cnpg.io --ignore-not-found -o name)" || return 2
  [[ -z "$there" ]] || there="$(kubectl get clusters.postgresql.cnpg.io -A -o json | jq -r '.items[].metadata | "\(.namespace)/\(.name)"')" || return 2
  while read -r tenant database path folder rest; do
    if [[ "$tenant" == "!" ]]; then unknown=3; echo "    $database: $path $folder $rest: nobody has looked if the names of its databases were used before"; continue; fi
    ! grep -qxF "$database" <<<"$there" || continue
    case "$(_folder_used "$environment" "$path" "$folder")" in
      no) ;;
      yes) found=1
        echo "    $tenant: the name of the database $database was used before: $path/$folder/ has the backups of that one. This one would start EMPTY and have no backup."
        echo "      First a pull request with the next name, restored from $folder: infrastructure/TENANTS.md, \"When the cluster was made again\"" ;;
      *) unknown=3; echo "    $tenant: nobody can say from here if the name of the database $database was used before: $path/$folder/ can't be read" ;;
    esac
  done < <(_tenants_archives "$1")
  return "$((found ? found : unknown))"
}

tenants_unreadable() {
  local tenant url error
  while read -r tenant _ url _; do
    if ! error="$(tenant_git "$tenant" "$url" ls-remote "$url" HEAD 2>&1 >/dev/null)"; then
      echo "    $tenant: $url can't be read from here: $(tail -1 <<<"$error")"
      echo "      If it is private and Argo CD can't read it either: TENANT_REPO_CREDENTIAL_$(tr 'a-z-' 'A-Z_' <<<"$tenant")=<read-only token or private key>"
    fi
  done < <(_tenant_repos "$1")
}
