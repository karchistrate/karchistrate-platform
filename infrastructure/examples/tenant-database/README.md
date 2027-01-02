# A tenant's database, with backups and a restore

The unit `orders` of the tenant `acme`, as it is in the tenant's repo: a chart that uses [`platform-db`](../../charts/golden-path/README.md). It is an example: nothing deploys it. `scripts/staging/database-test.sh` uses it with other names on a
kind cluster, and `scripts/golden-path/test.py` renders it. Why a restore works like this: [ADR 0016](../../../docs/adr/0016-database-backups-and-restores-from-git.md). How to restore, step by step: [TENANTS.md](../../TENANTS.md#a-database-and-its-backups).

| File in `deploy/envs/kind/` | What it has |
|---|---|
| `Chart.yaml` | which version of `platform-db` |
| `values.yaml` | the name of the database, its generations, which one is in use, and the question for the weekly restore drill |

A restore is three pull requests, and a later one that deletes. `pull-requests/` has each as a patch for `git apply`, in this order:

| Patch | What it does | Before the merge |
|---|---|---|
| `1-restore.patch` | `orders-g2` starts next to `orders-g1`, with the data of `targetTime` | set the time |
| `2-switch.patch` | `orders-g1` stops, and then the Service leads to `orders-g2` | look at the data of `orders-g2`, and wait for its first backup |
| `3-sleep.patch` | `orders-g1` keeps its volume and uses no CPU and no memory | the programs work with `orders-g2`. Don't wait for days: until this one, Argo CD waits for both databases in every sync |
| `4-remove.patch` | `orders-g1` is out of Git. It stays on the cluster until the platform's owner confirms its deletion | nobody needs `orders-g1` any more |
| `back.patch` | instead of 3: undoes the switch, in the right order. `git revert` has the wrong one: it starts `orders-g1` last | what was written to `orders-g2` since the switch is lost |

**To use it,** change the name `orders`, and in the tenant's document:

```yaml
grants:
  namespaces:
    names: [{name: acme-orders}]
  buckets: [{name: acme-orders-db, databases: [acme-orders/orders]}]
  secrets: [{name: orders, namespaces: [acme-orders]}]   # username (orders) and password
```
