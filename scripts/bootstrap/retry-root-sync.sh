#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Let a fix in Git reach a rollout that is stuck.
#
# The root Application waits until each ApplicationSet is healthy, and it pins the
# Applications to its own commit. When a product never gets healthy, the root keeps
# waiting on the old commit, so it doesn't deploy the commit that has the fix.
# This stops that sync, and Argo CD starts one with the newest commit by itself.
# It stops only a sync that waits for health, and only when Git has another commit.
# It deletes nothing.
#
# Usage: scripts/bootstrap/retry-root-sync.sh <kind|dev|prod>
# ---------------------------------------------------------------------------
set -euo pipefail

ENVIRONMENT="${1:-}"
[[ "$ENVIRONMENT" =~ ^(kind|dev|prod)$ && $# == 1 ]] || { sed -n '2,/^# ---.*-$/p' "$0" >&2; exit 2; }
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "$ENVIRONMENT" != kind ]]; then
  # shellcheck source=SCRIPTDIR/../lib/settings.sh
  source "$SCRIPT_DIR/../lib/settings.sh"
  SETTINGS_ENVIRONMENT="$ENVIRONMENT" eks_cluster || exit 1
fi
ROOT="$ENVIRONMENT-applicationsets"

root() { kubectl -n argocd get applications.argoproj.io "$ROOT" -o json; }

app="$(root)"
read -r phase deploying < <(jq -r '"\(.status.operationState.phase // "none") \(.status.operationState.operation.sync.revision // "none")"' <<<"$app")
message="$(jq -r '.status.operationState.message // ""' <<<"$app")"
if [[ "$phase" != Running || "$message" != "waiting for healthy state of "* ]]; then
  echo "Nothing to stop: $ROOT is not waiting for a product to get healthy ($phase: $message)"
  exit
fi

read -r repo branch < <(jq -r '(.spec.source // .spec.sources[0]) | "\(.repoURL) \(.targetRevision)"' <<<"$app")
newest="$(git ls-remote "$repo" "$branch" | cut -f1 | head -1)"
[[ -n "$newest" ]] || { echo "Error: can't read $branch of $repo" >&2; exit 1; }
if [[ "$newest" == "$deploying" ]]; then
  echo "Nothing to stop: $ROOT already deploys the newest commit of $branch (${newest:0:7}), and is $message"
  exit
fi

echo "==> $ROOT is on ${deploying:0:7}, $message"
echo "    Stopping this sync, so that Argo CD deploys ${newest:0:7}..."
kubectl -n argocd patch applications.argoproj.io "$ROOT" --type merge -p '{"status":{"operationState":{"phase":"Terminating"}}}' >/dev/null
kubectl -n argocd annotate --overwrite applications.argoproj.io "$ROOT" argocd.argoproj.io/refresh=hard >/dev/null
for ((i = 0; i < 24; i++)); do
  sleep 5
  now="$(root | jq -r 'select(.status.operationState.phase == "Running") | .status.operationState.operation.sync.revision // ""')"
  # It can be a commit before the newest one: Argo CD remembers for some minutes where a branch was.
  if [[ -n "$now" && "$now" != "$deploying" ]]; then
    echo "    $ROOT now deploys ${now:0:7}."
    exit
  fi
done
echo "Error: $ROOT has not started a sync with another commit yet: kubectl -n argocd get applications.argoproj.io $ROOT -o yaml" >&2
exit 1
