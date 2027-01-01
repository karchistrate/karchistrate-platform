#!/bin/sh
# The grant `buckets` of one tenant on kind (docs/adr/0017): its buckets in RustFS, and who may use them. On EKS, Terraform does it.
#
# A pod gets in with the token of its ServiceAccount, and RustFS looks for a policy with the name that is in the token:
# system:serviceaccount:<namespace>:<ServiceAccount>. So an identity has one policy, for all of its buckets. The chart has
# written them: /grants/policy-<n>.json. In each statement is the Sid "tenant-<tenant>", by which this finds the policies that
# lost their grant. Without a policy, a token that was given out before is worth nothing either.
#
#   ACTION=apply   the default. A bucket that isn't in the document any more stays, and nobody can use it
#   ACTION=list    the tenant's buckets, by its prefixes
#   ACTION=delete  delete them with all that is in them, and its policies. FOLDERS: folders of other buckets that go, too
set -eu
TENANT="$(cat /grants/tenant)" ACTION="${ACTION:-apply}"
i=0
until rc alias set root "$RUSTFS_URL" "$RUSTFS_ACCESS_KEY" "$RUSTFS_SECRET_KEY" ${CA_FILE:+--ca-bundle "$CA_FILE"} >/dev/null 2>&1 && rc admin info cluster root >/dev/null 2>&1; do
  i=$((i + 1)); [ "$i" -lt 60 ] || { echo "FAILED: RustFS can't be reached"; exit 1; }
  echo "waiting for RustFS"; sleep 5
done

# The names of the policies that are this tenant's.
policies() {
  rc admin policy list root --json | jq -r '.policies[] | select(startswith("system:serviceaccount:"))' | while read -r name; do
    [ "$(rc admin policy info root "$name" --json </dev/null | jq -r '[.. | objects | .Sid? // empty][0] // ""')" != "tenant-$TENANT" ] || echo "$name"
  done
}
# All buckets whose name begins with a prefix of the tenant: also those that aren't in the document any more.
buckets() {
  rc bucket list root --json | jq -r '.. | objects | .key? // .name? // empty' | sed 's|/$||' | sort -u | while read -r bucket; do
    while read -r prefix; do case "$bucket" in "$prefix"*) echo "$bucket" ;; esac; done </grants/prefixes
  done
}

case "$ACTION" in
  apply)
    policies >/tmp/there
    while read -r name; do # first what goes
      grep -qxF "$name" /grants/identities || { rc admin policy remove root "$name" </dev/null >/dev/null; echo "- $name"; }
    done </tmp/there
    while read -r bucket; do [ -z "$bucket" ] || rc bucket create -p "root/$bucket" </dev/null; done </grants/buckets
    i=0
    while read -r name; do
      [ -n "$name" ] || continue
      # An identity that the platform gave something by itself (rustfs/manifests/iam.yaml) has a policy without our Sid.
      if ! grep -qxF "$name" /tmp/there && rc admin policy info root "$name" </dev/null >/dev/null 2>&1; then
        echo "FAILED: $name has a policy already, and it isn't of the tenant $TENANT. Nothing of it was changed"; exit 1
      fi
      rc admin policy create root "$name" "/grants/policy-$i.json" </dev/null >/dev/null; echo "  $name"
      i=$((i + 1))
    done </grants/identities
    buckets | while read -r bucket; do
      grep -qxF "$bucket" /grants/buckets || echo "  the bucket $bucket isn't in the document. It is still there, and nobody can use it"
    done
    ;;
  list) buckets | while read -r bucket; do echo "the bucket $bucket in RustFS, with $(rc object list "root/$bucket" --recursive --json </dev/null | jq -s '[.. | objects | select(has("size_bytes") or has("size"))] | length') objects"; done ;;
  delete)
    policies | while read -r name; do rc admin policy remove root "$name" </dev/null >/dev/null; echo "deleted the policy of $name"; done
    buckets | while read -r bucket; do rc bucket remove --force --dangerous --yes "root/$bucket" </dev/null >/dev/null; echo "deleted the bucket $bucket"; done
    for folder in ${FOLDERS:-}; do
      # Only a folder of a tenant's catalog: <bucket>/tenants/<catalog>/
      case "$folder" in */tenants/?*/) ;; *) echo "FAILED: $folder isn't the folder of a catalog"; exit 1 ;; esac
      rc object remove --recursive --force "root/$folder" </dev/null >/dev/null; echo "deleted the files in $folder"
    done
    ;;
  *) echo "FAILED: there is no ACTION $ACTION"; exit 1 ;;
esac
echo "done"
