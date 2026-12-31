#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Test a new EKS cluster before anything is installed on it (about 3 minutes). Leaves nothing behind.
#
# Usage:
#   export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml
#   scripts/aws/node-test.sh [dev|prod]
#
#   nodes         all Ready, arm64, Kubernetes 1.37 or later, a kernel that Agent Substrate accepts
#   certificates  what Substrate needs and EKS can't switch on: the PodCertificateRequest and
#                 ClusterTrustBundle APIs at v1, and both features on in the API server and in every kubelet
#   image         a public image of the settings' registry runs on every node, with a trust bundle mounted
#   volume        a gp3 volume is made, mounted, written to and deleted
#   pod identity  a pod of External Secrets' ServiceAccount has that role, and only its permissions
#
# TEST_ON_KIND=1 KUBECONFIG=<file>: skip what only AWS has, to try this script on a kind cluster.
# ---------------------------------------------------------------------------
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh" "${1:-dev}"
KIND="${TEST_ON_KIND:-}"
[[ -n "$KIND" ]] || export KUBECONFIG="$EKS_KUBECONFIG"
[[ -f "${KUBECONFIG:-}" ]] || die "no kubeconfig ${KUBECONFIG:-}. scripts/aws/up.sh writes it"
AWS_CLI_IMAGE=public.ecr.aws/aws-cli/aws-cli:2.34.0
BUSYBOX="$(setting registry)/busybox:$(yq -r '.images[] | select(.name == "busybox") | .tag' "$ROOT/infrastructure/images/opensearch/images.yaml")"
NS="node-test"
k() { "$KUBECTL" "$@"; }

FAILED=0
ok() { echo "  ok      $*"; }
bad() { echo "  FAILED  $*"; FAILED=1; }
check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what"; fi; }
at_least() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]; } # at_least <minimum> <version>

versions="$(k version -o json)"
minor() { jq -r ".$1.minor" <<<"$versions" | tr -dc 0-9; }
skew=$(($(minor clientVersion) - $(minor serverVersion)))
[[ ${skew#-} -le 1 ]] || die "$KUBECTL is 1.$(minor clientVersion) and the cluster 1.$(minor serverVersion). Set KUBECTL to a version within one minor of it"

MADE_ESO_NAMESPACE=""
clean() {
  k delete namespace "$NS" --ignore-not-found --wait=true --timeout=180s >/dev/null || true
  [[ -z "$MADE_ESO_NAMESPACE" ]] || k delete namespace external-secrets --ignore-not-found --timeout=60s >/dev/null || true
  k delete storageclass "$NS" --ignore-not-found >/dev/null || true
  k delete clustertrustbundle "$NS" --ignore-not-found >/dev/null || true
}
trap clean EXIT
clean

step "Nodes"
nodes="$(k get nodes -o json)"
jq -r '.items[] | "  \(.metadata.name) \(.status.nodeInfo | "\(.architecture) \(.kubeletVersion) kernel \(.kernelVersion)") \(.metadata.labels["node.kubernetes.io/instance-type"] // "") \(.metadata.labels["topology.kubernetes.io/zone"] // "")"' <<<"$nodes"
count="$(jq '.items | length' <<<"$nodes")"
[[ "$count" -gt 0 ]] && ok "$count nodes" || bad "no nodes"
all() { jq -e "[.items[] | $1] | length > 0 and all" <<<"$nodes"; }
check "all Ready" all '.status.conditions[] | select(.type == "Ready") | .status == "True"'
[[ -n "$KIND" ]] || check "all arm64" all '.status.nodeInfo.architecture == "arm64"'
[[ -n "$KIND" ]] || check "in three zones" jq -e '[.items[].metadata.labels["topology.kubernetes.io/zone"]] | unique | length >= 3' <<<"$nodes"
for version in "$(jq -r .serverVersion.gitVersion <<<"$versions")" $(jq -r '.items[].status.nodeInfo.kubeletVersion' <<<"$nodes" | sort -u); do
  check "Kubernetes $version is 1.37 or later" at_least v1.37 "$version"
done
# Substrate's operator guide: Linux 6.7 or later, or 6.6.23 or later on the 6.6 line.
for kernel in $(jq -r '.items[].status.nodeInfo.kernelVersion' <<<"$nodes" | sort -u); do
  check "kernel $kernel is enough for Substrate" at_least 6.6.23 "$kernel"
done

step "Certificates for Agent Substrate"
api="$(k get --raw /apis/certificates.k8s.io/v1 | jq -r '.resources[].name')"
for resource in podcertificaterequests clustertrustbundles; do
  check "the API server has $resource at v1" grep -qx "$resource" <<<"$api"
done
features_on() { # <metrics path>: the two features that a kubelet and the API server share
  local metrics; metrics="$(k get --raw "$1")" || return 1
  grep -qE '^kubernetes_feature_enabled\{name="PodCertificateRequest",[^}]*\} 1' <<<"$metrics" \
    && grep -qE '^kubernetes_feature_enabled\{name="ClusterTrustBundleProjection",[^}]*\} 1' <<<"$metrics"
}
check "both features are on in the API server" features_on /metrics
for node in $(jq -r '.items[].metadata.name' <<<"$nodes"); do
  check "both features are on in the kubelet of $node" features_on "/api/v1/nodes/$node/proxy/metrics"
done

step "Pods (all at the same time)"
bundle="$(openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null -days 1 \
  -subj "/CN=$NS" -addext basicConstraints=critical,CA:TRUE 2>/dev/null)"
k create namespace "$NS" >/dev/null
k apply -f - >/dev/null <<YAML
apiVersion: certificates.k8s.io/v1
kind: ClusterTrustBundle
metadata: { name: $NS }
spec:
  trustBundle: |
$(sed 's/^/    /' <<<"$bundle")
---
apiVersion: apps/v1
kind: DaemonSet
metadata: { name: image, namespace: $NS }
spec:
  selector: { matchLabels: { app: image } }
  template:
    metadata: { labels: { app: image } }
    spec:
      terminationGracePeriodSeconds: 0
      containers:
        - name: image
          image: $BUSYBOX
          command: [sh, -c, "grep -q CERTIFICATE /trust/ca.crt && uname -m && sleep 3600"]
          readinessProbe: { exec: { command: [grep, -q, CERTIFICATE, /trust/ca.crt] } }
          volumeMounts: [{ name: trust, mountPath: /trust }]
      volumes:
        - name: trust
          projected: { sources: [{ clusterTrustBundle: { name: $NS, path: ca.crt } }] }
YAML
if [[ -z "$KIND" ]]; then
  if ! k get namespace external-secrets >/dev/null 2>&1; then
    MADE_ESO_NAMESPACE=1
    k create namespace external-secrets >/dev/null
    k -n external-secrets create serviceaccount external-secrets >/dev/null
  fi
  k apply -f - >/dev/null <<YAML
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata: { name: $NS }
provisioner: ebs.csi.aws.com
parameters: { type: gp3, encrypted: "true" }
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: volume, namespace: $NS }
spec:
  storageClassName: $NS
  accessModes: [ReadWriteOnce]
  resources: { requests: { storage: 1Gi } }
---
apiVersion: v1
kind: Pod
metadata: { name: volume, namespace: $NS }
spec:
  restartPolicy: Never
  containers:
    - name: volume
      image: $BUSYBOX
      command: [sh, -c, "echo written >/data/test && sync && grep written /data/test && df -h /data"]
      volumeMounts: [{ name: data, mountPath: /data }]
  volumes: [{ name: data, persistentVolumeClaim: { claimName: volume } }]
---
apiVersion: v1
kind: Pod
metadata: { name: node-test-identity, namespace: external-secrets }
spec:
  restartPolicy: Never
  serviceAccountName: external-secrets
  containers:
    - name: identity
      image: $AWS_CLI_IMAGE
      env: [{ name: AWS_REGION, value: $REGION }]
      command:
        - sh
        - -c
        - |
          aws sts get-caller-identity --query Arn --output text | sed 's/[0-9]\{12\}/<account>/' | grep ':assumed-role/$NAME-external-secrets/' || exit 1
          aws secretsmanager list-secrets --max-items 1 >/dev/null || exit 1
          if aws s3api list-buckets >/dev/null 2>&1; then echo "it can list buckets, which this role must not"; exit 1; fi
YAML
fi

if k -n "$NS" rollout status daemonset/image --timeout=180s >/dev/null; then
  ok "$BUSYBOX runs on every node ($(k -n "$NS" logs -l app=image --prefix=false | sort | uniq -c | xargs)), with a trust bundle mounted"
else
  bad "$BUSYBOX doesn't run on every node"; k -n "$NS" get events --sort-by=.lastTimestamp | tail -15
fi
finished() { # <namespace> <pod> <what>
  if k -n "$1" wait "pod/$2" --for=jsonpath='{.status.phase}'=Succeeded --timeout=180s >/dev/null 2>&1; then
    ok "$3:"; k -n "$1" logs "$2" | sed 's/^/            /'
  else
    bad "$3"; k -n "$1" logs "$2" 2>&1 | sed "s/$ACCOUNT/<account>/g" | tail -15; k -n "$1" describe pod "$2" | sed "s/$ACCOUNT/<account>/g" | tail -15
  fi
}
if [[ -z "$KIND" ]]; then
  finished "$NS" volume "a gp3 volume works"
  volume="$(k get pv "$(k -n "$NS" get pvc volume -o jsonpath='{.spec.volumeName}')" -o jsonpath='{.spec.csi.volumeHandle}')" || volume=none
  check "it is gp3 and encrypted" grep -qx "gp3 True" <(aws ec2 describe-volumes --volume-ids "$volume" --query 'Volumes[0].[VolumeType,Encrypted]' --output text | tr '\t' ' ')
  finished external-secrets node-test-identity "Pod Identity works"
  k -n external-secrets delete pod node-test-identity --wait=false >/dev/null
fi

step "Clean up"
clean
if [[ -z "$KIND" ]]; then
  for ((i = 0; i < 12; i++)); do
    gone="$(aws ec2 describe-volumes --filters "Name=volume-id,Values=$volume" --query 'length(Volumes)')"
    [[ "$gone" != 0 ]] || break
    sleep 5
  done
  check "the volume is deleted in AWS too" [ "$gone" = 0 ]
fi
[[ "$FAILED" == 0 ]] || { echo; echo "The node test FAILED."; exit 1; }
echo; echo "The node test passed."
