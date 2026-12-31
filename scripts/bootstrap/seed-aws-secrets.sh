#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Create the secrets in AWS Secrets Manager that dev's or prod's products read through External Secrets.
# The EKS analog of what scripts/bootstrap/deploy-<product>.sh does on kind.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/bootstrap/seed-aws-secrets.sh [dev|prod]           # create what is missing
#   scripts/bootstrap/seed-aws-secrets.sh [dev|prod] --check   # only list what is there and what is missing
#
# It asks the ExternalSecrets of the products in the settings which keys they read, so nothing is forgotten.
#   * A key that exists is never changed. Run it again after adding a product.
#   * Passwords and client secrets are generated. No value is printed, written to a file, or put on a command
#     line, where other processes could see it.
#   * Your OpenAI API key is asked for. What you type isn't shown.
#
# It needs no cluster. AWS charges $0.40 a month for each secret, one per product (list price). They stay after
# scripts/aws/down.sh; down.sh --delete-secrets deletes them.
# ---------------------------------------------------------------------------
set -euo pipefail
ENVIRONMENT=dev CHECK=""
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    -*) sed -n '/^# Usage:/,/^# ----/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2 ;;
    *) ENVIRONMENT="$arg" ;;
  esac
done
# shellcheck source=SCRIPTDIR/../aws/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../aws/lib.sh" "$ENVIRONMENT"
command -v openssl >/dev/null || die "openssl is required"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# kind_of <secret>/<key>: how to make its value. Empty: this script doesn't know the key.
kind_of() {
  case "$1" in
    keycloak/db-username) echo "fixed keycloak" ;; # the owner in db-cluster-values.yaml
    keycloak/db-superuser-username) echo "fixed postgres" ;;
    keycloak/admin-username) echo "fixed admin" ;;
    keycloak/operator-client-id) echo "fixed keycloak-operator" ;;
    kagent/OPENAI_API_KEY) echo openai ;;
    */*cookie-secret) echo "random 16" ;; # oauth2-proxy takes 16, 24 or 32 characters
    keycloak/db-password | keycloak/db-superuser-password | keycloak/admin-password | keycloak/operator-client-secret | \
      keycloak/argocd-oidc-client-secret | kagent/oidc-client-secret | agentgateway/client-secret | \
      agentgateway/ui-oidc-client-secret | */*_PASSWORD) echo "random 32" ;; # hex, which is valid in a database URL
  esac
}

# ask_openai_key: sets VALUE. Not from the environment, so that no key gets used by accident.
ask_openai_key() {
  local code
  VALUE=""
  { exec 3<>/dev/tty; } 2>/dev/null || return 1
  while :; do
    read -rs -u 3 -p "Your OpenAI API key (not shown): " VALUE; echo >&3
    VALUE="${VALUE//[[:space:]]/}"
    [[ -n "$VALUE" ]] || { exec 3>&-; return 1; }
    # Listing the models is free.
    code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 -H @<(printf 'Authorization: Bearer %s' "$VALUE") \
      https://api.openai.com/v1/models)" || code=000
    case "$code" in
      200) echo "OpenAI accepts it." >&3; break ;;
      401) echo "OpenAI doesn't accept this key. Try again, or press Enter to stop." >&3 ;;
      *) echo "Couldn't check it with OpenAI (HTTP $code). It is stored as you typed it." >&3; break ;;
    esac
  done
  exec 3>&-
}

# Before scripts/aws/up.sh there is no cluster, and so no issuer. No secret's name depends on it.
echo "{}" >"$TMP/issuer.json"
if [[ -z "$(yq '.global.settings.aws.oidcIssuer // ""' "$SETTINGS_FILE")" ]]; then
  echo "{global: {settings: {aws: {oidcIssuer: oidc.eks.$REGION.amazonaws.com/id/NONE}}}}" >"$TMP/issuer.json"
fi
"$ROOT/scripts/staging/render-apps.sh" "$ENVIRONMENT" "$TMP/render" "$TMP/issuer.json" >/dev/null
NEEDED="$(cat "$TMP"/render/manifests/*.json | jq -r 'select(.kind == "ExternalSecret" and .spec.secretStoreRef.name == "aws-secrets-manager")
  | .spec.data[]?.remoteRef | "\(.key) \(.property)"' | sort -u)"
[[ -n "$NEEDED" ]] || die "no product reads a secret. Are there products in $SETTINGS_FILE?"
unknown=""
while read -r secret key; do
  [[ "$secret" == "$NAME/"* && -n "$(kind_of "${secret#"$NAME/"}/$key")" ]] || unknown+="  $secret: $key"$'\n'
done <<<"$NEEDED"
[[ -z "$unknown" ]] || die "this script doesn't know how to make these. Add them to kind_of():"$'\n'"$unknown"

MISSING=0
for secret in $(cut -d' ' -f1 <<<"$NEEDED" | uniq); do
  # The current value stays in this shell's memory.
  exists=1
  if ! document="$(aws secretsmanager get-secret-value --secret-id "$secret" --query SecretString --output text 2>"$TMP/error")"; then
    if grep -q "marked for deletion" "$TMP/error"; then
      die "$secret waits for its deletion. To get it back: aws secretsmanager restore-secret --secret-id $secret"
    fi
    grep -q ResourceNotFoundException "$TMP/error" || die "can't read $secret: $(sed "s/$ACCOUNT/<account>/g" "$TMP/error")"
    exists="" document="{}"
  fi
  jq -e 'type == "object"' >/dev/null 2>&1 <<<"$document" || die "$secret isn't a JSON object"
  echo "$secret"
  changed=""
  for key in $(awk -v s="$secret" '$1 == s { print $2 }' <<<"$NEEDED"); do
    if jq -e --arg key "$key" '(.[$key] // "") != ""' >/dev/null <<<"$document"; then echo "  kept       $key"; continue; fi
    if [[ -n "$CHECK" ]]; then echo "  MISSING    $key"; MISSING=1; continue; fi
    read -r kind argument <<<"$(kind_of "${secret#"$NAME/"}/$key")"
    case "$kind" in
      fixed) VALUE="$argument" ;;
      random) VALUE="$(openssl rand -hex "$argument")" ;;
      openai) ask_openai_key || { echo "  MISSING    $key: run this script in a terminal and type it there"; MISSING=1; continue; } ;;
    esac
    document="$(jq -c --arg key "$key" --rawfile value <(printf '%s' "$VALUE") '.[$key] = $value' <<<"$document")"
    VALUE="" changed=1
    echo "  created    $key"
  done
  [[ -n "$changed" ]] || continue
  if [[ -n "$exists" ]]; then
    aws secretsmanager put-secret-value --secret-id "$secret" --secret-string file:///dev/stdin >/dev/null < <(printf '%s' "$document")
  else
    aws secretsmanager create-secret --name "$secret" --description "$NAME: read by External Secrets, made by seed-aws-secrets.sh" \
      --secret-string file:///dev/stdin >/dev/null < <(printf '%s' "$document")
  fi
done
[[ "$MISSING" == 0 ]] || die "something is missing, see above"
echo "Every key that the products read is there."
