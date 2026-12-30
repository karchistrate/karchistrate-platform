#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Get a Keycloak access token for Spark Connect (OAuth 2.0 device flow).
#
# Uses the PUBLIC Keycloak client `spark-connect` (spark tier,
# environments/<env>/spark/manifests/keycloak-client.yaml). The token must carry
# the realm role `spark-connect-user` in its `groups` claim (requested via the
# microprofile-jwt scope) — kgateway rejects anything else (spark-connect/
# gateway.yaml).
#
# Usage:
#   TOKEN=$(scripts/spark/spark-connect-token.sh [issuer])   # prompts on stderr
#   pyspark --remote "sc://spark-connect.kind.karchistrate.dev:443/;use_ssl=true;token=$TOKEN"
# issuer default: https://iam.kind.karchistrate.dev/realms/platform (kind). kind uses the
# kgateway cert from the local kind CA: export GRPC_DEFAULT_SSL_ROOTS_FILE_PATH=$TLS_DIR/ca.crt
# for the gRPC client; this script passes -k (KIND ONLY) when the issuer is
# *.kind.karchistrate.dev.
# ---------------------------------------------------------------------------
set -euo pipefail

# shellcheck source=SCRIPTDIR/../lib/settings.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/settings.sh"
DOMAIN="$(setting domain)"
ISSUER="${1:-https://iam.$DOMAIN/realms/platform}"
CLIENT_ID="${SPARK_CONNECT_CLIENT_ID:-spark-connect}"
CURL=(curl -fsS)
[[ "$ISSUER" == https://*."$DOMAIN"/* ]] && CURL+=(-k)
command -v jq >/dev/null 2>&1 || { echo "Error: jq is required." >&2; exit 1; }

device="$("${CURL[@]}" -d "client_id=$CLIENT_ID" -d "scope=openid microprofile-jwt" \
  "$ISSUER/protocol/openid-connect/auth/device")"
echo "Open $(jq -r '.verification_uri_complete' <<<"$device") and sign in" >&2
echo "(code: $(jq -r '.user_code' <<<"$device"))." >&2

interval="$(jq -r '.interval // 5' <<<"$device")"
deadline=$((SECONDS + $(jq -r '.expires_in // 600' <<<"$device")))
while (( SECONDS < deadline )); do
  sleep "$interval"
  if resp="$("${CURL[@]}" -d "client_id=$CLIENT_ID" \
        -d "grant_type=urn:ietf:params:oauth:grant-type:device_code" \
        -d "device_code=$(jq -r '.device_code' <<<"$device")" \
        "$ISSUER/protocol/openid-connect/token" 2>/dev/null)"; then
    jq -r '.access_token' <<<"$resp"
    exit 0
  fi
done
echo "Error: device authorization timed out." >&2
exit 1
