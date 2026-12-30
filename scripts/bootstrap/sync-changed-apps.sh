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
#
# A product that left the selection is deleted with its data, so Argo CD waits until
# somebody confirms it (Prune=confirm). This says so, and waits too.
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
quiet=0 told="" stuck=0
while ((quiet < 3)); do
  if ((SECONDS >= DEADLINE)); then
    echo "Error: not all Applications have the new settings yet: kubectl -n argocd get applications" >&2
    kubectl -n argocd get applications.argoproj.io "$ROOT" -o json | jq -r '.status.conditions[]? | "  \(.type): \(.message)"' >&2
    exit 1
  fi
  sleep 5
  # Without those that are being deleted: the root asks again until they are gone.
  doomed="$(kubectl -n argocd get applications.argoproj.io,applicationsets.argoproj.io -o json | jq -r --arg root "$ROOT" '
    [.items[] | select(.kind == "ApplicationSet" and .metadata.deletionTimestamp == null) | .metadata.name] as $there
    | .items[] | select(.kind == "Application" and .metadata.name == $root)
    | select(.status.operationState | .phase == "Running" and (.message // "" | contains("pruning confirmation")))
    | [.status.resources[]? | select(.requiresPruning) | .name | select(IN($there[]))] | join(" ")')"
  if [[ -n "$doomed" && "$doomed" != "$told" ]]; then
    told="$doomed"
    cat <<MSG
    WAITING FOR YOU: this selection deletes these products WITH THEIR DATA: $doomed
      to delete them: kubectl -n argocd annotate --overwrite applications.argoproj.io $ROOT \\
                        argocd.argoproj.io/deletion-approved="\$(date -u +%FT%TZ)"
      to keep them:   put them back into the selection, stop this sync, and run deploy-argo-cd.sh again:
                      kubectl -n argocd patch applications.argoproj.io $ROOT --type merge \\
                        -p '{"status":{"operationState":{"phase":"Terminating"}}}'
      Until then the root Application deploys nothing else.
MSG
  fi
  # busy: an Application that isn't compared with its spec yet, is syncing, or is being deleted: a sync would
  # create again what is deleted.
  # next: of what became OutOfSync, the lowest wave of each product, once all before it is done and healthy.
  state="$(apps | jq -c --arg root "$ROOT" --argjson before "$BEFORE" '
    def busy: (if .spec.sources then .status.sync.comparedTo.sources != .spec.sources
        else .status.sync.comparedTo.source != .spec.source end) or .operation != null or .status.operationState.phase == "Running"
      or .metadata.deletionTimestamp != null;
    [.items[] | {name: .metadata.name, set: (.metadata.ownerReferences[0].name // ""), busy: busy,
        wave: (.metadata.annotations["argocd.argoproj.io/sync-wave"] // "0" | tonumber),
        failed: (.status.operationState.phase | IN("Failed", "Error")),
        status: .status.sync.status, changed: (.status.sync.status == "OutOfSync"), healthy: (.status.health.status == "Healthy"),
        options: (.spec.syncPolicy.syncOptions // []), prune: (.spec.syncPolicy.automated.prune // false)}]
    | map(select(.name == $root or ((.set | startswith($root | rtrimstr("applicationsets")))
        and (.name as $name | $before | index($name) | not)))) as $apps
    | {done: all($apps[]; (.busy or .changed or (.name == $root and .status != "Synced")) | not),
       stuck: [$apps[] | select(.name == $root and .changed and .failed and (.busy | not))],
       next: [$apps | map(select(.name != $root)) | group_by(.set)[] | select(all(.[]; .busy | not))
         | (map(select(.changed) | .wave) | min) as $wave
         | select(all(.[]; .healthy or .wave >= $wave)) | .[] | select(.changed and .wave == $wave)]}')"
  # Argo CD doesn't repeat a sync of the root that failed or was stopped, unless something has changed since.
  if jq -e '.stuck == []' <<<"$state" >/dev/null; then stuck=0; else stuck=$((stuck + 1)); fi
  if ((stuck < 2)); then state="$(jq -c '.stuck = []' <<<"$state")"; else stuck=0; fi
  while read -r app; do
    name="$(jq -r .name <<<"$app")"
    echo "    syncing $name"
    kubectl -n argocd patch applications.argoproj.io "$name" --type merge -p "$(jq -c \
      '{operation: {initiatedBy: {username: "sync-changed-apps.sh"}, sync: {prune: .prune, syncOptions: .options}}}' <<<"$app")" >/dev/null
  done < <(jq -c '.stuck[], .next[]' <<<"$state")
  if jq -e .done <<<"$state" >/dev/null; then quiet=$((quiet + 1)); else quiet=0; fi
done
echo "    every Application has them."
