#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Test what scripts/aws/deploy-prereqs.sh and the scripts for secrets and assets made, before Argo CD comes (about
# 5 minutes). It puts a small web server at https://test.<domain> and removes it again.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/aws/prereqs-test.sh [dev]
#
#   DNS          ExternalDNS makes a record that points to the load balancer, and deletes it with the route
#   HTTPS        this computer reaches the web server through the load balancer, and trusts the certificate
#   secrets      a pod with External Secrets' role reads every secret that the products need. No value is printed
#   gVisor       Agent Substrate's files are in S3, with the pinned checksums
# ---------------------------------------------------------------------------
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh" "${1:-dev}"
export KUBECONFIG="$EKS_KUBECONFIG"
command -v dig >/dev/null || die "dig is required"
[[ -f "$KUBECONFIG" ]] || die "no kubeconfig $KUBECONFIG. scripts/aws/up.sh writes it"
AWS_CLI_IMAGE=public.ecr.aws/aws-cli/aws-cli:2.34.0
BUSYBOX="$(setting registry)/busybox:$(yq -r '.images[] | select(.name == "busybox") | .tag' "$ROOT/infrastructure/images/opensearch/images.yaml")"
NS=prereqs-test HOST="test.$DOMAIN" ZONE="$(zone_id)"
ANSWER="prereqs-test $(openssl rand -hex 8)"
k() { "$KUBECTL" "$@"; }
FAILED=0
ok() { echo "  ok      $*"; }
bad() { echo "  FAILED  $*"; FAILED=1; }

MADE_ESO_NAMESPACE=""
clean() {
  k delete namespace "$NS" --ignore-not-found --timeout=180s >/dev/null || true
  k -n external-secrets delete pod "$NS" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  [[ -z "$MADE_ESO_NAMESPACE" ]] || k delete namespace external-secrets --ignore-not-found --timeout=60s >/dev/null || true
}
TMP="$(mktemp -d)"; trap 'clean; rm -rf "$TMP"' EXIT
clean
record() { aws route53 list-resource-record-sets --hosted-zone-id "$ZONE" --query "ResourceRecordSets[?Name=='$HOST.' && Type=='A'].AliasTarget.DNSName" --output text; }

step "Web server"
k create namespace "$NS" >/dev/null
k apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: { name: web, namespace: $NS }
spec:
  selector: { matchLabels: { app: web } }
  template:
    metadata: { labels: { app: web } }
    spec:
      terminationGracePeriodSeconds: 0
      containers:
        - name: web
          image: $BUSYBOX
          command: [sh, -c, "mkdir -p /tmp/www && echo '$ANSWER' >/tmp/www/index.html && exec httpd -f -p 8080 -h /tmp/www"]
          readinessProbe: { httpGet: { path: /, port: 8080 } }
---
apiVersion: v1
kind: Service
metadata: { name: web, namespace: $NS }
spec:
  selector: { app: web }
  ports: [{ port: 80, targetPort: 8080 }]
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: { name: web, namespace: $NS }
spec:
  parentRefs: [{ name: platform-gateway, namespace: kgateway-system, sectionName: https }]
  hostnames: ["$HOST"]
  rules: [{ backendRefs: [{ name: web, port: 80 }] }]
YAML
if k -n "$NS" rollout status deployment/web --timeout=120s >/dev/null; then ok "it runs"; else bad "it doesn't run"; k -n "$NS" get events | tail -5; fi

step "DNS"
balancer="$(aws elbv2 describe-load-balancers --names "$NAME" --query 'LoadBalancers[0].DNSName' --output text)"
target=""
for ((i = 0; i < 36; i++)); do target="$(record)"; [[ -z "$target" ]] || break; sleep 5; done
if [[ "${target,,}" == *"${balancer,,}." ]]; then ok "ExternalDNS made a record for $HOST that points to the load balancer"; else bad "the record of $HOST is '$target', the load balancer $balancer"; fi
# Not asked for earlier, or resolvers remember for 15 minutes that the name doesn't exist.
name_server="$(aws route53 get-hosted-zone --id "$ZONE" --query 'DelegationSet.NameServers[0]' --output text)"
for ((i = 0; i < 24; i++)); do [[ -z "$(dig +short "$HOST" "@$name_server")" ]] || break; sleep 5; done

step "HTTPS"
addresses="$(dig +short "$balancer")"
answer=""
for ((i = 0; i < 24; i++)); do
  # Without any option about the certificate: curl has to trust it as a browser does.
  if answer="$(curl -sS --max-time 10 -w '%{remote_ip} %{http_code}' "https://$HOST/" 2>"$TMP/curl.log")"; then
    [[ "$answer" != "$ANSWER"* ]] || break
  fi
  sleep 10
done
if [[ "$answer" == "$ANSWER"*" 200" ]]; then ok "https://$HOST answers, and curl trusts its certificate"; else bad "https://$HOST: ${answer:-$(cat "$TMP/curl.log")}"; fi
remote="$(tail -1 <<<"$answer" | cut -d' ' -f1)"
if [[ -n "$remote" ]] && grep -xF "$remote" <<<"$addresses" >/dev/null; then ok "through the load balancer: the address is one of its own"; else bad "the address $remote isn't the load balancer's: $(xargs <<<"$addresses")"; fi
certificate="$(openssl s_client -connect "$HOST:443" -servername "$HOST" </dev/null 2>/dev/null | openssl x509 -noout -issuer -enddate -ext subjectAltName 2>/dev/null)" || true
if grep "Let's Encrypt" <<<"$certificate" >/dev/null; then ok "the certificate:"; sed 's/^ */            /' <<<"$certificate"; else bad "the certificate isn't Let's Encrypt's: $certificate"; fi

step "Secrets"
if ! k get namespace external-secrets >/dev/null 2>&1; then
  MADE_ESO_NAMESPACE=1
  k create namespace external-secrets >/dev/null
  k -n external-secrets create serviceaccount external-secrets >/dev/null
fi
secrets="$(aws secretsmanager list-secrets --query "SecretList[?starts_with(Name, '$NAME/')].Name" --output text | xargs)"
k apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: { name: $NS, namespace: external-secrets }
spec:
  restartPolicy: Never
  serviceAccountName: external-secrets
  containers:
    - name: read
      image: $AWS_CLI_IMAGE
      env: [{ name: AWS_REGION, value: $REGION }]
      command:
        - sh
        - -c
        - |
          aws sts get-caller-identity --query Arn --output text | grep ':assumed-role/$NAME-external-secrets/' >/dev/null || { echo "not External Secrets' role"; exit 1; }
          [ -n "$secrets" ] || { echo "there are no secrets"; exit 1; }
          for secret in $secrets; do
            aws secretsmanager get-secret-value --secret-id "\$secret" --query SecretString --output text | grep '^{' >/dev/null || exit 1
            echo "read \$secret"
          done
YAML
if k -n external-secrets wait "pod/$NS" --for=jsonpath='{.status.phase}'=Succeeded --timeout=180s >/dev/null 2>&1; then
  ok "a pod with External Secrets' role:"; k -n external-secrets logs "$NS" | sed 's/^/            /'
else
  bad "a pod with External Secrets' role can't read them"; k -n external-secrets logs "$NS" 2>&1 | sed "s/$ACCOUNT/<account>/g" | tail -5
fi
if "$ROOT/scripts/bootstrap/seed-aws-secrets.sh" "$ENVIRONMENT" --check >/dev/null 2>&1; then ok "no key that the products read is missing"; else bad "keys are missing: scripts/bootstrap/seed-aws-secrets.sh $ENVIRONMENT --check"; fi

step "gVisor"
if "$ROOT/scripts/staging/mirror-substrate-assets.sh" "$ENVIRONMENT" --check; then ok "all there, with the pinned checksums"; else bad "see above"; fi

step "Clean up"
clean
for ((i = 0; i < 36; i++)); do target="$(record)"; [[ -n "$target" ]] || break; sleep 5; done
if [[ -z "$target" ]]; then ok "ExternalDNS deleted the record of $HOST"; else bad "the record of $HOST is still there"; fi
[[ "$FAILED" == 0 ]] || { echo; echo "The test of the prerequisites FAILED."; exit 1; }
echo; echo "The test of the prerequisites passed."
