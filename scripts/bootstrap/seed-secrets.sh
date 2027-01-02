#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Seed the secrets that are not in Git, for every active product, and sync the
# Keycloak realm. scripts/bootstrap/deploy-argo-cd.sh runs it at the end; run it
# again after you enabled a product.
#
# Usage:
#   scripts/bootstrap/seed-secrets.sh [env]        # default: kind
#
# Env:
#   SETTINGS_FILE, BOOTSTRAP_VALUES_EXTRA  as for deploy-argo-cd.sh: they decide
#                    which products are active.
#   ANTHROPIC_API_KEY, OPENAI_API_KEY   for the kagent seeder (scripts/bootstrap/deploy-kagent.sh); each is optional.
#   KIND_PUBLIC_TLS, CLOUDFLARE_API_TOKEN  for the cert-manager seeder (kind): public
#                    gateway certificate (scripts/bootstrap/deploy-cert-manager.sh).
#   SEED_NAMESPACE_TIMEOUT  seconds each seeder waits for its namespace
#                    (default 3600: the ApplicationSet waves create the last
#                    tiers' namespaces 20-30 min into a bootstrap).
# ---------------------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENVIRONMENT="${1:-kind}"
command -v kubectl >/dev/null 2>&1 || { echo "Error: kubectl is required."; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "Error: yq is required."; exit 1; }

# --- kubeconfig selection (kind prefers ~/.kube/config_kind) -----------------
# shellcheck source=SCRIPTDIR/../lib/settings.sh
source "$SCRIPT_DIR/../lib/settings.sh"
PREFERRED_KUBECONFIG="$HOME/.kube/config_kind"
FALLBACK_KUBECONFIG="$HOME/.kube/config"
if [[ "$ENVIRONMENT" != kind ]]; then
  SETTINGS_ENVIRONMENT="$ENVIRONMENT" eks_cluster || exit 1
elif [[ -n "${KUBECONFIG:-}" ]]; then
  : # an exported KUBECONFIG wins (e.g. ~/.kube/config-remote)
elif [[ -f "$PREFERRED_KUBECONFIG" ]] && kubectl --kubeconfig "$PREFERRED_KUBECONFIG" config current-context >/dev/null 2>&1; then
  export KUBECONFIG="$PREFERRED_KUBECONFIG"
elif [[ -f "$FALLBACK_KUBECONFIG" ]] && kubectl --kubeconfig "$FALLBACK_KUBECONFIG" config current-context >/dev/null 2>&1; then
  echo "Warning: $PREFERRED_KUBECONFIG has no current context. Falling back to $FALLBACK_KUBECONFIG."
  export KUBECONFIG="$FALLBACK_KUBECONFIG"
else
  echo "Error: no valid kubeconfig with a current context was found."; exit 1
fi
kubectl cluster-info >/dev/null 2>&1 || { echo "Error: cluster unreachable (KUBECONFIG=$KUBECONFIG)"; exit 1; }

echo "Environment : $ENVIRONMENT"

# --- Active products ---------------------------------------------------------
# The ApplicationSets that the root Application creates with the same values. render-apps.sh reads the settings itself.
VALUES=()
IFS=: read -r -a _extra <<<"${BOOTSTRAP_VALUES_EXTRA:-}"
for f in ${_extra[@]+"${_extra[@]}"}; do [[ -z "$f" ]] || VALUES+=("$f"); done
ACTIVE="$("$REPO_ROOT/scripts/staging/render-apps.sh" sets "$ENVIRONMENT" ${VALUES[@]+"${VALUES[@]}"} | yq -N 'select(. != null) | .metadata.name')"
is_active() { grep -qxF "$ENVIRONMENT-$1" <<<"$ACTIVE"; }

# --- Auto-seed per-product "true secrets" via each product's dedicated seeder -
# Delegate to scripts/bootstrap/deploy-<product>.sh so the seeding logic (vault
# keys, namespace-wait, kind local-vault restore) lives in ONE place
# and can't drift. Only for active products: another one never gets its namespace,
# so its seeder would wait for nothing.
#
# The ApplicationSet waves create each tier only after the earlier tiers are
# Healthy, and a tier is only Healthy once its vault is seeded. So every seeder
# runs in parallel, each waiting up to SEED_NAMESPACE_TIMEOUT for its namespace,
# then restoring that namespace's saved vaults (kind) and seeding. Seeders never
# edit /etc/hosts (kind/scripts/lib-hosts.sh manages one block for all names).
# A seeder failure warns but never aborts the handover — re-run that product's
# seeder once its namespace exists.
SEED_PRODUCTS=()
for product in cert-manager keycloak rustfs agentgateway kafka argo-workflows substrate kagent opensearch polaris spark clickhouse monitoring jaeger agentregistry; do
  if is_active "$product" && [[ -f "$REPO_ROOT/scripts/bootstrap/deploy-${product}.sh" ]]; then
    SEED_PRODUCTS+=("$product")
  fi
done
SEED_PIDS=()
for product in ${SEED_PRODUCTS[@]+"${SEED_PRODUCTS[@]}"}; do
  echo "==> Seeding '$product' via scripts/bootstrap/deploy-${product}.sh (background)..."
  ( NAMESPACE_WAIT_TIMEOUT="${SEED_NAMESPACE_TIMEOUT:-3600}" \
      bash "$REPO_ROOT/scripts/bootstrap/deploy-${product}.sh" "$ENVIRONMENT" 2>&1 | sed "s/^/    [$product] /"
    exit "${PIPESTATUS[0]}" ) &
  SEED_PIDS+=($!)
done
for i in ${SEED_PIDS[@]+"${!SEED_PIDS[@]}"}; do
  wait "${SEED_PIDS[$i]}" \
    || echo "==> WARNING: seeding '${SEED_PRODUCTS[$i]}' failed; re-run scripts/bootstrap/deploy-${SEED_PRODUCTS[$i]}.sh once its namespace exists."
done

if [[ "$ENVIRONMENT" == "kind" ]]; then
  # The vaults of the tenants, as the root Application has them (docs/adr/0018): Argo CD has made their namespaces before every product.
  read -r -a VAULTS <<<"$(kubectl -n argocd get applications.argoproj.io kind-applicationsets --ignore-not-found -o json \
    | yq -p json '[.spec.source.helm.valuesObject.tenants // [] | .[] | select(.spec.grants.secrets) | "tenant-" + .metadata.name + "-vault"] | join(" ")')"
  [[ ${#VAULTS[@]} -eq 0 ]] || bash "$REPO_ROOT/scripts/bootstrap/local-vaults.sh" restore "$ENVIRONMENT" "${VAULTS[@]}" \
    || echo "==> WARNING: restoring the vaults of tenants failed; re-run scripts/bootstrap/local-vaults.sh restore kind ${VAULTS[*]}."
  bash "$REPO_ROOT/scripts/bootstrap/local-vaults.sh" snapshot "$ENVIRONMENT" \
    || echo "==> WARNING: local vault snapshot failed; re-run scripts/bootstrap/local-vaults.sh snapshot."
fi

# --- The account of keycloak-realm-reconciler (existing realms) --------------
# A new realm gets it from realm-import.yaml. One from before step 1.4a gets it here, once; then the reconciler brings in all
# the rest (docs/adr/0015). Quick, and does nothing while Keycloak isn't up (--if-ready).
if is_active keycloak; then
  echo "==> The realm reconciler's account (scripts/bootstrap/sync-keycloak-realm.sh --account --if-ready)..."
  bash "$REPO_ROOT/scripts/bootstrap/sync-keycloak-realm.sh" "$ENVIRONMENT" --account --if-ready \
    || echo "==> WARNING: that failed; run scripts/bootstrap/sync-keycloak-realm.sh $ENVIRONMENT --account."
fi

echo "Done. The secrets of '$ENVIRONMENT' are seeded."
