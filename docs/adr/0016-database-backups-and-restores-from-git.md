# 0016. Database backups and restores from Git

* **Status:** Accepted (owner, 2027-01-01)
* **Date:** 2027-01-01
* **Roadmap step:** 1.5a (built in 1.5b)
* **Decides:** D22 (who chooses the archive of a database)

## Context
Every database of the platform is a CloudNativePG (CNPG) `Cluster`. The Barman Cloud plugin copies its base backups and its write-ahead log (WAL) into a bucket, into a folder
named `serverName`. Without that parameter the folder has the name of the `Cluster`.

**A folder may only ever hold one lifetime of one database.** Two lifetimes in one folder mix their WAL, and then neither can be restored. So every new lifetime, which is a new database or a
restored one, needs a folder that was never used. We call that a **generation**. The question of this ADR is who chooses it.

Today `scripts/bootstrap/cnpg-backups.sh` does, for the six databases of the platform on kind. It can't do it for tenants:
* it has a fixed list of databases
* it finds old backups by reading RustFS's files on the host, which doesn't exist on EKS
* it changes the root Application, but a tenant's database comes from the tenant's repo
* a restore deletes the running database before the new one is proven to work, and somebody has to run it from a laptop

dev and prod have no backups at all yet (D.6).

## Options

1. **A generation recorded in Git** ★. The manifest says which generation runs and what it was restored from.
2. **A `serverName` set by a `MutatingAdmissionPolicy`.** The manifest says nothing about it, and Kubernetes adds the folder when the database is created.
3. **A small Rust controller** with its own resource, for example `PostgresDatabase`. It creates the `Cluster`s, reads the bucket, chooses the generation, restores and switches.

| | 1. Git | 2. Admission policy | 3. Controller |
|---|---|---|---|
| **Backup** | the folder is the name of the `Cluster` | the folder is the name plus something unique. **A policy has no clock, no request ID and no ID of the new object.** Only the ID of the namespace works (tried) | the controller counts |
| **Restore to a point in time** | a pull request adds a second database next to the first one | the same pull request, but the source's folder isn't in Git: somebody has to look it up in the bucket | one field, `restoreTo: <time>` |
| **Switchover** | a pull request | the same as 1 | the controller does it, if we program every step and every failure |
| **Delete a tenant, and add it again** | the folder is in use, so the archive is refused: the old backups are safe | a new namespace, so a new folder: an empty database that looks healthy | the controller would have to guess: restore, or start empty? |
| **Rebuilt kind cluster, same manifests** | the database starts **empty**, and its archiving is refused. The old backups are safe, and the error can be seen | the database starts **empty, and everything is green** (tried). Nobody learns that the data is missing | can restore by itself |
| **EKS** | nothing special | nothing special | needs an AWS role that reads the buckets of all tenants |
| **What we have to run and maintain** | nothing; two rules in the policies | one mutating policy, and perhaps an exception in Argo CD's comparison (not tried) | a program with the right to create and delete every database, its image, tests and upgrades, and an API that is hard to change later |
| **Who can see what happened** | the history of the repo | the cluster only | the cluster only |

**Why not 2.** It solves the smallest part, the name, and takes away the one alarm that we have. Barman refuses a folder that isn't empty. With a new folder every time there is nothing to refuse, so a database
that lost its data looks like a new one.

**Why not 3, or not now.** It is the most comfortable one, and the only one that can restore without a person. But that is also its risk: whether an old state should come back is a decision, not something to
compute. Its rights would be larger than those of any tenant. **Option 1 doesn't block it:** the folders in the bucket would be the same, so a controller can come later, when many databases make the pull requests
a burden (Phase S).

## Decision
**Option 1. The name of the `Cluster` is the generation: `orders-g1`, then `orders-g2`. A name is never used twice, and a restored database starts next to the old one, never in its place.**

Git then has two kinds of objects for each database:

| For the whole life of the database | For each generation |
|---|---|
| the Service `orders`, the only address that programs use | the `Cluster` `orders-g1` |
| the ServiceAccount `orders`, which has the access to the bucket | its `ScheduledBackup`, with `immediate: true` |
| the `ObjectStore`, the Secret with the password, the certificate | |

* **No `serverName`.** The plugin takes the name of the `Cluster`.
* **The ServiceAccount is shared** by all generations with `spec.serviceAccountName`. Otherwise each one would have its own, and every restore would need a new grant for the bucket. The field can't be changed
  later, so the first generation has to have it.
* **One certificate for all generations,** from cert-manager, with the name of the Service. CNPG's own certificates have a new CA for each `Cluster`, so a program that checks them would refuse the new generation.

### Backup
WAL all the time, a base backup at once and then every day. **A generation can be restored only after its first base backup.** In the trial it was there about a minute after the database was created, and that was a tiny one.

### Restore to a point in time, and the switchover
Three pull requests in the repo that has the database. Each one can be taken back until the last.

1. **Restore.** Add `orders-g2` with `bootstrap.recovery` from `orders-g1` and a `targetTime`, and its `ScheduledBackup`. `orders-g1` runs on and isn't touched. Look at the data in `orders-g2`, and wait for its
   first base backup.
2. **Switch.** Stop `orders-g1` with the annotation `cnpg.io/fencedInstances: '["*"]'`, and then let the Service select `orders-g2`. The order matters, so the old database is in an earlier sync wave. Changing the
   Service alone isn't enough: connections that are already open stay on the old database, and what they write is lost. **What was written to `orders-g1` after the `targetTime` isn't in `orders-g2`.** That is the purpose.
3. **Clean up.** First put the old one to sleep (`cnpg.io/hibernation: "on"`): it keeps its volume and uses no CPU and no memory. Days later take it out of Git. Argo CD is refused, and the platform's owner confirms with
   `clean-tenant.sh confirm`, as for every database ([TENANTS.md](../../infrastructure/TENANTS.md#deleting-a-database)).

**To move a database without losing anything,** for example before a cluster is rebuilt: stop the programs, hibernate the old generation, and restore without a `targetTime`. In the trial the last confirmed write was there. The
database is down in between, for as long as the restore takes.

### The order inside of a pull request
Argo CD starts the next sync wave only when everything in the one before is *Healthy*. *Degraded* ends the sync, and *Suspended* makes it wait. The last wave isn't waited for (read in the source of 3.5.2). So:

* **Switch: the fenced old database is in an earlier wave than the Service.** It counts as *Healthy*, so the Service follows. But it was *Healthy* before too, so Argo CD doesn't wait until it has really stopped.
* **Clean up: the sleeping database is in the last wave.** It is *Suspended*. In any earlier wave, this sync and every later one would wait for it without an end.
* **A fenced database must never be *Degraded*.** Our health rule gets stricter (below), and it would otherwise stop the switch away from a database whose archiving fails, which is when it is needed most.

### Deleting a tenant
Nothing new: a deleted namespace takes its databases with it, and the backups stay in the bucket. If the tenant comes back with the same manifests, it is the same case as a rebuilt cluster.

**Nobody deletes the folders of old generations.** The plugin applies `retentionPolicy` only to the folder of the running primary. So an old folder stays and costs money until somebody deletes it (decision 5 below).

### A rebuilt kind cluster
The bucket outlives the cluster, and Git still says `orders-g1`. What happens depends on how that generation began:

* **with `initdb`:** the database is there, **empty and ready**, and every WAL is refused with `Expected empty archive`. The old backups are safe, but the new data has no backup. Argo CD shows it as *Healthy* today, because
  our health rule looks only at the phase. So 1.5b changes that rule: a tenant's database whose archiving fails is *Degraded*, unless it is fenced
* **with `recovery`:** the restore is refused, and no empty database appears

In both cases the next step is a person's: a pull request with the next generation, which is either restored from the last one or begins empty.

**The limit of this design:** a pull request is for everybody who deploys that folder. If several people run the same public repo on their own kind clusters, a restore of one of them can't be in it, because the others don't have
that backup. That concerns our examples, whose data can be made again.

**The platform's own six databases on kind stay as they are:** `cnpg-backups.sh` chooses their generation and restores them by itself. It has to, and it has to read the files on the host: it decides before Argo CD is installed, and
RustFS doesn't run yet. It is for kind only, and no tenant's database gets into its list.

### EKS
* **Tenants:** the same manifests. One Pod Identity association for the ServiceAccount `orders` is enough for all generations.
* **The platform's databases:** they keep their names, because network policies and settings use them. Their generation is the value `databases.<name>`, which the root Application has already (ADR 0013). For dev and prod it comes from
  the installation's configuration repo, so a restore is a pull request there. Today the value on the cluster wins over the one from the file; for dev and prod the file has to win. D.6 builds this.
* **After the loss of a whole cluster, the tenants come last.** Otherwise their programs start to write into empty databases that have no backup. Nothing has to be paused for that, because a new cluster has no tenants until
  `deploy-argo-cd.sh` gets their documents:
  1. the next generations of the platform's databases into the configuration repo, then `deploy-argo-cd.sh` **without** `TENANTS_DIR`
  2. the pull requests with the next generations of the tenants' databases, merged
  3. the check: no database in the tenants' repos has a name that is already a folder in its bucket. If one has, its pull request is missing
  4. `deploy-argo-cd.sh` again, with `TENANTS_DIR`

### Two rules for the policies
Both mistakes are silent today, and both destroy backups:

* **The archive of an existing database can't be changed.** Barman looks for an empty folder only once, before the first WAL. In the trial a running database got the folder of another one, and wrote its WAL between that one's. Both
  reported that archiving works.
* **`cnpg.io/skipEmptyWalArchiveCheck` is refused.** It turns that check off.

They refuse something that the contract `v1alpha1.3` allows. We propose to treat them like a closed security hole (ADR 0014, point 12): at once, and before the first real tenant has a database.

## Decided by the owner
On 2027-01-01, all six as proposed:

1. **Option 1, with the generation in the name of the database.**
2. **After a rebuild of a kind cluster, the databases of tenants don't come back by themselves,** unlike the platform's six: somebody makes a pull request. To do it automatically, the deploy script would have to find the backups
   and a mutating policy would have to change the tenants' databases on their way in. That is possible later, and it is a second mechanism.
3. **The platform's own six databases stay as they are.** On kind the script, on EKS the configuration repo (D.6). Generations in their names too would change network policies, volumes and settings of six products.
4. **A tenant may restore and switch alone,** with a merge in its own repo. Nothing is lost by it, because the old database stays until the owner confirms its deletion.
5. **The backups of an old generation stay until the new one has backups for the whole retention time** (7 days on kind). Then the owner deletes them, with a command that shows the folder and asks for its name. Not a rule of the
   bucket that deletes by age: if backups stop unnoticed, it would delete the last good one.
6. **The three pull requests are the "workflow" of the plan.** An Argo workflow is used only for the drill, because it changes nothing that Git describes. The restore as an Argo workflow with approval is step 9.2.

## Trial
On 2027-01-01, on a throwaway kind cluster on the workstation (Kubernetes 1.37.0, one node, amd64), deleted afterwards. It had CNPG 1.30.0, the Barman plugin 0.16.0 with cert-manager, which it needs, PostgreSQL 18.4 and RustFS 1.0.7. The databases
were tiny and had one instance. Manifests were applied with server-side apply, as Argo CD does.

**Generations next to each other**

| Case | Result |
|---|---|
| 1000 rows deleted by mistake, then `orders-g2` restored to just before that | ready after 37 s with all 1000 rows, and without the row that was written later. `orders-g1` ran on |
| both with the same ServiceAccount, `ObjectStore` and password | works. Each has its own folder |
| the Service selects `orders-g2`, while a program opens a new connection for every write | no error in 675 writes |
| the same, with a connection that stays open | **it stayed on `orders-g1`**, also during the 12 s after that one was told to hibernate. CNPG waits up to 180 s for open connections |
| `orders-g1` fenced | the open connection was ended at once |
| the way back: `orders-g1` woken up | ready after 11 s, with its data |
| a program that checks the certificate (`verify-full`) | with CNPG's own certificates it refuses the new generation. With one certificate for both it works |
| a clean stop, then a restore without a time | nothing lost: write 228 was the last one confirmed, and it was there. 43 s in total |
| a restore from a generation without a base backup | fails: `no target backup found` |
| a drill: the newest backup into a third database that archives nothing | ready after 51 s, data right, no new file in the bucket, deleted after 3 s. It reports `ContinuousArchiving: True`, although it archives nothing |

**The same name again**

| Case | Result |
|---|---|
| namespace deleted, same manifest with `initdb` | *Ready*, phase `Cluster in healthy state`, **empty**. `ContinuousArchiving` is `False`: `Expected empty archive` |
| that database deleted | its pod was still stopping after more than 90 s, because it can't archive its last WAL. CNPG's limit is 30 minutes |
| a restore into a name that was used | refused. It stays in `Setting up primary` |
| `serverName` of a running database changed to a new folder | accepted. The new folder has WAL but no base backup, so it can't be restored until the next one |
| changed to the folder of another database | **accepted, and the WAL went between the other one's** |
| the two rules above as a `ValidatingAdmissionPolicy` | both mistakes are refused, a new and an unchanged database are accepted |

**The mutating policy**

| Case | Result |
|---|---|
| `request.uid`, `now()` | don't exist there |
| the ID and the creation time of the new object | not set yet |
| the creation time of the namespace | accepted when the policy is created, and then an error for every database: Kubernetes checks it as a time but delivers a text. With `dyn()` it works |
| the ID of the namespace, with `dyn()` | works: `orders-g1-ff8b7a60`. Applying the same manifest again changes nothing |
| namespace deleted, same manifest | `orders-g1-1f1f0b36`: **empty, *Ready*, and archiving works** |

### Assumptions
* **Nothing of this ran on EKS.** That one Pod Identity association is enough for all generations follows from the ServiceAccount and from CNPG's documentation.
* **Argo CD wasn't in the trial.** In the trial, CNPG reported `Cluster in healthy state` for the fenced database. That Argo CD makes *Healthy* of it, and *Suspended* of a sleeping one, was read in our health rule, and the order of
  the waves in Argo CD's source. 1.5b has proven both: see "As built".
* **The controller was only thought through,** not built. The realm reconciler of ADR 0015 has about 250 lines for a much smaller task.
* That the plugin doesn't clean up old folders was read in its source (`retention.go`), not waited for.
* A restore takes longer with real data. Nobody has measured how long. For large databases on EKS, volume snapshots may be better (D.6).
* Databases with a standby weren't tried.

## As built (1.5b)
The decision stands. `scripts/staging/database-test.sh` proves it on a kind cluster with Argo CD: backup, drill, restore, the switch and back, clean-up, and the same repos on a cluster that was made again. In the switch, the old database had stopped
before the Service changed, and a program with an open connection wrote into the new one about a second later. This is what the build has added to the decision or made more precise:

* **A grant of its own for the account of a database:** `buckets[].databases` in the tenant's document. So a policy can refuse every pod with that account that CloudNativePG didn't make. With only `readWrite`, nothing says which account belongs to a
  database and which to a program.
* **The archive of a database is checked for everybody,** the tenant, Argo CD and administrators, and it can't be removed either. An `ObjectStore` can't get another address, because that moves the archives of all its databases.
  Only CloudNativePG and the group for emergencies are left out.
* **Certificates:** a tenant may have an `Issuer` (`selfSigned` or `ca`) and `Certificate`s from it. Not from the platform's issuer: it would make one for any name.
* **The databases are in the last wave.** Only during a switch the new one is in wave 0 and the old one in wave 1, before the Service. So a restore that takes an hour, or a database that fails, holds up nothing else.
* **Argo CD waits until the old database has really stopped.** The health rule calls a fenced one *Healthy* only when no instance is ready any more, and *Progressing* before that. So the Service never moves while the old one still takes writes.
* **A fenced database never falls asleep.** CloudNativePG 1.30 first waits until its pod is ready, and a fenced one never is. So the pull request that puts the old database to sleep also takes the fence away. It then runs once more for about half a
  minute, while the Service leads to the new one.
* **CloudNativePG doesn't show why the archive is refused,** only `exit status 1`. `Expected empty archive` is in the log of the container `plugin-barman-cloud`. Argo CD and the hourly check say to look there.
* **No object may have the name of a database.** CloudNativePG makes a Role and a RoleBinding with it. The drill's workflow had a Role with the same name at first, and the restore waited without an end.
* **The way back is a pull request of its own.** `git revert` of the switch has the wrong order: the old database would be in the last wave, and the Service would lead to one that is still stopped.
* **The check for databases without backups** is a job every hour in `cnpg-system`. It looks at the platform's and the tenants', and at the last restore drill. It is the alert for the platform's own databases, where *Degraded* would stop the rollout.
* **The check for names that were used before** only names them, on kind at the beginning of `deploy-argo-cd.sh`. It doesn't stop the deployment: one tenant would keep all others out.

## In a chart (1.6)
The chart [`platform-db`](../../infrastructure/charts/golden-path/README.md) makes all of this from a list of generations, so each pull request of a restore is one to three values. What is different from 1.5b:

* **A generation that is out of Git isn't refused, it stays** (`Prune=false`, `Delete=false`). Before, Argo CD tried to delete it, the policy refused, and every sync of the unit failed until the owner had confirmed it. Now the unit is *OutOfSync*, and
  everything else in it goes on being deployed. The policy is the same.
* **The order follows from the values.** The chart sets the waves, and refuses a switch while the old database still runs. **`git revert` of the switch is still wrong,** and the chart can't see it: the values are then the same as before the switch, where
  the restored database runs next to the old one. The way back is `inUse: g1` with `state: stopped` for `g2` (`back.patch`).
* **Data checksums are on** for new databases. An existing one keeps what it has.

## Consequences
* A restore is a reviewed change with a history, the same on kind and on EKS, and nobody needs a laptop or rights in the cluster for it. Only the deletion needs the owner.
* During a restore there are two databases, so the quota of the namespace needs room for both.
* **Programs must use the Service `orders`,** never `orders-g1-rw`. A network policy or a dashboard that selects `cnpg.io/cluster: orders-g1` has to change with the switch, or selects a label of our own.
* A restore needs somebody who writes the three pull requests correctly. The golden-path chart (1.6) should reduce each of them to one or two values.
* **A database without any backup looks fine:** CNPG reports `ContinuousArchiving: True` for it too. So the golden path has backups on, and a check has to look for databases without them (1.5b).
* The policies protect the objects in the cluster, not the files in the bucket. Any pod that uses the ServiceAccount `orders` can delete its backups. So it is only for
  the database: programs run with a ServiceAccount of their own, and the golden-path charts do that by default (1.6). That helps against mistakes and against a program that was taken over, but not against somebody who can write the
  tenant's manifests. On EKS, versioning of the bucket would help (D.6).
* **Hard to change later:** the name as the generation, because programs and folders depend on it, and the shared ServiceAccount. **Easy to change:** who writes the pull requests, and a controller on top.

## References
* `scripts/bootstrap/cnpg-backups.sh`; the health rule for databases in `infrastructure/bootstrap/values.yaml`; `infrastructure/charts/platform-tenant/templates/_policies-tenant.tpl`
* [ADR 0013](0013-installation-settings-and-product-dependencies.md), point 10; [ADR 0014](0014-workload-tenancy-and-delivery-contract.md)
* CNPG 1.30: *Recovery*, *Fencing*, *Declarative hibernation*, and *Security* for the shared ServiceAccount
* Barman plugin 0.16.0: `internal/cnpgi/common/wal.go`, `internal/cnpgi/instance/retention.go`. Argo CD 3.5.2: `gitops-engine/pkg/sync/sync_context.go`
* Plan steps 1.5a, 1.5b, 1.6, 9.2 and D.6
