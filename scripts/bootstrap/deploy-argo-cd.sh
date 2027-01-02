#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Bootstrap Argo CD via the `infrastructure/bootstrap` Helm chart, then hand the
# environment over to GitOps ApplicationSets.
#
# This is the ONE manual step. A single umbrella chart:
#   * installs Argo CD itself (vendored argo-cd subchart),
#   * renders the AppProject + controller cluster RBAC + kgateway HTTPRoute
#     (the handover objects Argo CD can't create for itself),
#   * and the root Application <env>-applicationsets, which gets the settings of
#     this installation and deploys all the rest from Git (docs/adr/0013).
# Then scripts/bootstrap/seed-secrets.sh fills in the secrets that Git doesn't have.
#
#   chart    : infrastructure/bootstrap
#   settings : domain, name prefix, registry, Git repo and revision. For kind from
#              infrastructure/environments/kind/settings.yaml, with what differs in SETTINGS_FILE.
#              For dev and prod only from SETTINGS_FILE (scripts/lib/settings.sh). It prints the files.
#   values   : infrastructure/environments/<env>/bootstrap/values.yaml, then the
#              settings, then the files in BOOTSTRAP_VALUES_EXTRA (colon-separated,
#              last wins), e.g. the products that kind/scripts/quickstart.sh up was
#              given, or an owner overlay.
#   products : applicationSets.products in one of these files. Default: all.
#   tenants  : TENANTS_DIR, a folder with <tenant>/tenant.yaml (docs/adr/0014), for
#              example <configuration repo>/dev/tenants. Default: no tenant. They are
#              checked before anything changes. A private repo of a tenant needs
#              TENANT_REPO_CREDENTIAL_<TENANT> once (scripts/lib/tenants.sh).
#   Run it again after a change of the settings, the values or the tenants, with the
#   same SETTINGS_FILE, BOOTSTRAP_VALUES_EXTRA and TENANTS_DIR: this is an imperative
#   Helm release, so an upgrade without them drops them. A tenant that is dropped stays
#   on the cluster with its data, and the script names it.
#
# dev and prod take these files only as they are committed, in this repo or in another
# one, so that Git says what a cluster runs and who changed it. The root Application's
# annotation platform.karchistrate.dev/configuration has their repo, commit and path.
# Tenant documents, and everything for prod, only as they are on `main` of their repo on the server now: a ruleset
# there protects main, and no other branch.
#
# Usage:
#   scripts/bootstrap/deploy-argo-cd.sh [environment]        # default: kind
#   scripts/bootstrap/deploy-argo-cd.sh [environment] --check
#       -> change nothing. Compare the live root Application with the files: settings,
#          products, tenants, repo and revision. Exit code 1 if they differ.
#   CHANGE_DOMAIN=1 scripts/bootstrap/deploy-argo-cd.sh kind
#       -> move a running kind platform to another domain. Without it the script stops, because
#          a shell without your SETTINGS_FILE has the default domain.
#   ARGOCD_TARGET_REVISION=<branch> scripts/bootstrap/deploy-argo-cd.sh kind
#       -> deploy everything from a pushed branch (or tag, or commit) instead of the
#          settings' revision. To go back, run it without.
#
# Kubeconfig: an exported KUBECONFIG wins (e.g. ~/.kube/config-remote); else
# ~/.kube/config_kind or ~/.kube/config (kind), or the file that scripts/aws/up.sh
# wrote (dev, prod). dev and prod refuse a kind cluster.
# Prereqs: a running cluster + helm/kubectl/yq. For private-mirror image pulls
# export GHCR_USER + GHCR_TOKEN. A private GitOps repo needs ARGOCD_REPO_TOKEN
# (fine-grained, read-only; + optional ARGOCD_REPO_USER); the script fails
# without it unless ARGOCD_REPO_PUBLIC=1 (public repo, no credential).
# ---------------------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CHECK=""; ENVIRONMENT=""
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    -*) echo "Error: unknown option $arg" >&2; exit 2 ;;
    *) ENVIRONMENT="$arg" ;;
  esac
done
ENVIRONMENT="${ENVIRONMENT:-kind}"

CHART="$REPO_ROOT/infrastructure/bootstrap"
VALUES_FILE="$REPO_ROOT/infrastructure/environments/$ENVIRONMENT/bootstrap/values.yaml"
REGISTRY_FILE="$REPO_ROOT/infrastructure/registry.yaml"

for f in "$CHART/Chart.yaml" "$VALUES_FILE" "$REGISTRY_FILE"; do
  [[ -f "$f" ]] || { echo "Error: required file missing: $f"; exit 1; }
done
command -v helm >/dev/null 2>&1 || { echo "Error: helm is required."; exit 1; }
command -v kubectl >/dev/null 2>&1 || { echo "Error: kubectl is required."; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "Error: yq is required."; exit 1; }

# shellcheck source=SCRIPTDIR/../lib/settings.sh
source "$SCRIPT_DIR/../lib/settings.sh"
export SETTINGS_ENVIRONMENT="$ENVIRONMENT"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
settings >"$TMP/installation.yaml" || exit 1
SETTINGS_FILES=()
while IFS= read -r f; do SETTINGS_FILES+=("$f"); done < <(settings_files)
VALUES_FILES=("$TMP/installation.yaml")
IFS=: read -r -a _extra <<<"${BOOTSTRAP_VALUES_EXTRA:-}"
for f in ${_extra[@]+"${_extra[@]}"}; do
  [[ -z "$f" ]] && continue
  [[ -f "$f" ]] || { echo "Error: BOOTSTRAP_VALUES_EXTRA file not found: $f"; exit 1; }
  VALUES_FILES+=("$f")
done
# on_main <folder> <path in it, or "">: is it exactly what `main` of its repo on the server has now? A ruleset there protects only
# main: a commit on a branch can be made by anybody who may push, and an old main can have grants that were taken back.
on_main() {
  local tip
  if ! git -C "$1" fetch --quiet origin main 2>/dev/null || ! tip="$(git -C "$1" rev-parse --verify --quiet FETCH_HEAD)"; then
    echo "Error: can't read main of the repo of ${1}${2:+/$2} (git fetch origin main). $ENVIRONMENT takes it only from there." >&2; return 1
  fi
  if ! git -C "$1" diff --quiet "$tip" -- "${2:-.}"; then
    echo "Error: ${1}${2:+/$2} isn't what is on main of $(git -C "$1" rev-parse --show-toplevel). $ENVIRONMENT takes it only from there: merge it, and check out main." >&2
    return 1
  fi
}
# committed <file>: its <repo>@<commit>:<path>. An error if it isn't as it was committed.
committed() {
  local dir file commit url
  dir="$(cd "$(dirname "$1")" && pwd -P)" file="$(basename "$1")"
  if ! git -C "$dir" ls-files --error-unmatch -- "$file" >/dev/null 2>&1 || ! git -C "$dir" diff --quiet HEAD -- "$file" 2>/dev/null; then
    echo "Error: $1 is not committed, or has changes that aren't. $ENVIRONMENT takes only what is in Git." >&2
    return 1
  fi
  commit="$(git -C "$dir" log -1 --format=%H -- "$file")"
  [[ "$ENVIRONMENT" != prod ]] || on_main "$dir" "$file" || return 1
  [[ -n "$(git -C "$dir" branch --remotes --contains "$commit" 2>/dev/null)" ]] \
    || echo "Warning: $1 is committed, but not pushed: nobody else can see what $ENVIRONMENT runs." >&2
  url="$(git -C "$dir" remote get-url origin 2>/dev/null | sed -E 's#^(https?://)[^/@]*@#\1#')" # without a token
  echo "${url:-$(git -C "$dir" rev-parse --show-toplevel)}@$commit:$(git -C "$dir" ls-files --full-name -- "$file")"
}
CONFIGURATION=()
if [[ "$ENVIRONMENT" != kind ]]; then
  for f in "$VALUES_FILE" "${SETTINGS_FILES[@]}" "${VALUES_FILES[@]:1}"; do source="$(committed "$f")" || exit 1; CONFIGURATION+=("$source"); done
fi

# The tenants, checked against each other and the platform's own names.
TENANTS_DIR="${TENANTS_DIR:-}"
if [[ -n "$TENANTS_DIR" ]]; then
  command -v python3 >/dev/null 2>&1 || { echo "Error: python3 is required for TENANTS_DIR."; exit 1; }
  echo "==> Checking the tenant documents..."
  "$REPO_ROOT/scripts/staging/check-tenants.py" "$ENVIRONMENT" "$TENANTS_DIR"
  if [[ "$ENVIRONMENT" != kind ]]; then
    # Also a document that was deleted, but not in Git.
    if [[ -n "$(git -C "$TENANTS_DIR" status --porcelain -- . 2>&1)" ]]; then
      echo "Error: $TENANTS_DIR has changes that aren't committed. $ENVIRONMENT takes only what is in Git." >&2; exit 1
    fi
    # Who may do what on the cluster: only what was reviewed. The whole folder, so also no document too few.
    on_main "$TENANTS_DIR" "" || exit 1
    for f in "$TENANTS_DIR"/*/tenant.yaml; do
      [[ -f "$f" ]] || continue
      source="$(committed "$f")" || exit 1; CONFIGURATION+=("$source")
    done
  fi
fi

# Argo CD's own values, with the settings filled in. They come first, so that the others win.
# shellcheck source=SCRIPTDIR/../lib/tenants.sh
source "$SCRIPT_DIR/../lib/tenants.sh"
TENANTS_FILE="$TMP/tenants.json"; echo "{}" >"$TENANTS_FILE"
if [[ -n "$TENANTS_DIR" ]]; then tenants_values "$TENANTS_DIR" >"$TENANTS_FILE"; VALUES_FILES+=("$TENANTS_FILE"); fi
yq ea '. as $i ireduce ({}; . * $i)' "${VALUES_FILES[@]}" >"$TMP/settings.yaml"
SETTINGS_MERGED="$TMP/settings.yaml" fill "$VALUES_FILE" >"$TMP/values.yaml"
VALUES_FILES=("$TMP/values.yaml" "${VALUES_FILES[@]}")
# A key of the merged values.
merged_value() { yq ea -r ". as \$i ireduce ({}; . * \$i) | $1" "${VALUES_FILES[@]}"; }

# --- kubeconfig selection ---------------------------------------------------
# An exported KUBECONFIG wins (e.g. ~/.kube/config-remote for a kind cluster on
# another machine); otherwise the per-environment default, then ~/.kube/config.
PREFERRED_KUBECONFIG="$HOME/.kube/config_kind"
FALLBACK_KUBECONFIG="$HOME/.kube/config"
if [[ "$ENVIRONMENT" != kind ]]; then
  eks_cluster || exit 1
  echo "Using KUBECONFIG=$KUBECONFIG"
elif [[ -n "${KUBECONFIG:-}" ]]; then
  echo "Using KUBECONFIG=$KUBECONFIG (from the environment)"
elif [[ -f "$PREFERRED_KUBECONFIG" ]] && kubectl --kubeconfig "$PREFERRED_KUBECONFIG" config current-context >/dev/null 2>&1; then
  export KUBECONFIG="$PREFERRED_KUBECONFIG"
elif [[ -f "$FALLBACK_KUBECONFIG" ]] && kubectl --kubeconfig "$FALLBACK_KUBECONFIG" config current-context >/dev/null 2>&1; then
  echo "Warning: $PREFERRED_KUBECONFIG has no current context. Falling back to $FALLBACK_KUBECONFIG."
  export KUBECONFIG="$FALLBACK_KUBECONFIG"
else
  echo "Error: no valid kubeconfig with a current context was found."; exit 1
fi
kubectl cluster-info >/dev/null 2>&1 || { echo "Error: cluster unreachable (KUBECONFIG=$KUBECONFIG)"; exit 1; }

TARGET_REVISION="${ARGOCD_TARGET_REVISION:-}"

echo "Environment : $ENVIRONMENT"
echo "Chart       : $CHART"
echo "Settings    : ${SETTINGS_FILES[0]}"
for f in "${SETTINGS_FILES[@]:1}"; do echo "              $f (over it)"; done
echo "Values      : $VALUES_FILE"
for f in ${_extra[@]+"${_extra[@]}"}; do [[ -z "$f" ]] || echo "              $f"; done
echo "Domain      : $(merged_value .global.settings.domain)"
if [[ -n "$TARGET_REVISION" && "$ENVIRONMENT" == prod ]]; then
  echo "Error: no ARGOCD_TARGET_REVISION for prod. Its revision is in the settings, on main of the configuration repo." >&2; exit 1
fi
if [[ -n "$TARGET_REVISION" ]]; then
  echo "Branch      : $TARGET_REVISION (ARGOCD_TARGET_REVISION override)"
  # A file, so that --check compares it too.
  jq -n --arg revision "$TARGET_REVISION" '{global: {settings: {revision: $revision}}}' >"$TMP/revision.json"
  VALUES_FILES+=("$TMP/revision.json")
fi

# A mistake in the selection or the settings stops here, before anything changes.
"$REPO_ROOT/scripts/staging/render-apps.sh" sets "$ENVIRONMENT" "${VALUES_FILES[@]:1}" >"$TMP/sets.yaml"
PRODUCTS="$(yq -N 'select(.kind == "ApplicationSet") | .metadata.name' "$TMP/sets.yaml" | sed "s/^$ENVIRONMENT-//")"
# What is worth knowing about the tenants, but is no error.
tenants_report() {
  local notes
  notes="$(tenants_unused "$TENANTS_FILE" "$PRODUCTS"; tenants_unreadable "$TENANTS_FILE"; tenants_left "$TENANTS_FILE"
    tenants_secrets "$TENANTS_FILE")"
  [[ -z "$notes" ]] || printf 'Tenants:\n%s\n' "$notes"
}

if [[ -n "$CHECK" ]]; then
  # What only the cluster knows is not in the files: databases and components.
  comparable() { jq -S '.spec.source | del(.helm.valuesObject.databases, .helm.valuesObject.components)'; }
  root="$(kubectl -n argocd get applications.argoproj.io "$ENVIRONMENT-applicationsets" -o json)"
  tenants_report
  echo "Deployed from: $(jq -r '.metadata.annotations["platform.karchistrate.dev/configuration"] // "files that it has no record of"' <<<"$root")"
  if diff -u --label "the cluster" --label "the files" <(comparable <<<"$root") \
    <("$REPO_ROOT/scripts/staging/render-apps.sh" root "$ENVIRONMENT" "${VALUES_FILES[@]:1}" | yq -o json | comparable); then
    echo "The cluster has the settings, products and tenants of these files."; exit 0
  fi
  echo "The cluster differs from these files. To deploy them: the same command without --check." >&2; exit 1
fi

# A changed domain also needs new names inside the cluster (CoreDNS, the certificate), so it is no accident.
[[ "$ENVIRONMENT" != kind || "${CHANGE_DOMAIN:-0}" == 1 ]] || same_domain_as_cluster || {
  echo "  To move the platform to the new domain: CHANGE_DOMAIN=1, after kind/scripts/deploy-kgateway.sh." >&2; exit 1; }

# --- Namespace -------------------------------------------------------------
# Image pull auth is NODE-LEVEL (kubelet config.json set by deploy-kind.sh), so
# no argocd pull secret is created here.
echo "==> Ensuring argocd namespace..."
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -

# --- kind: local CA trust for argocd-server's OIDC client -------------------
# argocd-server mounts ConfigMap kind-gateway-ca (bootstrap values) to verify a
# gateway certificate signed by the local kind CA (no Let's Encrypt). Every
# other namespace gets it from the trust-manager Bundle, which starts later.
if [[ "$ENVIRONMENT" == "kind" ]]; then
  TLS_DIR="${TLS_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/karchistrate/tls}"
  GATEWAY_CA="${GATEWAY_CA:-$TLS_DIR/ca.crt}"
  if [[ -s "$GATEWAY_CA" ]]; then
    kubectl -n argocd create configmap kind-gateway-ca --from-file=ca.crt="$GATEWAY_CA" \
      --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f - >/dev/null
  elif kubectl -n argocd get configmap kind-gateway-ca >/dev/null 2>&1; then
    # Another machine created the cluster. deploy-kgateway.sh would make another CA here.
    echo "==> $GATEWAY_CA isn't on this machine. Argo CD keeps the CA that the cluster has."
  else
    echo "Error: $GATEWAY_CA not found; run kind/scripts/deploy-kgateway.sh first." >&2; exit 1
  fi
fi

# --- Git repository credential (private GitOps repo) ------------------------
# Argo CD must read the repo BEFORE it can sync anything. Bootstrap-tier secret,
# created out-of-band here from an env var (same as the GHCR pull secret).
# Created BEFORE the Helm install: Argo CD picks repository Secrets up live, so
# it syncs as soon as its controller is up. Created after `helm --wait` (which
# waits for all of Argo CD), every repo read failed for ~4 min
# and the first sync waited for the next retry — ~6 min with nothing deploying.
REPO_URL="$(merged_value '.global.settings.repoURL // ""')"
REPO_USER="${ARGOCD_REPO_USER:-git}"
REPO_TOKEN="${ARGOCD_REPO_TOKEN:-}"
# No GHCR/GITHUB token fallback: the karchistrate org rejects classic PATs that
# live over 366 days, so a reused GHCR PAT fails Git reads only after Argo CD is up.
if [[ "${ARGOCD_REPO_PUBLIC:-0}" == "1" ]]; then
  echo "==> ARGOCD_REPO_PUBLIC=1: no Argo CD repo credential created (public GitOps repo)."
elif [[ -z "$REPO_URL" ]]; then
  echo "Error: no global.settings.repoURL in ${SETTINGS_FILES[*]}." >&2
  exit 1
elif [[ -z "$REPO_TOKEN" ]]; then
  echo "Error: ARGOCD_REPO_TOKEN is not set." >&2
  echo "  Export a fine-grained, read-only token (owner karchistrate, Contents: read, <= 366 days)" >&2
  echo "  for $REPO_URL, or set ARGOCD_REPO_PUBLIC=1 if the repo is public." >&2
  exit 1
else
  REPO_SECRET_NAME="${ARGOCD_REPO_SECRET_NAME:-repo-$(basename "${REPO_URL%.git}")}"
  echo "==> Creating Argo CD repository credential '$REPO_SECRET_NAME' for $REPO_URL..."
  kubectl -n argocd create secret generic "$REPO_SECRET_NAME" \
    --from-literal=type=git \
    --from-literal=url="$REPO_URL" \
    --from-literal=username="$REPO_USER" \
    --from-literal=password="$REPO_TOKEN" \
    --dry-run=client -o yaml \
    | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
    | kubectl apply -f -
fi

tenants_credentials "$TENANTS_FILE"

# --- kind: databases of tenants whose name was used before -------------------
# The platform's own come back by themselves (below). A tenant's would start empty: somebody has to restore it with a pull request
# (docs/adr/0016). Named now, because afterwards the database is there, and its name says nothing any more.
NAMES_USED=""
if [[ "$ENVIRONMENT" == "kind" && -n "$TENANTS_DIR" ]]; then
  echo "==> Looking for databases of tenants whose name was used before..."
  NAMES_USED="$(tenants_names_used "$TENANTS_FILE")" || true
  [[ -z "$NAMES_USED" ]] || echo "$NAMES_USED"
fi

# --- kind: where the databases archive, and what they restore ----------------
# Chosen before Argo CD runs: a database created without it starts EMPTY instead
# of restored.
if [[ "$ENVIRONMENT" == "kind" ]]; then
  echo "==> Choosing the databases' archive generations (restore: ${CNPG_RESTORE:-1})..."
  DATABASES_FILE="$TMP/databases.yaml"
  "$SCRIPT_DIR/cnpg-backups.sh" plan >"$DATABASES_FILE"
  VALUES_FILES+=("$DATABASES_FILE")
fi

# --- Vendor the argo-cd subchart into the bootstrap chart --------------------
echo "==> helm dependency build (vendor argo-cd subchart)..."
helm dependency build "$CHART" >/dev/null

# --- Install the bootstrap chart (Argo CD + AppProject + RBAC + HTTPRoute +
#     root Application). Helm installs the argo-cd CRDs before the custom
#     resources in the same release. ------------------------------------------
HELM_ARGS=(upgrade --install argocd "$CHART"
  --namespace argocd --create-namespace
  --wait --timeout 10m)
for f in "${VALUES_FILES[@]}"; do HELM_ARGS+=(-f "$f"); done
if [[ ${#CONFIGURATION[@]} -gt 0 ]]; then
  { echo "applicationSets:"; echo "  configuration:"; printf '    - "%s"\n' "${CONFIGURATION[@]}"; } >"$TMP/configuration.yaml"
  HELM_ARGS+=(-f "$TMP/configuration.yaml")
fi
# On a cluster from before impersonation (docs/adr/0014): first map the projects that are in use to Argo CD's own
# account. Helm would turn it on before it writes the mappings, and what syncs in between would fail.
if [[ "$(kubectl -n argocd get configmap argocd-cm --ignore-not-found \
  -o jsonpath='{.data.application\.sync\.impersonation\.enabled}')" != true ]] \
  && kubectl get crd appprojects.argoproj.io >/dev/null 2>&1; then
  while read -r project; do
    echo "==> Mapping the project $project to Argo CD's own account, before impersonation is turned on..."
    kubectl -n argocd patch appprojects.argoproj.io "$project" --type merge -p '{"spec": {"destinationServiceAccounts": [
      {"server": "https://kubernetes.default.svc", "namespace": "*", "defaultServiceAccount": "argocd:argocd-application-controller"}]}}' >/dev/null
  done < <(kubectl -n argocd get appprojects.argoproj.io,applications.argoproj.io -o json | jq -r '
    ([.items[] | select(.kind == "Application") | .spec.project] | unique) as $used
    | .items[] | select(.kind == "AppProject" and (.spec.destinationServiceAccounts // []) == []) | .metadata.name | select(IN($used[]))')
fi
# On a cluster that already runs: what is OutOfSync before the change.
OUT_OF_SYNC=""
if kubectl -n argocd get applications.argoproj.io "$ENVIRONMENT-applicationsets" >/dev/null 2>&1; then
  OUT_OF_SYNC="$("$SCRIPT_DIR/sync-changed-apps.sh" list)"
fi
echo "==> helm ${HELM_ARGS[*]}"
helm "${HELM_ARGS[@]}"

echo "==> Waiting for argocd-server..."
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s

# --- Secrets that Git doesn't have ------------------------------------------
# The seeders run in parallel, each waiting for its product's namespace, so this
# step lasts until the last ApplicationSet wave has started (~30 min on a fresh
# kind build).
"$SCRIPT_DIR/seed-secrets.sh" "$ENVIRONMENT"

if [[ -n "$OUT_OF_SYNC" ]]; then "$SCRIPT_DIR/sync-changed-apps.sh" sync "$ENVIRONMENT" "$OUT_OF_SYNC"; fi

tenants_report
[[ -z "$NAMES_USED" ]] || printf 'Databases, before they were deployed:\n%s\n' "$NAMES_USED"
echo "Done. Argo CD manages the environment from Git, through the root Application ${ENVIRONMENT}-applicationsets:"
echo "  merge a change and it is deployed. Run this script again only for a changed setting, selection or tenant."
echo "Admin password:"
echo "  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo"
DOMAIN="$(merged_value .global.domain)"
echo "UI: https://$DOMAIN"
[[ "$ENVIRONMENT" != kind ]] || echo "    (without DNS for the domain, kind/scripts/quickstart.sh hosts maps the names in /etc/hosts)"
echo "CLI: argocd login --insecure --grpc-web $DOMAIN --username admin"
