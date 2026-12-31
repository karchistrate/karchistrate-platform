#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Test the platform on EKS after scripts/bootstrap/deploy-argo-cd.sh, for `products: [kagent]`: that Argo CD has
# deployed everything, that people can reach it, and that an agent answers from an Agent Substrate sandbox. It makes a
# user in Keycloak for that and deletes it again, with its session. Nobody has to sign in.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/aws/platform-test.sh [dev] [--evidence <dir>]
#
#   applications   all of them are Synced and Healthy
#   pods           all run, and how many each node has of what it can have
#   addresses      Argo CD, Keycloak and kagent answer over HTTPS with a certificate that this computer trusts;
#                  the first two sign-in pages lead to Keycloak, and kagent refuses a call without a sign-in
#   agent          kagent/hello-agent answers a user of the group kagent-users, and Substrate has that session's
#                  actor. A user without the group gets no further than kagent's sign-in
#
# --evidence writes what is in the cluster into <dir>: applications, versions, pods, nodes, volumes, the agent's
# answer. Account IDs are masked, so that it can go into a public repo.
# ---------------------------------------------------------------------------
set -euo pipefail
ENVIRONMENT=dev EVIDENCE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    dev | prod) ENVIRONMENT="$1" ;;
    --evidence) [[ $# -ge 2 ]] || exit 2; EVIDENCE="$2"; shift ;;
    *) sed -n '/^# Usage:/,/^# ----/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2 ;;
  esac
  shift
done
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh" "$ENVIRONMENT"
export KUBECONFIG="$EKS_KUBECONFIG"
[[ -f "$KUBECONFIG" ]] || die "no kubeconfig $KUBECONFIG. scripts/aws/up.sh writes it"
command -v kubectl-ate >/dev/null || die "kubectl-ate is required: scripts/prereqs/install-kubectl-ate.sh"
k() { "$KUBECTL" "$@"; }
TMP="$(mktemp -d)"
AGENT=kagent/hello-agent USERNAME="platform-test-$(openssl rand -hex 3)" PASSWORD="$(openssl rand -hex 16)" MADE_USERS=()
FAILED=0
ok() { echo "  ok      $*"; }
bad() { echo "  FAILED  $*"; FAILED=1; }
check() { local what="$1"; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }
mask() { sed -E "s/$ACCOUNT/<account>/g"; }

clean() {
  local user
  for user in ${MADE_USERS[@]+"${MADE_USERS[@]}"}; do
    AGENT_USER_PASSWORD="$PASSWORD" "$ROOT/scripts/kagent/sessions-as.sh" "$user" delete >/dev/null 2>&1 || true
    "$ROOT/scripts/keycloak/user.sh" delete "$ENVIRONMENT" --username "$user" >/dev/null 2>&1 || echo "Warning: the user $user is still in Keycloak" >&2
  done
  rm -rf "$TMP"
}
trap clean EXIT

step "Applications"
k -n argocd get applications.argoproj.io -o json >"$TMP/applications.json"
jq -r '.items[] | "\(.metadata.name) \(.status.sync.status) \(.status.health.status) \((.status.sync.revision // .status.sync.revisions[0] // "")[0:8])"' \
  "$TMP/applications.json" | sort >"$TMP/applications.txt"
wrong="$(awk '!($2 == "Synced" && $3 == "Healthy")' "$TMP/applications.txt")"
if [[ -z "$wrong" ]]; then ok "all $(wc -l <"$TMP/applications.txt") are Synced and Healthy"; else bad "not Synced and Healthy:"; sed 's/^/            /' <<<"$wrong"; fi

step "Pods"
k get pods -A -o json >"$TMP/pods.json"
k get nodes -o json >"$TMP/nodes.json"
wrong="$(jq -r '.items[] | select(.status.phase != "Succeeded") | select(all(.status.conditions[]?; .type != "Ready" or .status != "True"))
  | "\(.metadata.namespace)/\(.metadata.name) \(.status.phase)"' "$TMP/pods.json")"
if [[ -z "$wrong" ]]; then ok "all are ready"; else bad "not ready:"; sed 's/^/            /' <<<"$wrong"; fi
jq -r --slurpfile pods "$TMP/pods.json" '.items[] | .metadata.name as $node
  | "          \($node): \([$pods[0].items[] | select(.spec.nodeName == $node and (.status.phase | IN("Succeeded", "Failed") | not))] | length) of \(.status.allocatable.pods) pods"' "$TMP/nodes.json"

step "Addresses"
# Without any option about the certificate: curl has to trust it as a browser does.
get() { curl -sS --max-time 20 -o /dev/null -w "$1" "$2" 2>&1; }
issuer="https://iam.$DOMAIN/realms/platform"
for name in argocd iam kagent; do
  certificate="$(openssl s_client -connect "$name.$DOMAIN:443" -servername "$name.$DOMAIN" -verify_return_error </dev/null 2>/dev/null | openssl x509 -noout -issuer 2>/dev/null)" || true
  if [[ "$(get '%{ssl_verify_result}' "https://$name.$DOMAIN/")" == 0 && -n "$certificate" ]]; then ok "https://$name.$DOMAIN has a trusted certificate ($certificate)"; else bad "https://$name.$DOMAIN: no trusted certificate"; fi
done
is() { [[ "$2" == "$1" ]] || { echo "          got: $2"; return 1; }; }
starts() { [[ "$2" == "$1"* ]] || { echo "          got: $2"; return 1; }; }
check "Argo CD answers" is 200 "$(get '%{http_code}' "https://argocd.$DOMAIN/healthz")"
check "Keycloak's realm answers with this issuer" is "$issuer" "$(curl -sS --max-time 20 "$issuer/.well-known/openid-configuration" 2>/dev/null | jq -r .issuer 2>/dev/null)"
check "Argo CD's sign-in leads to Keycloak" starts "$issuer/protocol/openid-connect/auth" "$(get '%{redirect_url}' "https://argocd.$DOMAIN/auth/login")"
check "kagent's sign-in leads to Keycloak" starts "$issuer/protocol/openid-connect/auth" "$(get '%{redirect_url}' "https://kagent.$DOMAIN/oauth2/start")"
code="$(get '%{http_code}' "https://kagent.$DOMAIN/api/agents")"
if [[ "$code" =~ ^(302|401|403)$ ]]; then ok "kagent's API refuses a call without a sign-in ($code)"; else bad "kagent's API without a sign-in: HTTP $code"; fi

step "Agent"
make_user() { # <name> <groups>
  MADE_USERS+=("$1")
  printf '%s' "$PASSWORD" | "$ROOT/scripts/keycloak/user.sh" create "$ENVIRONMENT" --username "$1" --email "$1@example.com" \
    --first Platform --last Test --groups "$2" --password-stdin >/dev/null
}
# browser_status <user>: the status of kagent's page for that user, through the load balancer, as a browser gets it.
browser_status() {
  local jar="$TMP/$1.jar" action
  action="$(curl -sSL --max-time 30 -c "$jar" -b "$jar" "https://kagent.$DOMAIN/oauth2/start?rd=%2F" | grep -o '<form[^>]*action="[^"]*"' | head -1 \
    | sed -E 's/.*action="([^"]*)".*/\1/; s/&amp;/\&/g')"
  [[ -n "$action" ]] || { echo "no sign-in form"; return; }
  curl -sSL --max-time 60 -c "$jar" -b "$jar" -o /dev/null -w '%{http_code} %{url_effective}' --data-urlencode "username=$1" \
    --data-urlencode "password=$PASSWORD" -d credentialId= "$action"
}
make_user "$USERNAME" kagent-users
make_user "$USERNAME-no" argocd-viewers
check "a user of kagent-users signs in at https://kagent.$DOMAIN" is "200 https://kagent.$DOMAIN/" "$(browser_status "$USERNAME")"
answer="$(browser_status "$USERNAME-no")"
if [[ "$answer" == 403* ]]; then ok "a user without that group is refused (403)"; else bad "a user without that group gets: $answer"; fi

ate() { k -n ate-system create token substrate-admin --audience api.ate-system.svc --duration 10m | kubectl-ate --token-file - "$@"; }
question="Please greet me in one short sentence that contains the word hello."
if AGENT_USER_PASSWORD="$PASSWORD" "$ROOT/scripts/kagent/invoke-agent-as.sh" "$AGENT" "$USERNAME" "$question" >"$TMP/answer.txt" 2>"$TMP/invoke.log" \
  && grep -q TASK_STATE_COMPLETED "$TMP/answer.txt" && grep -qi hello <(tail -n +2 "$TMP/answer.txt"); then
  ok "$AGENT answers:"
else
  bad "$AGENT doesn't answer:"; tail -5 "$TMP/invoke.log" | sed 's/^/            /'
fi
sed 's/^/            /' "$TMP/answer.txt"
session="$(AGENT_USER_PASSWORD="$PASSWORD" "$ROOT/scripts/kagent/sessions-as.sh" "$USERNAME" list "$AGENT" 2>/dev/null | awk 'NR == 1 { print tolower($1) }')" || session=""
if [[ -n "$session" ]] && ate get actor "session-$session" -a kagent -o json >"$TMP/actor.json" 2>"$TMP/actor.log"; then
  ok "it ran in the Substrate sandbox session-$session"
else
  bad "no Substrate sandbox for its session '${session}': $(cat "$TMP/actor.log" 2>/dev/null)"
fi

if [[ -n "$EVIDENCE" ]]; then
  step "Evidence"
  mkdir -p "$EVIDENCE"
  { echo "# name, sync, health, commit"; cat "$TMP/applications.txt"; } >"$EVIDENCE/applications.txt"
  jq -r '.items[] | "\(.metadata.namespace) \(.metadata.name) \(.status.phase) \(.spec.nodeName)"' "$TMP/pods.json" | sort >"$EVIDENCE/pods.txt"
  jq -r '[.items[] | .spec.containers[].image, .spec.initContainers[]?.image] | unique[]' "$TMP/pods.json" | mask >"$EVIDENCE/images.txt"
  { k version -o json | jq -r '"Kubernetes \(.serverVersion.gitVersion)"'
    jq -r '.items[] | "\(.metadata.name) \(.metadata.labels["node.kubernetes.io/instance-type"]) \(.metadata.labels["topology.kubernetes.io/zone"]) \(.status.nodeInfo | "\(.architecture) \(.kubeletVersion) kernel \(.kernelVersion) \(.osImage)")"' "$TMP/nodes.json"
  } >"$EVIDENCE/nodes.txt"
  k get pvc -A -o json | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name) \(.status.phase) \(.status.capacity.storage) \(.spec.storageClassName)"' >"$EVIDENCE/volumes.txt"
  { echo "> $question"; cat "$TMP/answer.txt"; echo; [[ ! -s "$TMP/actor.json" ]] || jq . "$TMP/actor.json"; } | mask >"$EVIDENCE/agent.txt"
  echo "  in $EVIDENCE"
fi
[[ "$FAILED" == 0 ]] || { echo; echo "The platform test FAILED."; exit 1; }
echo; echo "The platform test passed."
