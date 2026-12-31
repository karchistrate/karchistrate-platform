#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Create or delete one person's user in the Keycloak realm `platform`. dev and prod have none:
# their realm import has no users, because Git must not have people or passwords.
#
# Usage:
#   scripts/keycloak/user.sh create [dev|prod|kind] [<option>...]   # asks for what is missing
#   scripts/keycloak/user.sh delete [dev|prod|kind] --username <name>
#
#   --username, --email, --first, --last <value>
#   --groups <a,b>      default: argocd-admins,kagent-users. What each group grants:
#                       infrastructure/IDENTITIES.md §3
#   --password-stdin    read the password from stdin, for scripts. Otherwise it is asked for twice,
#                       and what you type isn't shown
#
# Run create again to set a new password or to add groups. The password goes to Keycloak through stdin: it is
# never in a file, in the output, or on a command line, where other processes could see it.
#
# Env: SETTINGS_FILE and KUBECONFIG as for scripts/bootstrap/deploy-argo-cd.sh.
#      KC_EXEC   how to run a command next to Keycloak, for tests: "docker exec -i <container>"
#                (then KC_ADMIN_USER and KC_ADMIN_PASSWORD too)
# ---------------------------------------------------------------------------
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
usage() { sed -n '/^# Usage:/,/^# Env:/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
ACTION="${1:-}"; [[ "$ACTION" == create || "$ACTION" == delete ]] || usage; shift
ENVIRONMENT=dev USERNAME="" EMAIL="" FIRST="" LAST="" GROUP_NAMES=argocd-admins,kagent-users PASSWORD_STDIN=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    dev | prod | kind) ENVIRONMENT="$1" ;;
    --password-stdin) PASSWORD_STDIN=1 ;;
    --username | --email | --first | --last | --groups)
      [[ $# -ge 2 ]] || usage
      case "$1" in --username) USERNAME="$2" ;; --email) EMAIL="$2" ;; --first) FIRST="$2" ;; --last) LAST="$2" ;; --groups) GROUP_NAMES="$2" ;; esac
      shift ;;
    *) usage ;;
  esac
  shift
done
command -v jq >/dev/null || die "jq is required"
REALM=platform
CONFIG="/tmp/kcadm-user-$$.config" # in the pod, deleted at the end

if [[ -n "${KC_EXEC:-}" ]]; then
  read -r -a RUN <<<"$KC_EXEC"
else
  command -v kubectl >/dev/null || die "kubectl is required"
  # shellcheck source=SCRIPTDIR/../lib/settings.sh
  source "$(dirname "${BASH_SOURCE[0]}")/../lib/settings.sh"
  if [[ "$ENVIRONMENT" != kind ]]; then
    SETTINGS_ENVIRONMENT="$ENVIRONMENT" eks_cluster || exit 1
  elif [[ -z "${KUBECONFIG:-}" && -f "$HOME/.kube/config_kind" ]]; then
    export KUBECONFIG="$HOME/.kube/config_kind"
  fi
  pod="$(kubectl -n keycloak get pods -l app.kubernetes.io/name=keycloak -o json \
    | jq -r '[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))][0].metadata.name // ""')"
  [[ -n "$pod" ]] || die "no Keycloak pod is ready (KUBECONFIG=${KUBECONFIG:-default})"
  RUN=(kubectl -n keycloak exec -i "$pod" --)
  secret() { kubectl -n keycloak get secret keycloak-bootstrap-admin -o json | jq -r --arg key "$1" '.data[$key] | @base64d'; }
  KC_ADMIN_USER="$(secret username)" KC_ADMIN_PASSWORD="$(secret password)"
fi
trap '"${RUN[@]}" rm -f "$CONFIG" </dev/null >/dev/null 2>&1 || true' EXIT
# kc <argument...>: kcadm. What it writes to stderr is shown only if it fails.
kc() {
  local log status=0
  log="$(mktemp)"
  "${RUN[@]}" /opt/keycloak/bin/kcadm.sh "$@" --config "$CONFIG" 2>"$log" || status=$?
  [[ "$status" == 0 ]] || cat "$log" >&2
  rm -f "$log"
  return "$status"
}
# kcadm takes the password from this variable, so that it isn't an argument.
# shellcheck disable=SC2016 # for the shell in the pod
printf '%s\n' "$KC_ADMIN_PASSWORD" | "${RUN[@]}" bash -c 'IFS= read -r KC_CLI_PASSWORD; export KC_CLI_PASSWORD
  /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master --user "$1" --config "$2" 2>&1' \
  _ "$KC_ADMIN_USER" "$CONFIG" >/dev/null || die "can't sign in to Keycloak as its admin"

user_id() { kc get users -r "$REALM" -q "username=$USERNAME" -q exact=true --fields id,username </dev/null | jq -r '.[0].id // ""'; }
ask() { local answer; [[ -t 0 ]] || die "$1 is missing"; read -r -p "$1: " answer; [[ -n "$answer" ]] || die "$1 is missing"; printf '%s' "$answer"; }

[[ -n "$USERNAME" ]] || USERNAME="$(ask Username)"
USERNAME="${USERNAME,,}" # as Keycloak stores it
[[ "$USERNAME" =~ ^[a-z0-9._@-]+$ ]] || die "a username has only letters, digits and . _ @ -"
id="$(user_id)"
if [[ "$ACTION" == delete ]]; then
  if [[ -z "$id" ]]; then echo "There is no user $USERNAME."; exit 0; fi
  kc delete "users/$id" -r "$REALM" </dev/null
  echo "Deleted the user $USERNAME."; exit 0
fi

# Every group has to be there before anything changes.
groups="$(kc get groups -r "$REALM" --fields id,name </dev/null)"
group_ids=()
IFS=, read -r -a names <<<"$GROUP_NAMES"
for name in "${names[@]}"; do
  group_id="$(jq -r --arg name "$name" '.[] | select(.name == $name) | .id' <<<"$groups")"
  [[ -n "$group_id" ]] || die "there is no group $name in the realm. infrastructure/IDENTITIES.md §3 lists them"
  group_ids+=("$group_id")
done

# Without a name and an address Keycloak asks for them at the first sign-in.
if [[ -z "$id" ]]; then
  [[ -n "$EMAIL" ]] || EMAIL="$(ask Email)"
  [[ -n "$FIRST" ]] || FIRST="$(ask "First name")"
  [[ -n "$LAST" ]] || LAST="$(ask "Last name")"
fi
if [[ -n "$PASSWORD_STDIN" ]]; then
  IFS= read -r password || [[ -n "$password" ]] || die "no password on stdin"
else
  [[ -t 0 ]] || die "run this in a terminal, or use --password-stdin"
  while :; do
    read -rs -p "Password for $USERNAME (not shown): " password; echo
    [[ ${#password} -ge 12 ]] || { echo "At least 12 characters: this address is on the internet."; continue; }
    read -rs -p "Again: " again; echo
    [[ "$password" != "$again" ]] || break
    echo "They differ. Try again."
  done
fi
[[ -n "$password" ]] || die "the password is empty"

if [[ -z "$id" ]]; then
  jq -n --arg username "$USERNAME" --arg email "$EMAIL" --arg first "$FIRST" --arg last "$LAST" \
    '{username: $username, email: $email, emailVerified: true, firstName: $first, lastName: $last, enabled: true}' \
    | kc create users -r "$REALM" -f - >/dev/null
  id="$(user_id)"
  [[ -n "$id" ]] || die "Keycloak didn't create the user"
  echo "Created the user $USERNAME."
else
  echo "The user $USERNAME exists."
fi
jq -n --rawfile password <(printf '%s' "$password") '{type: "password", temporary: false, value: $password}' \
  | kc update "users/$id/reset-password" -r "$REALM" -n -f - >/dev/null
echo "The password is set."
for i in "${!names[@]}"; do
  kc update "users/$id/groups/${group_ids[$i]}" -r "$REALM" -n -b '{}' </dev/null >/dev/null
  echo "In the group ${names[$i]}."
done
