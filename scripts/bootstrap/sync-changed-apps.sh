#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Deploy a changed setting or selection to a cluster that already runs.
#
# RollingSync syncs an Application when its Git revision changes. It doesn't when
# only its spec does (argoproj/argo-cd#30556), and that is all that a changed
# setting does: the Application would stay OutOfSync. So this syncs what became
# OutOfSync, wave by wave within each product, as RollingSync does.
#
# Usage (from deploy-argo-cd.sh):
#   sync-changed-apps.sh list                    # what is OutOfSync now, for before the change
#   sync-changed-apps.sh sync <env> <that list>  # after it. Leaves alone what was OutOfSync before
# ---------------------------------------------------------------------------
set -euo pipefail

apps() { kubectl -n argocd get applications.argoproj.io -o json; }

if [[ "${1:-}" == list ]]; then
  apps | jq -c '[.items[] | select(.status.sync.status == "OutOfSync") | .metadata.name]'
  exit
fi
[[ "${1:-}" == sync && $# == 3 ]] || { sed -n '2,/^# ---.*-$/p' "$0" >&2; exit 2; }
ROOT="$2-applicationsets"
BEFORE="$3"
DEADLINE=$((SECONDS + ${SYNC_TIMEOUT:-1800}))

echo "==> Waiting until Argo CD has the new settings, and syncing what they change..."
quiet=0
while ((quiet < 3)); do
  if ((SECONDS >= DEADLINE)); then
    echo "Error: not all Applications have the new settings yet: kubectl -n argocd get applications" >&2
    exit 1
  fi
  sleep 5
  # busy: an Application that isn't compared with its spec yet, or is syncing.
  # next: of what became OutOfSync, the lowest wave of each product, once all before it is done and healthy.
  state="$(apps | jq -c --arg root "$ROOT" --argjson before "$BEFORE" '
    def busy: (if .spec.sources then .status.sync.comparedTo.sources != .spec.sources
        else .status.sync.comparedTo.source != .spec.source end) or .operation != null or .status.operationState.phase == "Running";
    [.items[] | {name: .metadata.name, set: (.metadata.ownerReferences[0].name // ""), busy: busy,
        wave: (.metadata.annotations["argocd.argoproj.io/sync-wave"] // "0" | tonumber),
        changed: (.status.sync.status == "OutOfSync"), healthy: (.status.health.status == "Healthy"),
        options: (.spec.syncPolicy.syncOptions // []), prune: (.spec.syncPolicy.automated.prune // false)}]
    | map(select(.name == $root or (.set | startswith($root | rtrimstr("applicationsets"))))
        | select(.name as $name | $before | index($name) | not)) as $apps
    | {done: all($apps[]; (.busy or .changed) | not),
       next: [$apps | map(select(.name != $root)) | group_by(.set)[] | select(all(.[]; .busy | not))
         | (map(select(.changed) | .wave) | min) as $wave
         | select(all(.[]; .healthy or .wave >= $wave)) | .[] | select(.changed and .wave == $wave)]}')"
  while read -r app; do
    name="$(jq -r .name <<<"$app")"
    echo "    syncing $name"
    kubectl -n argocd patch applications.argoproj.io "$name" --type merge -p "$(jq -c \
      '{operation: {initiatedBy: {username: "sync-changed-apps.sh"}, sync: {prune: .prune, syncOptions: .options}}}' <<<"$app")" >/dev/null
  done < <(jq -c '.next[]' <<<"$state")
  if jq -e .done <<<"$state" >/dev/null; then quiet=$((quiet + 1)); else quiet=0; fi
done
echo "    every Application has them."
