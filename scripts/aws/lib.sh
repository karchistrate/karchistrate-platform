#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# What the scripts of this folder share. Source it with the environment: source lib.sh dev
#
# They work on one installation, the one in SETTINGS_FILE (docs/adr/0013), and stop if the
# sign-in belongs to another AWS account than the one in that file.
#
#   SETTINGS_FILE   default: infrastructure/environments/<env>/settings.yaml, which has a made-up account
#   AWS_PROFILE     default: the installation's name prefix, e.g. karchistrate-dev
#   KUBECTL         default: kubectl. It has to be within one minor version of the cluster
# ---------------------------------------------------------------------------
# shellcheck disable=SC2034 # used by the scripts that source this
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENVIRONMENT="$1"
die() { echo "Error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

[[ "$ENVIRONMENT" =~ ^(dev|prod)$ ]] || die "the environment is dev or prod, not '$ENVIRONMENT'"
for bin in aws jq yq terraform; do command -v "$bin" >/dev/null || die "$bin is required"; done

SETTINGS_FILE="$(realpath "${SETTINGS_FILE:-$ROOT/infrastructure/environments/$ENVIRONMENT/settings.yaml}")"
export SETTINGS_FILE
# shellcheck source=SCRIPTDIR/../lib/settings.sh
source "$ROOT/scripts/lib/settings.sh"
NAME="$(setting namePrefix)" # of the cluster too
REGION="$(setting aws.region)"
ACCOUNT="$(setting aws.accountId)"
DOMAIN="$(setting domain)"
STATE_BUCKET="$NAME-terraform-state"
TERRAFORM_DIR="$ROOT/infrastructure/terraform/environments/$ENVIRONMENT"
KUBECTL="${KUBECTL:-kubectl}"
# A file of its own: the kind clusters and ~/.kube/config stay as they are.
EKS_KUBECONFIG="$HOME/.kube/config-eks-$NAME"

# Only the profile counts, not keys that happen to be in the shell.
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
export AWS_PROFILE="${AWS_PROFILE:-$NAME}" AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION" AWS_PAGER=""
signed_in="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)" \
  || die "no valid sign-in. Run: aws sso login --profile $AWS_PROFILE --use-device-code"
[[ "$signed_in" == "$ACCOUNT" ]] || die "the profile $AWS_PROFILE is of another AWS account than $SETTINGS_FILE"

export TF_IN_AUTOMATION=1 TF_VAR_settings_file="$SETTINGS_FILE"
tf() { terraform -chdir="$TERRAFORM_DIR" "$@"; }
tf_init() { tf init -input=false -reconfigure -backend-config="bucket=$STATE_BUCKET" -backend-config="region=$REGION" >/dev/null; }

# state_bucket_exists: false only if it doesn't exist. Somebody else's bucket is an error.
state_bucket_exists() {
  local answer
  answer="$(aws s3api head-bucket --bucket "$STATE_BUCKET" --expected-bucket-owner "$ACCOUNT" 2>&1)" && return 0
  [[ "$answer" == *"(404)"* ]] || die "can't use the state bucket $STATE_BUCKET: $answer"
  return 1
}

# The products that Argo CD will deploy, with everything they need, as a JSON list.
products() {
  "$ROOT/scripts/staging/render-apps.sh" sets "$ENVIRONMENT" "$SETTINGS_FILE" \
    | yq ea -o json -I0 '[select(.kind == "ApplicationSet") | .metadata.name | sub("^'"$ENVIRONMENT"'-", "")]'
}

# The DNS zone of the domain, made by hand (D.0).
zone_id() {
  local id
  id="$(aws route53 list-hosted-zones --output json \
    | jq -r --arg name "$DOMAIN." '.HostedZones[] | select(.Name == $name and (.Config.PrivateZone | not)) | .Id')" || return 1
  [[ "$id" == /hostedzone/* ]] || { echo "the zone $DOMAIN doesn't exist" >&2; return 1; }
  echo "${id#/hostedzone/}"
}

# made_dns_records <zone>: the records in the zone that this installation's cluster made, as a JSON list: ExternalDNS's,
# which a TXT record with our name marks as ours, and what an interrupted certificate order left.
made_dns_records() {
  aws route53 list-resource-record-sets --hosted-zone-id "$1" --output json | jq -c --arg owner "$NAME" --arg domain "$DOMAIN" '
    .ResourceRecordSets as $all
    | [$all[] | select(.Type == "TXT" and any(.ResourceRecords[]?.Value; test("external-dns/owner=" + $owner + "[,\"]")))] as $marks
    | [$marks[].Name | sub("^(a|aaaa|cname)-"; "")] as $names
    | $marks
      + [$all[] | select((.Type | IN("A", "AAAA", "CNAME")) and (.Name | IN($names[])))]
      + [$all[] | select(.Type == "TXT" and .Name == "_acme-challenge." + $domain + ".")]'
}

# confirm <question>: only "yes" continues, or --yes on the command line.
confirm() {
  [[ -z "${YES:-}" ]] || return 0
  local answer
  read -r -p "$1 Type yes: " answer
  [[ "$answer" == yes ]] || die "stopped, nothing changed"
}
