#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# What is in the installation's AWS account and region now, and what of it costs money. Changes nothing.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/aws/leftovers.sh [dev|prod]
#
# It looks at everything in the region, not only at what has our tags: controllers in the cluster create things
# without them. So it expects an account of its own (D65). Three things are meant to stay: the DNS zone, the
# bucket with Terraform's state, and the products' secrets (scripts/bootstrap/seed-aws-secrets.sh), which it lists.
# Exit code 1 if anything else costs money, 2 if it couldn't look.
# ---------------------------------------------------------------------------
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh" "${1:-dev}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/costs" "$TMP/kept" "$TMP/free" "$TMP/failed"

# look <costs|kept|free> <what> <command...>: runs it in the background. One line of its output is one thing.
look() {
  local kind="$1" what="$2"; shift 2
  {
    if out="$("$@" 2>"$TMP/failed/$what.log")"; then
      rm "$TMP/failed/$what.log"
      out="$(grep -vxE '(None)?[[:space:]]*' <<<"$out" || true)"
      [[ -z "$out" ]] || printf '%s\n' "$out" >"$TMP/$kind/$what"
    fi
  } &
}
kms_keys() { # <state filter>
  local id ids
  ids="$(aws kms list-keys --query 'Keys[].KeyId' --output text)" || return 1
  for id in $ids; do
    aws kms describe-key --key-id "$id" \
      --query "KeyMetadata | [@][?KeyManager=='CUSTOMER' && ($1)].[KeyId,KeyState,Description]" --output text || return 1
  done
}
dns_records() {
  local zone
  zone="$(zone_id)" || return 1
  aws route53 list-resource-record-sets --hosted-zone-id "$zone" \
    --query "ResourceRecordSets[?Type!='NS' && Type!='SOA'].[Name,Type]" --output text
}
q() { "$@" --output text; }

look costs "EKS clusters" q aws eks list-clusters --query 'clusters[].[@]'
look costs "EC2 instances" q aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].[InstanceId,InstanceType,State.Name]'
look costs "Volumes" q aws ec2 describe-volumes --query 'Volumes[].[VolumeId,Size,State]'
look costs "Snapshots" q aws ec2 describe-snapshots --owner-ids self --query 'Snapshots[].[SnapshotId,VolumeSize]'
look costs "Machine images" q aws ec2 describe-images --owners self --query 'Images[].[ImageId,Name]'
look costs "Elastic IPs" q aws ec2 describe-addresses --query 'Addresses[].[AllocationId,AssociationId]'
look costs "NAT gateways" q aws ec2 describe-nat-gateways --filter Name=state,Values=pending,available,deleting \
  --query 'NatGateways[].[NatGatewayId,State]'
look costs "VPC endpoints" q aws ec2 describe-vpc-endpoints --query 'VpcEndpoints[].[VpcEndpointId,ServiceName]'
look costs "Load balancers" q aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,Type]'
look costs "Classic load balancers" q aws elb describe-load-balancers --query 'LoadBalancerDescriptions[].[LoadBalancerName]'
look costs "Log groups" q aws logs describe-log-groups --query 'logGroups[].[logGroupName,storedBytes]'
look costs "Other secrets" q aws secretsmanager list-secrets --query "SecretList[?!starts_with(Name, '$NAME/')].[Name]"
look kept "Secrets, \$0.40 a month each (down.sh --delete-secrets deletes them)" \
  q aws secretsmanager list-secrets --query "SecretList[?starts_with(Name, '$NAME/')].[Name]"
look costs "KMS keys" kms_keys "KeyState!='PendingDeletion'"
look costs "Buckets" q aws s3api list-buckets --query "Buckets[?Name!='$STATE_BUCKET'].[Name]"
look costs "ECR repositories" q aws ecr describe-repositories --query 'repositories[].[repositoryName]'
look costs "File systems" q aws efs describe-file-systems --query 'FileSystems[].[FileSystemId]'
look costs "DynamoDB tables" q aws dynamodb list-tables --query 'TableNames[].[@]'
look costs "Prometheus workspaces" q aws amp list-workspaces --query 'workspaces[].[workspaceId]'

look free "VPCs" q aws ec2 describe-vpcs --filters Name=is-default,Values=false --query 'Vpcs[].[VpcId]'
look free "Network interfaces" q aws ec2 describe-network-interfaces --query 'NetworkInterfaces[].[NetworkInterfaceId,Status]'
look free "Launch templates" q aws ec2 describe-launch-templates --query 'LaunchTemplates[].[LaunchTemplateName]'
look free "Target groups" q aws elbv2 describe-target-groups --query 'TargetGroups[].[TargetGroupName]'
look free "Security groups" q aws ec2 describe-security-groups --query "SecurityGroups[?GroupName!='default'].[GroupId,GroupName]"
look free "Certificates in ACM" q aws acm list-certificates --query 'CertificateSummaryList[].[DomainName,Status]'
look free "SNS topics" q aws sns list-topics --query 'Topics[].[TopicArn]'
look free "IAM roles" q aws iam list-roles --query "Roles[?starts_with(RoleName, '$NAME')].[RoleName]"
look free "OIDC providers" q aws iam list-open-id-connect-providers --query 'OpenIDConnectProviderList[].[Arn]'
look free "KMS keys waiting for their deletion" kms_keys "KeyState=='PendingDeletion'"
look free "Secrets waiting for their deletion" q aws secretsmanager list-secrets --include-planned-deletion \
  --query 'SecretList[?DeletedDate!=null].[Name]'
look free "DNS records in $DOMAIN besides NS and SOA" dns_records
wait

show() { local file; for file in "$TMP/$1"/*; do [[ ! -f "$file" ]] || { echo "  $(basename "$file"):"; sed "s/$ACCOUNT/<account>/g; s/^/    /" "$file"; }; done; }
echo "Kept on purpose: the DNS zone $DOMAIN, and the state bucket $STATE_BUCKET if it is there."
show kept
if [[ -n "$(ls "$TMP/free")" ]]; then echo "Free of charge:"; show free; fi
if [[ -n "$(ls "$TMP/failed")" ]]; then
  echo "Couldn't look:"; show failed; exit 2
elif [[ -n "$(ls "$TMP/costs")" ]]; then
  echo "COSTS MONEY:"; show costs; exit 1
fi
echo "Nothing else in $REGION costs money."
