#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Seed kagent's OUT-OF-BAND secret (standalone; normally automatic).
#
# Namespace + Argo CD controller RBAC are now GitOps sync-wave "-2"
# prerequisites (environments/<env>/kagent/manifests/prereq), rendered by the
# kagent ApplicationSet. deploy-argo-cd.sh already auto-seeds this secret, so run
# this only to (re)seed it standalone: it WAITS for the Argo CD prereq wave to
# create the namespace, then seeds the TRUE secret Argo CD can't put in git — the
# API keys of the models + OIDC secrets + kagent DB login passwords
# (kagent-local-vault, read by ExternalSecrets).
#
# Usage:
#   [ANTHROPIC_API_KEY=...] [OPENAI_API_KEY=...] scripts/bootstrap/deploy-kagent.sh [environment]  # kind default
#
# Each key is optional, and one that isn't exported stays as it is in the cluster. Export it and run this again to add or
# replace it: the agents use it after a few seconds. The cluster is the one of KUBECONFIG, or kind's without it.
# ---------------------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENVIRONMENT="${1:-kind}"
NAMESPACE="kagent"
REGISTRY_FILE="$REPO_ROOT/infrastructure/registry.yaml"

if [[ "$ENVIRONMENT" != "kind" ]]; then
  echo "==> kagent [$ENVIRONMENT]: nothing to seed — secrets come from AWS Secrets Manager"
  exit 0
fi

command -v yq >/dev/null 2>&1 || { echo "Error: yq is required."; exit 1; }
[[ -f "$REGISTRY_FILE" ]] || { echo "Error: required file missing: $REGISTRY_FILE"; exit 1; }
# shellcheck source=SCRIPTDIR/../lib/settings.sh
source "$REPO_ROOT/scripts/lib/settings.sh"
# shellcheck source=SCRIPTDIR/../lib/model-keys.sh
source "$REPO_ROOT/scripts/lib/model-keys.sh"
# shellcheck source=SCRIPTDIR/seed-namespace.sh
source "$SCRIPT_DIR/seed-namespace.sh"
use_seed_cluster

# The namespace is a GitOps prereq (kagent ApplicationSet, sync-wave "-3"), NOT
# created here. Wait for Argo CD to create it before seeding the vault Secret.
# Wait for the namespace, then restore its saved local vaults (seed-namespace.sh).
wait_for_seed_namespace "$NAMESPACE" kagent "$ENVIRONMENT"

# kagent-local-vault is the local mock "vault" ESO reads; it holds the true
# out-of-band secrets Argo CD can't put in Git. Ensure it exists, then seed keys
# idempotently (merge, never clobber).
ensure_vault "$NAMESPACE" kagent-local-vault

# Generate the OIDC client/cookie secrets ONCE and keep them on re-run, so the
# kagent KeycloakOIDCClient and oauth2-proxy always resolve to matching values.
seed_if_absent() { seed_vault_key "$NAMESPACE" kagent-local-vault "$1" "$2"; }

PLACEHOLDER="unset-export-OPENAI_API_KEY-and-rerun-deploy-kagent"
for key in ANTHROPIC_API_KEY OPENAI_API_KEY; do
  [[ -n "${!key:-}" ]] || continue
  echo "==> Seeding $key in kagent-local-vault..."
  replace_vault_key "$NAMESPACE" kagent-local-vault "$key" "${!key}"
done
# A placeholder keeps the OpenAI ExternalSecrets (kagent, agentgateway LLM
# egress) syncing, so the kagent tier still starts. It never replaces a key that is there
# or was restored from a saved local vault. The ExternalSecret of the Claude key needs none.
seed_if_absent OPENAI_API_KEY "$PLACEHOLDER"
missing=()
for key in ANTHROPIC_API_KEY OPENAI_API_KEY; do
  case "$(kubectl -n "$NAMESPACE" get secret kagent-local-vault -o "jsonpath={.data.$key}" | base64 -d)" in
    "" | "$PLACEHOLDER") missing+=("$key") ;;
  esac
done
if [[ ${#missing[@]} -gt 0 ]]; then
  without_model_keys "${missing[@]}"
  echo "  To add a key: export it and run this script again."
fi

echo "==> Ensuring kagent OIDC client/cookie secrets (generated once)..."
seed_if_absent kagent-oidc-client-secret "$(openssl rand -hex 32)"
# oauth2-proxy reads the cookie secret as raw bytes and requires exactly 16, 24,
# or 32 bytes. hex(16) = 32 ASCII chars = 32 bytes (a base64(32) value is 44
# chars/bytes and is rejected).
seed_if_absent kagent-oidc-cookie-secret "$(openssl rand -hex 16)"

# kagent 1.0 database logins (owner + readwrite), generated ONCE: the
# kagent-db-setup Sync-hook Job applies them to the logins and ESO renders the
# controller's connection strings from the same entries. Hex keeps them URL-safe.
echo "==> Ensuring kagent database login passwords (generated once)..."
seed_if_absent kagent-db-owner-password "$(openssl rand -hex 32)"
seed_if_absent kagent-db-readwrite-password "$(openssl rand -hex 32)"

# The ExternalSecrets read the vault every 15 minutes. Now, if they are there already:
for secret in kagent-anthropic kagent-openai; do
  kubectl -n "$NAMESPACE" annotate externalsecret "$secret" force-sync="$(date +%s)" --overwrite >/dev/null 2>&1 || true
done

echo "Done. kagent-local-vault seeded; Argo CD manages kagent (namespace/RBAC are GitOps prereqs; image pull auth is node-level)."
echo "Install/observe: scripts/bootstrap/deploy-argo-cd.sh $ENVIRONMENT"
