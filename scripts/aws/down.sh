#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Destroy the AWS substrate of an environment, with everything in the cluster, and look for what is left.
# The DNS zone, the bucket with Terraform's state and the products' secrets in AWS Secrets Manager stay.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/aws/down.sh [dev]                    # show what goes, ask, and destroy it (about 15 minutes)
#   scripts/aws/down.sh [dev] --yes              # without the question
#   scripts/aws/down.sh [dev] --delete-volumes   # also the volumes that the cluster's products kept
#   scripts/aws/down.sh [dev] --delete-secrets   # also the secrets, at once and for good, with your OpenAI key and those of the tenants in them
#
#   1. deletes what controllers in the cluster made: the Gateways, with their load balancers and the security
#      groups of those, and the DNS records. Terraform doesn't know them, and they block the deletion of the network.
#      The certificate needs nothing: it exists only in the cluster and in the copy on your computer
#   2. terraform destroy. If something in the network blocks it, removes that and tries once more
#   3. volumes: most products keep theirs (reclaimPolicy Retain), so they outlive the cluster. They are listed,
#      and deleted only with --delete-volumes: this is the products' data
#   4. scripts/aws/leftovers.sh. Exit code 1 if something is left that costs money
#
# dev only: prod's buckets refuse to be deleted while they have data.
# ---------------------------------------------------------------------------
set -euo pipefail
ENVIRONMENT=dev YES="" DELETE_VOLUMES="" DELETE_SECRETS=""
for arg in "$@"; do
  case "$arg" in
    --yes) YES=1 ;; --delete-volumes) DELETE_VOLUMES=1 ;; --delete-secrets) DELETE_SECRETS=1 ;;
    -*) sed -n '/^# Usage:/,/^# ----/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2 ;;
    *) ENVIRONMENT="$arg" ;;
  esac
done
[[ "$ENVIRONMENT" == dev ]] || { echo "Error: this script destroys dev only." >&2; exit 1; }
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh" "$ENVIRONMENT"
state_bucket_exists || die "no state bucket $STATE_BUCKET, so up.sh never ran. scripts/aws/leftovers.sh shows what there is"
TF_VAR_products="$(products)"; export TF_VAR_products
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

echo "Cluster: $NAME in $REGION, in the account of $AWS_PROFILE"
tf_init
tf plan -destroy -no-color -input=false -out="$TMP/plan" >"$TMP/plan.log" || { cat "$TMP/plan.log" >&2; exit 1; }
grep -E '^(Plan:|No changes)' "$TMP/plan.log" || true
# The zone is a data source. If that ever changes, stop here.
! tf show -json "$TMP/plan" | jq -e '[.resource_changes[]? | select(.type | startswith("aws_route53_"))] | length > 0' >/dev/null \
  || die "this would delete DNS resources"
question="Destroy the cluster $NAME with all its data?"
[[ -z "$DELETE_SECRETS" ]] || question="Destroy the cluster $NAME with all its data, and the secrets $NAME/* for good?"
confirm "$question"
ZONE="$(zone_id)"
VPC="$(tf output -raw vpc_id 2>/dev/null)" || VPC=""
[[ "$VPC" == vpc-* ]] || VPC=""

load_balancers() {
  aws elbv2 describe-load-balancers --query "LoadBalancers[?VpcId=='$VPC'].LoadBalancerName" --output text
  aws elb describe-load-balancers --query "LoadBalancerDescriptions[?VPCId=='$VPC'].LoadBalancerName" --output text
}

# The load balancer controller's own, two for each load balancer.
load_balancer_groups() {
  aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC" "Name=tag:elbv2.k8s.aws/cluster,Values=$NAME" \
    --query 'SecurityGroups[].GroupId' --output text
}

if [[ -n "$VPC" ]] && aws eks describe-cluster --name "$NAME" >/dev/null 2>&1; then
  step "Gateways, load balancers and DNS records"
  aws eks update-kubeconfig --name "$NAME" --kubeconfig "$TMP/kubeconfig" >/dev/null
  k() { "$KUBECTL" --kubeconfig "$TMP/kubeconfig" "$@"; }
  if k version >/dev/null 2>&1; then
    # Otherwise Argo CD puts back what is deleted here.
    if k get namespace argocd >/dev/null 2>&1; then
      k -n argocd scale --replicas=0 deployment,statefulset -l app.kubernetes.io/part-of=argocd
    fi
    if k get crd gateways.gateway.networking.k8s.io >/dev/null 2>&1; then
      k delete gateways.gateway.networking.k8s.io --all -A --wait=false
    fi
    k delete ingress --all -A --wait=false
    services() { k get service -A -o json | jq -r '.items[] | select(.spec.type == "LoadBalancer") | "\(.metadata.namespace) \(.metadata.name)"'; }
    services | while read -r namespace name; do k -n "$namespace" delete service "$name" --ignore-not-found --wait=false </dev/null; done
    # Their controllers have to finish before the cluster goes: the Services, what they made in AWS, and the records.
    for ((i = 0; i < 36; i++)); do
      waiting="$(services; load_balancers; load_balancer_groups; made_dns_records "$ZONE" | jq -r '.[].Name')"
      [[ -n "${waiting//[[:space:]]/}" ]] || break
      sleep 10
    done
  else
    echo "Warning: the cluster doesn't answer. Its load balancers have to be deleted in AWS."
  fi
  left="$(load_balancers)"
  [[ -z "${left//[[:space:]]/}" ]] || die "these load balancers are still there: $left"
  echo "none left"
  # EKS drains the nodes before it deletes them and waits for PodDisruptionBudgets, which can't be met any more when
  # the last nodes go. The operator of the databases would create its own again, so it stops first.
  if k version >/dev/null 2>&1; then
    if k get namespace cnpg-system >/dev/null 2>&1; then k -n cnpg-system scale --replicas=0 deployment --all; fi
    k delete poddisruptionbudgets --all -A
  fi
fi

# What ExternalDNS didn't get to delete, e.g. because the cluster was already gone.
records="$(made_dns_records "$ZONE")"
if [[ "$records" != "[]" ]]; then
  step "DNS records that the cluster left"
  jq -r '.[] | "  \(.Name) \(.Type)"' <<<"$records"
  jq '{Changes: map({Action: "DELETE", ResourceRecordSet: .})}' <<<"$records" >"$TMP/records.json"
  aws route53 change-resource-record-sets --hosted-zone-id "$ZONE" --change-batch "file://$TMP/records.json" >/dev/null
  echo "deleted"
fi

# What controllers in the cluster made and Terraform doesn't know: unused network interfaces and security groups.
clean_network() {
  local id
  [[ -n "$VPC" ]] || return 0
  for id in $(aws ec2 describe-network-interfaces --filters "Name=vpc-id,Values=$VPC" Name=status,Values=available \
    --query 'NetworkInterfaces[].NetworkInterfaceId' --output text); do
    echo "deleting $id"; aws ec2 delete-network-interface --network-interface-id "$id" || true
  done
  for id in $(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC" \
    --query "SecurityGroups[?GroupName!='default'].GroupId" --output text); do
    echo "deleting $id"; aws ec2 delete-security-group --group-id "$id" >/dev/null || true
  done
}

step "Destroy"
date
if ! tf apply -input=false "$TMP/plan"; then
  echo "The first try failed. Cleaning the network and trying once more."
  clean_network
  tf destroy -input=false -auto-approve
fi
date
rm -f "$EKS_KUBECONFIG"
yq -i 'del(.global.settings.aws.vpcId, .global.settings.aws.oidcIssuer)' "$SETTINGS_FILE"
echo "Removed: $EKS_KUBECONFIG, and vpcId and oidcIssuer in $SETTINGS_FILE (commit that, too)"

# shellcheck disable=SC2016 # backticks of the AWS CLI's query language
volumes="$(aws ec2 describe-volumes --filters "Name=tag:kubernetes.io/cluster/$NAME,Values=owned" \
  --query 'Volumes[].[VolumeId,Size,Tags[?Key==`kubernetes.io/created-for/pvc/name`]|[0].Value]' --output text)"
if [[ -n "$volumes" ]]; then
  step "Volumes that the products kept (ID, GiB, claim)"
  echo "$volumes"
  if [[ -n "$DELETE_VOLUMES" ]]; then
    while read -r id _; do aws ec2 delete-volume --volume-id "$id" </dev/null; done <<<"$volumes"
    echo "deleted"
  else
    echo "They cost money. To delete them: scripts/aws/down.sh $ENVIRONMENT --delete-volumes"
  fi
fi

secrets="$(aws secretsmanager list-secrets --query "SecretList[?starts_with(Name, '$NAME/')].[Name]" --output text)"
if [[ -n "$DELETE_SECRETS" && -n "$secrets" ]]; then
  step "Secrets"
  # Without the usual waiting time, which would block their names for the next cluster.
  while read -r secret; do
    aws secretsmanager delete-secret --secret-id "$secret" --force-delete-without-recovery >/dev/null </dev/null; echo "deleted $secret"
  done <<<"$secrets"
fi

step "Leftovers"
exec "$ROOT/scripts/aws/leftovers.sh" "$ENVIRONMENT"
