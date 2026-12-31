#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Install what has to be in an EKS cluster before Argo CD: the way in from the internet, with DNS and a
# certificate. The EKS analog of kind/scripts/deploy-kgateway.sh. Run it again at any time: it changes only what
# differs.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/aws/deploy-prereqs.sh [dev]             # everything, in this order (about 6 minutes)
#   scripts/aws/deploy-prereqs.sh [dev] <part>...   # only these parts
#
#   kgateway        the Gateway API CRDs and kgateway, in the versions that kind has
#   load-balancer   the AWS Load Balancer Controller, of the same release as its IAM policy in Terraform
#   dns             ExternalDNS, only for the zone of the domain
#   certificate     cert-manager, and a Let's Encrypt certificate for *.<domain>
#   gateway         the Gateway `platform-gateway`. From here on there is a load balancer, which costs money
#
# Its files are in infrastructure/environments/<env>/prereqs/. After it: scripts/aws/prereqs-test.sh
#
# cert-manager is also a product that Argo CD deploys. This installs the same chart with the same values, so
# Argo CD takes it over, and from then on this script leaves it alone.
#
# The certificate is saved in TLS_DIR (default: ~/.local/state/karchistrate/tls) and used again for the next
# cluster: Let's Encrypt gives out only 5 identical ones a week.
#
# TEST_ON_KIND=1 KUBECONFIG=<file>: try it on a kind cluster, without the parts that need AWS and with a
# self-signed certificate.
# ---------------------------------------------------------------------------
set -euo pipefail
ALL=(kgateway load-balancer dns certificate gateway)
ENVIRONMENT=dev PARTS=()
for arg in "$@"; do
  case "$arg" in
    dev | prod) ENVIRONMENT="$arg" ;;
    kgateway | load-balancer | dns | certificate | gateway) PARTS+=("$arg") ;;
    *) sed -n '/^# Usage:/,/^# ----/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2 ;;
  esac
done
[[ ${#PARTS[@]} -gt 0 ]] || PARTS=("${ALL[@]}")
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh" "$ENVIRONMENT"
# shellcheck source=SCRIPTDIR/../lib/gateway-versions.sh
source "$ROOT/scripts/lib/gateway-versions.sh"
command -v helm >/dev/null || die "helm is required"
FILES="$ROOT/infrastructure/environments/$ENVIRONMENT/prereqs"
[[ -d "$FILES" ]] || die "$ENVIRONMENT has no $FILES yet"
KIND="${TEST_ON_KIND:-}"
[[ -n "$KIND" ]] || export KUBECONFIG="$EKS_KUBECONFIG"
[[ -f "${KUBECONFIG:-}" ]] || die "no kubeconfig ${KUBECONFIG:-}. scripts/aws/up.sh writes it"
k() { "$KUBECTL" "$@"; }
k version >/dev/null || die "the cluster doesn't answer"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

TLS_DIR="${TLS_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/karchistrate/tls}"
SAVED_CERTIFICATE="$TLS_DIR/$NAME-public-tls-secret.json"
EXTERNAL_DNS_CHART=1.24.0
# The controller may need permissions that the policy of another release doesn't have.
policy=("$ROOT"/infrastructure/terraform/modules/platform/policies/aws-load-balancer-controller-v*.json)
[[ ${#policy[@]} == 1 && -f "${policy[0]}" ]] || die "expected exactly one policy of the load balancer controller"
LOAD_BALANCER_CONTROLLER="$(basename "${policy[0]}" .json)"; LOAD_BALANCER_CONTROLLER="${LOAD_BALANCER_CONTROLLER##*-v}"

rolled_out() { k -n "$1" rollout status "$2" --timeout=300s; }
# certificate_in <file with a Secret>: the certificate, if it is for our domain and valid for another week.
certificate_in() {
  local certificate
  certificate="$(jq -r '.data["tls.crt"] // ""' "$1" 2>/dev/null | base64 -d 2>/dev/null)" || return 1
  openssl x509 -noout -text <<<"$certificate" 2>/dev/null | grep -F "DNS:*.$DOMAIN" >/dev/null || return 1
  openssl x509 -noout -checkend $((7 * 86400)) <<<"$certificate" >/dev/null || return 1
  echo "$certificate"
}

deploy_kgateway() {
  k apply --server-side -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/$GATEWAY_API_VERSION/experimental-install.yaml" >/dev/null
  local chart
  for chart in kgateway-crds kgateway; do
    helm upgrade --install "$chart" "oci://cr.kgateway.dev/kgateway-dev/charts/$chart" --version "$KGATEWAY_VERSION" \
      --namespace kgateway-system --create-namespace --wait --timeout 5m >/dev/null
  done
  k apply --server-side --force-conflicts -f "$ROOT/kind/scripts/gatewayclass-kgateway.yaml"
  echo "Gateway API $GATEWAY_API_VERSION, kgateway $KGATEWAY_VERSION"
}

deploy_load_balancer() {
  fill "$FILES/load-balancer-controller-values.yaml" >"$TMP/load-balancer.yaml"
  helm upgrade --install aws-load-balancer-controller aws-load-balancer-controller --repo https://aws.github.io/eks-charts \
    --version "$LOAD_BALANCER_CONTROLLER" --namespace kube-system -f "$TMP/load-balancer.yaml" --wait --timeout 5m >/dev/null
  rolled_out kube-system deployment/aws-load-balancer-controller
  echo "AWS Load Balancer Controller $LOAD_BALANCER_CONTROLLER"
}

deploy_dns() {
  fill "$FILES/external-dns-values.yaml" >"$TMP/dns.yaml"
  helm upgrade --install external-dns external-dns --repo https://kubernetes-sigs.github.io/external-dns/ \
    --version "$EXTERNAL_DNS_CHART" --namespace external-dns --create-namespace -f "$TMP/dns.yaml" --wait --timeout 5m >/dev/null
  rolled_out external-dns deployment/external-dns
  echo "ExternalDNS, chart $EXTERNAL_DNS_CHART, for $DOMAIN"
}

deploy_certificate() {
  local values="$ROOT/infrastructure/environments/$ENVIRONMENT/cert-manager" i
  if [[ "$(k -n cert-manager get deployment cert-manager --ignore-not-found -o json | jq -r '.metadata.annotations["argocd.argoproj.io/tracking-id"] // ""')" ]]; then
    echo "Argo CD manages cert-manager: left as it is"
  else
    k apply --server-side --field-manager=argocd-controller --force-conflicts -f "$values/manifests/prereq/namespaces.yaml" >/dev/null
    fill "$values/cert-manager-values.yaml" >"$TMP/cert-manager.yaml"
    # Not a Helm release, and with the field manager of Argo CD, so nothing of this is left over once Argo CD has it.
    helm template cert-manager "$ROOT/infrastructure/charts/cert-manager" --namespace cert-manager --no-hooks -f "$TMP/cert-manager.yaml" \
      | k apply --server-side --field-manager=argocd-controller --force-conflicts -f - >/dev/null
  fi
  for i in cert-manager cert-manager-cainjector cert-manager-webhook; do rolled_out cert-manager "deployment/$i"; done

  k create namespace kgateway-system --dry-run=client -o yaml | k apply --server-side -f - >/dev/null
  if [[ -z "$KIND" ]] && ! k -n kgateway-system get secret platform-tls >/dev/null 2>&1 && certificate_in "$SAVED_CERTIFICATE" >/dev/null; then
    k apply --server-side -f "$SAVED_CERTIFICATE" >/dev/null
    echo "Using the certificate saved in $SAVED_CERTIFICATE"
  fi
  fill "$FILES/public-tls.yaml" >"$TMP/tls.yaml"
  [[ -z "$KIND" ]] || yq -i '(select(.kind == "ClusterIssuer") | .spec) = {"selfSigned": {}}' "$TMP/tls.yaml"
  # The webhook can be Available a few seconds before it answers.
  for ((i = 1; ; i++)); do
    k apply --server-side -f "$TMP/tls.yaml" && break
    [[ $i -lt 6 ]] || die "cert-manager's webhook doesn't answer"
    sleep 10
  done
  echo "Waiting for the certificate (a new one takes 1 to 3 minutes)"
  if ! k -n kgateway-system wait certificate/platform-tls --for=condition=Ready --timeout=600s; then
    k -n kgateway-system get certificaterequests,orders,challenges -o wide >&2 || true
    k -n kgateway-system describe challenges >&2 || true
    die "no certificate"
  fi
  [[ -z "$KIND" ]] || return 0
  k -n kgateway-system get secret platform-tls -o json >"$TMP/secret.json" # TMP is readable only by us
  certificate_in "$TMP/secret.json" | openssl x509 -noout -subject -issuer -enddate -ext subjectAltName
  mkdir -p "$TLS_DIR"; chmod 700 "$TLS_DIR"
  (umask 077; jq '{apiVersion, kind, type, data, metadata: {name: .metadata.name, namespace: .metadata.namespace,
    labels: .metadata.labels, annotations: .metadata.annotations}}' "$TMP/secret.json" >"$SAVED_CERTIFICATE")
  echo "Saved for the next cluster: $SAVED_CERTIFICATE"
}

deploy_gateway() {
  local i host="" state=""
  fill "$FILES/gateway.yaml" | k apply --server-side --force-conflicts -f -
  k -n kgateway-system wait gateway/platform-gateway --for=condition=Accepted --timeout=120s
  for ((i = 0; i < 30; i++)); do k -n kgateway-system get deployment platform-gateway >/dev/null 2>&1 && break; sleep 2; done
  rolled_out kgateway-system deployment/platform-gateway
  [[ -z "$KIND" ]] || return 0
  echo "Waiting for the load balancer (a new one takes about 3 minutes)"
  for ((i = 0; i < 60; i++)); do
    host="$(k -n kgateway-system get service platform-gateway -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')"
    [[ -z "$host" ]] || state="$(aws elbv2 describe-load-balancers --names "$NAME" --query 'LoadBalancers[0].State.Code' --output text)"
    [[ "$state" != active ]] || break
    sleep 10
  done
  [[ "$state" == active ]] || { k -n kgateway-system describe service platform-gateway | tail -15 >&2; die "no load balancer after 10 minutes"; }
  k -n kgateway-system wait gateway/platform-gateway --for=condition=Programmed --timeout=120s
  echo "Load balancer: $host"
}

echo "Cluster: $(k config current-context), domain $DOMAIN"
for part in "${PARTS[@]}"; do
  if [[ -n "$KIND" && "$part" =~ ^(load-balancer|dns)$ ]]; then step "$part: skipped, it needs AWS"; continue; fi
  step "$part"
  "deploy_${part//-/_}"
done
echo; echo "Done."
