#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# oauth-smoke-test.sh — end-to-end test of the Kafka OAUTHBEARER listener.
#
# Materialises the two runtime values client-oauth.properties needs — a PKCS12
# truststore trusting the Strimzi cluster CA (broker TLS) + the kgateway cert
# (token-endpoint TLS), and the kafka-app client secret — then produces and
# consumes against kafka-oauth.<domain>:9095 using the Strimzi Kafka image (it
# bundles the strimzi-kafka-oauth client callback handler on its classpath).
#
# Requires: kubectl (kind context), docker, openssl. Run from the host.
# Usage: ./oauth-smoke-test.sh
#        GATEWAY_IP=<kind host LAN IP> ./oauth-smoke-test.sh   # kind running on another machine
# ---------------------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config_kind}"
GATEWAY_IP="${GATEWAY_IP:-127.0.0.1}"
WORK="/tmp/kafka-oauth"
# shellcheck source=SCRIPTDIR/../../../../scripts/lib/settings.sh
. "$SCRIPT_DIR/../../../../scripts/lib/settings.sh"
DOMAIN="$(setting domain)"
IMAGE="$(setting registry)/strimzi-kafka:1.1.0-kafka-4.3.0"
TOPIC="app-events"
GROUP="app-smoke-test"          # must match the kafka-app KafkaUser group ACL prefix `app-`
TRUST_PW="changeit"

command -v kubectl >/dev/null || { echo "kubectl required"; exit 1; }
command -v docker  >/dev/null || { echo "docker required";  exit 1; }
kubectl cluster-info >/dev/null 2>&1 || { echo "cluster unreachable (KUBECONFIG=$KUBECONFIG)"; exit 1; }

mkdir -p "$WORK"

echo "==> Extracting Strimzi cluster CA (broker TLS)..."
kubectl get secret kafka-cluster-ca-cert -n kafka -o jsonpath='{.data.ca\.crt}' | base64 -d > "$WORK/kafka-ca.crt"

echo "==> Fetching kgateway cert for iam.$DOMAIN (token-endpoint TLS)..."
openssl s_client -connect "$GATEWAY_IP:443" -servername "iam.$DOMAIN" </dev/null 2>/dev/null \
  | openssl x509 > "$WORK/gateway.crt"

echo "==> Building PKCS12 truststore ($WORK/truststore.p12) via the Kafka image's keytool..."
rm -f "$WORK/truststore.p12"
# keytool isn't required on the host — reuse the JRE inside the Kafka image.
# -u runs as the host user so the file is writable in the mounted dir.
kt() { docker run --rm -u "$(id -u):$(id -g)" -v "$WORK:/work" --entrypoint keytool "$IMAGE" "$@"; }
kt -importcert -noprompt -alias kafka-cluster-ca -file /work/kafka-ca.crt \
  -keystore /work/truststore.p12 -storetype PKCS12 -storepass "$TRUST_PW"
kt -importcert -noprompt -alias kgateway -file /work/gateway.crt \
  -keystore /work/truststore.p12 -storetype PKCS12 -storepass "$TRUST_PW"

echo "==> Reading kafka-app client secret..."
CLIENT_SECRET="$(kubectl get secret kafka-app-oidc-client -n keycloak -o jsonpath='{.data.client-secret}' | base64 -d)"
[[ -n "$CLIENT_SECRET" ]] || { echo "kafka-app-oidc-client secret empty/not found"; exit 1; }

echo "==> Rendering $WORK/client-oauth.properties..."
fill "$SCRIPT_DIR/client-oauth.properties" | sed -e "s|REPLACE_WITH_kafka-app_CLIENT_SECRET|${CLIENT_SECRET}|" \
    -e "s|/tmp/kafka-oauth/truststore.p12|/work/truststore.p12|g" \
    > "$WORK/client-oauth.properties"

# --add-host maps the gateway hostnames to GATEWAY_IP inside the container (with
# --network host, 127.0.0.1 is the host's loopback where kgateway publishes the
# :9095 and :443 hostPorts).
HOSTS=(--add-host "iam.$DOMAIN:$GATEWAY_IP"
       --add-host "kafka-oauth.$DOMAIN:$GATEWAY_IP"
       --add-host "kafka-oauth-broker-0.$DOMAIN:$GATEWAY_IP"
       --add-host "kafka-oauth-broker-1.$DOMAIN:$GATEWAY_IP"
       --add-host "kafka-oauth-broker-2.$DOMAIN:$GATEWAY_IP")

# This run's own messages: older ones in the topic prove nothing.
RUN="oauth-$(date +%s)-$$"
echo "==> Producing 3 messages to '$TOPIC' ($RUN)..."
printf '%s\n' "$RUN-1" "$RUN-2" "$RUN-3" | \
  docker run --rm -i --network host "${HOSTS[@]}" -v "$WORK:/work" \
    --entrypoint /opt/kafka/bin/kafka-console-producer.sh "$IMAGE" \
    --bootstrap-server "kafka-oauth.$DOMAIN:9095" --topic "$TOPIC" \
    --producer.config /work/client-oauth.properties

# The consumer reads until 20 s pass without a message. Its exit code doesn't tell
# whether it read anything, so look for the messages.
echo "==> Consuming from '$TOPIC' (group '$GROUP')..."
CONSUMED="$(docker run --rm -i --network host "${HOSTS[@]}" -v "$WORK:/work" \
  --entrypoint /opt/kafka/bin/kafka-console-consumer.sh "$IMAGE" \
  --bootstrap-server "kafka-oauth.$DOMAIN:9095" --topic "$TOPIC" --group "$GROUP" \
  --from-beginning --timeout-ms 20000 \
  --consumer.config /work/client-oauth.properties)" || true
grep -F "$RUN-" <<<"$CONSUMED" || true
READ="$(grep -cxE "$RUN-[123]" <<<"$CONSUMED" || true)"
(( READ >= 3 )) || { echo "Error: read $READ of the 3 messages back." >&2; exit 1; }

echo "==> OAuth smoke test complete."
