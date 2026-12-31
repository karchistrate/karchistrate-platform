#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Create the AWS substrate of an environment: network, EKS, node groups, IAM roles and buckets
# (infrastructure/terraform). It costs money from then on, until scripts/aws/down.sh.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/aws/up.sh [dev|prod] --plan   # show what it would do. Changes nothing
#   scripts/aws/up.sh [dev|prod]          # show it, ask, and do it (about 15 minutes)
#   scripts/aws/up.sh [dev|prod] --yes    # without the question
#
# The first run also creates the bucket for Terraform's state, which stays after down.sh.
# At the end it writes
#   * ~/.kube/config-eks-<name prefix>, a kubeconfig of its own
#   * the outputs that products need into SETTINGS_FILE (aws.vpcId, aws.hostedZoneId, aws.oidcIssuer).
#     Review and commit them there before scripts/bootstrap/deploy-argo-cd.sh.
# Then: scripts/aws/node-test.sh
# ---------------------------------------------------------------------------
set -euo pipefail
ENVIRONMENT=dev PLAN="" YES=""
for arg in "$@"; do
  case "$arg" in
    --plan) PLAN=1 ;; --yes) YES=1 ;;
    -*) sed -n '/^# Usage:/,/^# ----/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2 ;;
    *) ENVIRONMENT="$arg" ;;
  esac
done
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh" "$ENVIRONMENT"

TF_VAR_products="$(products)"; export TF_VAR_products
echo "Settings: $SETTINGS_FILE"
echo "Cluster:  $NAME in $REGION, for $(jq -r 'join(", ")' <<<"$TF_VAR_products")"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

if state_bucket_exists; then
  tf_init
elif [[ -n "$PLAN" ]]; then
  echo "The state bucket $STATE_BUCKET doesn't exist yet. up.sh creates it first."
  # Without it there is no state, so plan from nothing, in a copy with a local backend.
  cp -R "$ROOT/infrastructure" "$TMP/infrastructure"
  TERRAFORM_DIR="$TMP/infrastructure/terraform/environments/$ENVIRONMENT"
  rm -rf "$TERRAFORM_DIR/.terraform"
  printf 'terraform {\n  backend "local" {}\n}\n' >"$TERRAFORM_DIR/backend_override.tf"
  tf init -input=false >/dev/null
else
  confirm "Create the state bucket $STATE_BUCKET?"
  remote_state=(terraform -chdir="$ROOT/infrastructure/terraform/global/remote-state")
  "${remote_state[@]}" init -input=false >/dev/null
  "${remote_state[@]}" apply -input=false -auto-approve \
    -var "account_id=$ACCOUNT" -var "region=$REGION" -var "state_bucket_name=$STATE_BUCKET"
  tf_init
fi

step "Plan"
tf plan -no-color -input=false -out="$TMP/plan" >"$TMP/plan.log" || { cat "$TMP/plan.log" >&2; exit 1; }
tf show -json "$TMP/plan" | jq -r '
  [.resource_changes[] | select(.change.actions != ["no-op"] and .change.actions != ["read"])]
  | group_by([.change.actions, .type])[] | "  \(.[0].change.actions | join("+")) \(length) x \(.[0].type)"'
grep -E '^(Plan:|No changes)' "$TMP/plan.log"
[[ -z "$PLAN" ]] || exit 0

confirm "Apply this in the account of $AWS_PROFILE?"
step "Apply"
date
tf apply -input=false "$TMP/plan"
date

step "Kubeconfig"
aws eks update-kubeconfig --name "$NAME" --alias "$NAME" --kubeconfig "$EKS_KUBECONFIG" >/dev/null
chmod 600 "$EKS_KUBECONFIG"
echo "export KUBECONFIG=$EKS_KUBECONFIG"

step "Outputs to $SETTINGS_FILE"
VPC="$(tf output -raw vpc_id)" ZONE="$(tf output -raw dns_zone_id)" ISSUER="$(tf output -raw cluster_oidc_issuer_url)"
VPC="$VPC" ZONE="$ZONE" ISSUER="${ISSUER#https://}" yq -i '
  .global.settings.aws.hostedZoneId = strenv(ZONE)
  | .global.settings.aws.vpcId = strenv(VPC)
  | .global.settings.aws.oidcIssuer = strenv(ISSUER)' "$SETTINGS_FILE"
echo "hostedZoneId, vpcId and oidcIssuer are written. Review and commit them before deploy-argo-cd.sh."
echo
echo "The cluster is up and costs money until: scripts/aws/down.sh $ENVIRONMENT"
