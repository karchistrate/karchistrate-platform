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
#   ACTION=delete  delete them with all that is in them, its policies, and the files of its catalogs in Polaris, which are in
#                  the platform's bucket: lakehouse/tenants/<catalog>/
#   ACTION=folder, delete-folder   say what is in FOLDER (<bucket>/<path>/<database>/, in a bucket of the tenant), or delete it. For the
#                  backups of an old generation of a database (docs/adr/0016): clean-tenant.sh backups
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
# What begins with a prefix of the tenant: also what isn't in the document any more.
own() {
  sed 's|/$||' | sort -u | while read -r name; do
    while read -r prefix; do case "$name" in "$prefix"*) echo "$name" ;; esac; done </grants/prefixes
  done
}
buckets() { rc bucket list root --json | jq -r '.. | objects | .key? // .name? // empty' | own; }
# Without a lakehouse there are none.
catalogs() { { rc object list root/lakehouse/tenants/ --json 2>/dev/null || true; } | jq -r '.. | objects | .key? // empty' | sed 's|^tenants/||' | grep -v '^$' | own; }

# FOLDER, if it is a folder in a bucket of this tenant. Never a whole bucket.
folder() {
  case "$FOLDER" in *..* | *//* | /* | *[!a-zA-Z0-9./_-]*) echo "FAILED: $FOLDER isn't a folder" >&2; return 1 ;; ?*/?*/) ;; *) echo "FAILED: $FOLDER isn't a folder in a bucket" >&2; return 1 ;; esac
  buckets | grep -qxF "${FOLDER%%/*}" || { echo "FAILED: ${FOLDER%%/*} isn't a bucket of the tenant $TENANT" >&2; return 1; }
}
objects() { rc object list "root/$FOLDER" --recursive --json </dev/null | jq -s '[.. | objects | select(has("size_bytes") or has("size"))]'; }

case "$ACTION" in
  folder)
    folder; objects | jq -r --arg folder "$FOLDER" 'if length == 0 then "the folder \($folder) is empty" else
      "the folder \($folder) has \(length) objects, \(map(.size_bytes // .size | numbers) | add // 0 | . / 1048576 | ceil) MiB",
      ([.[].key | capture("(^|/)base/(?<id>[^/]+)/").id] | unique[] | "  a base backup: \(.)") end' ;;
  delete-folder)
    folder; rc object remove --recursive --force "root/$FOLDER" </dev/null >/dev/null
    [ "$(objects | jq length)" = 0 ] || { echo "FAILED: $FOLDER isn't empty"; exit 1; }
    echo "deleted the folder $FOLDER" ;;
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
    catalogs | while read -r catalog; do
      rc object remove --recursive --force "root/lakehouse/tenants/$catalog/" </dev/null >/dev/null; echo "deleted the files of the catalog $catalog in lakehouse/tenants/$catalog/"
    done
    ;;
  *) echo "FAILED: there is no ACTION $ACTION"; exit 1 ;;
esac
echo "done"
