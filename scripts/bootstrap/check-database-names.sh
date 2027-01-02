#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Before a tenant is deployed on a new or rebuilt cluster: has one of its databases a name that was used before (docs/adr/0016)?
#
# The name of a database is its folder in the bucket, which outlives the cluster. With the same name, the database starts EMPTY and ready,
# and its archive is refused. So first a pull request in the tenant's repo gives it the next name, and restores it from the last one:
# infrastructure/TENANTS.md, "When the cluster was made again".
#
# Usage:
#   scripts/bootstrap/check-database-names.sh <folder with the tenants' documents>
#
# It reads the tenants' repos, and the buckets. On kind these are RustFS's files: in its pod, or on a new cluster without RustFS in
# local_mount/rustfs-data, and then it has to run on the machine of the cluster (or RUSTFS_DATA=<folder>). Otherwise S3, with the AWS CLI.
# What runs on the cluster of KUBECONFIG already is left out. It changes nothing.
# Ends with 0: no name was used before. 1: it names them. 3: it couldn't look at everything, and says at what.
# deploy-argo-cd.sh runs the same check on kind, and only names them.
# A private repo needs its credential, as for deploy-argo-cd.sh: TENANT_REPO_CREDENTIAL_<TENANT>.
# Needs kubectl, git, jq, yq, helm, and aws for S3.
# ---------------------------------------------------------------------------
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/../lib/tenants.sh
source "$SCRIPT_DIR/../lib/tenants.sh"
[[ $# -eq 1 && -d "${1:-}" ]] || { sed -n '/^# Usage:/,/^# It reads/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
file="$(mktemp)"; trap 'rm -f "$file"' EXIT
tenants_values "$1" >"$file"
echo "Cluster: $(kubectl config current-context)"
status=0; said="$(tenants_names_used "$file")" || status=$?
[[ -z "$said" ]] || echo "$said"
case "$status" in
  0) echo "No database of these tenants has a name that was used before." ;;
  1 | 3) exit "$status" ;;
  *) echo "Error: the cluster doesn't answer." >&2; exit 2 ;;
esac
