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

tenants_unreadable() {
  local tenant url error
  while read -r tenant _ url _; do
    if ! error="$(tenant_git "$tenant" "$url" ls-remote "$url" HEAD 2>&1 >/dev/null)"; then
      echo "    $tenant: $url can't be read from here: $(tail -1 <<<"$error")"
      echo "      If it is private and Argo CD can't read it either: TENANT_REPO_CREDENTIAL_$(tr 'a-z-' 'A-Z_' <<<"$tenant")=<read-only token or private key>"
    fi
  done < <(_tenant_repos "$1")
}
