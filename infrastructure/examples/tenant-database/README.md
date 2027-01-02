# A tenant's database, with backups and a restore

The unit `orders` of the tenant `acme`, as it is in the tenant's repo. It is an example: nothing deploys it. `scripts/staging/database-test.sh` uses it as it is here, with other names, on a kind cluster.
Why it is built like this: [ADR 0016](../../../docs/adr/0016-database-backups-and-restores-from-git.md). How to restore, step by step: [TENANTS.md](../../TENANTS.md#a-database-and-its-backups).

| File in `deploy/envs/kind/` | What it has |
|---|---|
| `orders.yaml` | what stays for the whole life of the database: its address (the Service `orders`), its account, its certificate, and where its backups are |
| `orders-g1.yaml` | the first generation: the database itself and its daily backup. Its name is also its folder in the bucket |
| `orders-drill.yaml` | every Sunday: restore the newest backup into a copy, ask it something, delete it |

A restore is three pull requests, and a later one that deletes. `pull-requests/` has each as a patch for `git apply`, in this order:

| Patch | What it does | Before the merge |
|---|---|---|
| `1-restore.patch` | `orders-g2` starts next to `orders-g1`, with the data of `targetTime` | set the time |
| `2-switch.patch` | `orders-g1` stops, and then the Service leads to `orders-g2` | look at the data of `orders-g2`, and wait for its first backup |
| `3-sleep.patch` | `orders-g1` keeps its volume and uses no CPU and no memory. It also takes the fence away, because a fenced database never falls asleep | the programs work with `orders-g2`. Don't wait for days: until this one, Argo CD waits for both databases in every sync |
| `4-remove.patch` | `orders-g1` is out of Git. The platform's owner confirms its deletion | nobody needs `orders-g1` any more |
| `back.patch` | instead of 3: undoes the switch, in the right order. `git revert` has the wrong one: it starts `orders-g1` last | what was written to `orders-g2` since the switch is lost |

**To use it,** change these: the names `acme` and `orders`, the image's registry (`registry.example.test/platform`), and in the tenant's document:

```yaml
grants:
  namespaces:
    names: [{name: acme-orders}]
  buckets: [{name: acme-orders-db, databases: [acme-orders/orders]}]
  secrets: [{name: orders-db, namespaces: [acme-orders]}]   # username (orders) and password
```
