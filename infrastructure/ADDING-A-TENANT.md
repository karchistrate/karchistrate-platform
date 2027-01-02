# Adding and removing a tenant

For the operator of an installation: how to let a team or repo in, how to change what it may do, and how to remove it. Step 5 is for the tenant itself.

A tenant is one document, `<environment>/tenants/<tenant>/tenant.yaml`, in the installation's private configuration repo. It never goes into this repo. The platform makes the rest from it. This page has the order of the steps. The details are elsewhere:

* What a tenant may do, each grant, and how to read a refusal: [TENANTS.md](TENANTS.md)
* Who decides what: [OPERATORS-MANUAL.md](../docs/OPERATORS-MANUAL.md). What the deploy script does with a tenant: [bootstrap/README.md](bootstrap/README.md#tenants)
* Why it is built like this: [ADR 0014](../docs/adr/0014-workload-tenancy-and-delivery-contract.md)

**Tested on kind only.** On EKS nobody has tried tenants yet, and buckets for them don't work there (step D.6 of the [roadmap](../docs/roadmap/PLAN.md)).

* [Add a tenant](#add-a-tenant)
* [Change a tenant](#change-a-tenant)
* [Tokens, as they work today](#tokens-as-they-work-today)
* [Remove a tenant](#remove-a-tenant), and [what happens to its data](#what-happens-to-the-data)

## Add a tenant

The examples use the tenant `acme` with one program, `shop`.

### 1. Ask the tenant
* Which Git repo and branch? Is the repo private?
* Which units? A unit is a folder that is deployed by itself, in a namespace of its own. Agents need a namespace without other programs.
* Which services, data and hostnames does each unit need, and which addresses on the internet?
* Where do its images come from?
* Which secrets does it bring, like the key of an API? Only the names. The values never go into a repo, an issue or a chat.

### 2. Choose the names
**They can't be changed later.** Topics, buckets, indices and databases can't be renamed, only copied.

* **The tenant's name** has at most 20 characters. It can't be `kind`, `dev`, `prod`, `tenant` or `ex`, or begin with one of them and a dash. It also can't overlap with another tenant's: `acme` and `acme-shop` can't both exist.
* **The prefixes** of namespaces, Kafka users, clients and hostnames end with a dash (`acme-`), those of topics with a dot (`acme.`). Best is the same word everywhere.
* **A unit's namespace** is the first prefix and the name of its folder: `apps/shop` runs in `acme-shop`. So two units can't have the same folder name, also not in different repos.

### 3. Write the document
`kind/tenants/acme/tenant.yaml` in the configuration repo. This is the smallest useful one:

```yaml
apiVersion: config.autonomous.karchistrate.dev/v1alpha1
kind: Tenant
metadata:
  name: acme                     # the same as the folder
spec:
  description: The shop of Acme
  environment: kind              # one document for each environment
  sources:
    - repoURL: https://github.com/acme/workloads.git
      revision: main
      units: ["apps/*"]          # each apps/<unit>/deploy/envs/kind
  grants:
    autonomy: A0                 # required. Nothing enforces it yet (phase 5 of the roadmap)
    namespaces:
      prefixes: [acme-]
      names:
        - name: acme-shop        # apps/shop
      quota: {pods: 10, cpu: "1", memory: 2Gi, storage: 10Gi}   # for each namespace, not for all together
    images:
      repositories: [ghcr.io/acme/apps/]
```

Add only what a unit needs now. Everything else can come later, without an interruption:

| The unit needs | Field under `grants` | Details |
| --- | --- | --- |
| another namespace | `namespaces.names` | |
| agents, Spark or Kafka Connect | `runs` of the namespace | [bootstrap/README.md](bootstrap/README.md#tenants) |
| Kafka, Polaris or ClickHouse, or to send traces | `access` of the namespace. Kafka also needs `kafka` | [Shared services](TENANTS.md#shared-services) |
| a hostname | `gateway.hostnames` | [What the policies allow](TENANTS.md#what-the-policies-allow) |
| people who sign in, or a program with a token | `keycloak` | [Keycloak for a tenant](TENANTS.md#keycloak-for-a-tenant) |
| buckets, indices, catalogs, ClickHouse, Grafana | `buckets`, `opensearch`, `polaris`, `clickhouse`, `grafana` | [Data](TENANTS.md#data) |
| a PostgreSQL database | `buckets` with `databases`, and `secrets` | [A database and its backups](TENANTS.md#a-database-and-its-backups) |
| a secret from outside | `secrets` | [Secrets from outside](TENANTS.md#secrets-from-outside) |
| an address on the internet | `egress.origins` | [What the policies allow](TENANTS.md#what-the-policies-allow) |
| a person who approves an action | `gate` of a namespace | [An approval gate](TENANTS.md#an-approval-gate) |

A document with every grant is in [`schemas/v1alpha1/examples/`](schemas/v1alpha1/examples/kind/tenants/workloads/tenant.yaml). The schema is [`tenant.json`](schemas/v1alpha1/tenant.json).

### 4. Check, merge and deploy
Check it without a cluster. The folder has the documents of all tenants, because they are also compared with each other:

```bash
scripts/staging/check-tenants.py kind <configuration repo>/kind/tenants
```

Merge it in the configuration repo. For dev and prod, the script takes only what is on `main` there, so check out `main`. On kind it takes any folder. Then, with the same `SETTINGS_FILE` and other variables as always:

```bash
export TENANTS_DIR=<configuration repo>/kind/tenants
scripts/bootstrap/deploy-argo-cd.sh kind --check   # shows what would change, and ends with 1 if something does
scripts/bootstrap/deploy-argo-cd.sh kind
```

* **Export `TENANTS_DIR` for every later run too.** Without it, the tenants are taken out of the root Application.
* **For a private repo,** set `TENANT_REPO_CREDENTIAL_ACME` in the first run: a read-only token for `https://`, or a private key for `ssh://` and `git@`. In the variable's name, the tenant is in capitals, with `_` for `-`.
* **Read the lines after `Tenants:`** at the end. They name a grant whose product isn't deployed, a repo that can't be read, and a secret without a value.

Then do what Git can't:

1. **Write the values of its secrets:** [OPERATORS-MANUAL.md, section G](../docs/OPERATORS-MANUAL.md#give-a-tenant-a-secret). Until then, only the pods that need them wait.
2. **Put people into the tenant's groups:** [OPERATORS-MANUAL.md, section E](../docs/OPERATORS-MANUAL.md#e-people).
3. **On kind without DNS for the domain,** when a unit with a hostname is deployed: run `kind/scripts/quickstart.sh hosts` again, or `kind/scripts/use-cluster.sh` as you did before. It takes the names from the routes on the cluster, and writes them into `/etc/hosts`.

### 5. The first unit, in the tenant's repo
Two files in `apps/shop/deploy/envs/kind/`. `Chart.yaml`:

```yaml
apiVersion: v2
name: shop
version: 0.0.0
dependencies:
  - {name: platform-app, version: 0.1.0, repository: "oci://ghcr.io/karchistrate/charts"}
```

`values.yaml`:

```yaml
platform-app:
  name: shop
  image: ghcr.io/acme/apps/shop:1.4.0
```

The program has to listen on port 8080 and answer 200 on `/healthz`. Both can be changed, in `port` and `probes`. What else the charts can do, and how to use one that isn't published yet: [golden-path/README.md](charts/golden-path/README.md). Plain manifests work too.

After the merge, Argo CD finds the folder by itself. From now on the tenant needs nobody for a change within its grants.

### 6. Look at the result

```bash
kubectl -n argocd get applications.argoproj.io -l platform.karchistrate.dev/tenant=acme
kubectl get namespaces -l platform.karchistrate.dev/tenant=acme
```

* `tenant-acme-base`, `tenant-acme-delivery` and `acme-shop` are *Synced* and *Healthy*. `tenant-acme` is among the namespaces: it has the tenant's account, and nothing of the tenant runs there.
* **No `acme-shop`?** The folder isn't on the branch in `revision`, doesn't match `units`, or the repo can't be read: `kubectl -n argocd describe applicationset tenant-acme`.
* **Something is refused:** [How to read a refusal](TENANTS.md#how-to-read-a-refusal).
* **`tenant-acme-delivery` is *Degraded*:** usually a job for its data failed. [Data](TENANTS.md#data) says where the logs are.

## Change a tenant

A pull request for the document, then the same two commands as in step 4. The tenant can propose the change, and the operator decides.

* **More rights** work after the run. If a unit was refused before, and Argo CD has stopped trying, sync it once or push a new commit.
* **Fewer rights:** the right ends, and the objects and the data stay. A program that still needs the right fails.
* **A namespace that is taken out** stays with everything in it, until you [remove it](#one-namespace).
* **A rename** is a new name next to the old one: add a second prefix, copy the data, then remove the old one. The first prefix in the list decides the namespace of every unit, so another order moves all of them at once.

## Tokens, as they work today

> Roadmap step 1.8 changes this part. Until it is done, this is what the operator has to know before the first tenant with people or agents.

A token is **for** the service that is named in it, its *audience*. Not every service looks at that yet:

| Who checks the token | Looks at the audience? |
| --- | --- |
| the gateway, for a `platform-app` with `callers: jwt` and for a `platform-mcp` | **yes** |
| OpenSearch, for the token of a ServiceAccount or an agent; RustFS | **yes** |
| agentgateway's general rule for Keycloak's tokens; OpenSearch, Polaris and Kafka for Keycloak's tokens | **no:** they take a token that was made for another client, and then look at its name or roles |

* **What follows for a tenant with a sign-in:** its client can ask for the scope `microprofile-jwt`, and then the token has the platform roles of whoever signs in. If an administrator of OpenSearch signs in to the tenant's program, that program holds a token that OpenSearch could accept as an administrator's. It also needs network access
  to OpenSearch, which the grant `opensearch` gives. This is read from the configuration, not tried.
* **Until 1.8:** let in only tenants whose programs you trust with such a token. Don't sign in to a tenant's program with an account that has a platform role. Use one that is only in the tenant's groups.
* **An agent uses its own identity,** and not that of the person who talks to it. Everybody in the group `kagent-users` can use every agent of the installation, also this tenant's, and so can do what the agent can do.

More: [AUTH.md §7](AUTH.md#7-known-gaps--hardening-backlog) and [IDENTITIES.md §7.6](IDENTITIES.md#user-token-passthrough-is-not-oauth-obo).

## Remove a tenant

**Taking something out of Git deletes nothing.** The second step is [`scripts/bootstrap/clean-tenant.sh`](../scripts/bootstrap/clean-tenant.sh). It shows the cluster and what it will delete, and you have to type the name. **There is no way back.** It refuses what is still in Git, because that would come back.

| You want to | Do this |
| --- | --- |
| stop it now, and decide later | [Stop a tenant](#stop-a-tenant) |
| delete one database | [Deleting a database](TENANTS.md#deleting-a-database) |
| delete one program | [One unit](#one-unit) |
| delete one namespace | [One namespace](#one-namespace) |
| delete everything | [The whole tenant](#the-whole-tenant) |

### What happens to the data

"Stays" means that it is still there, and that somebody has to delete it later. Where only the tenant's own programs had access, nobody can use it in the meantime.

| Data | `unit` | `namespace` | `tenant` |
| --- | --- | --- | --- |
| PostgreSQL databases, with their volumes | deleted | deleted | deleted |
| **The backups of these databases,** in the tenant's bucket | stay | stay | **deleted on kind,** with the bucket |
| Volumes that the unit has as a manifest | deleted | deleted | deleted |
| Volumes that a `StatefulSet` made by itself | stay | deleted | deleted |
| Kafka topics, with their messages | deleted | the units went first | deleted |
| Clients in Keycloak | deleted | the units went first | deleted |
| Roles and groups of the tenant in Keycloak | stay | stay | deleted |
| Buckets, indices in OpenSearch, tables in Polaris, databases in ClickHouse, the organization in Grafana with its dashboards | stay | stay | deleted |
| The values of its secrets from outside | stay | stay | deleted on kind, also the copy on the operator's machine. They stay on EKS |

**What no command deletes,** not even `tenant`:

* **ClickHouse's backups of the tenant's databases.** They are in the platform's own bucket. The daily job deletes old backups only for databases that still exist, so these stay **without an end**. Delete them yourself, [below](#afterwards).
* **Files of its catalogs on EKS,** in the lakehouse bucket, and **its secrets in AWS Secrets Manager.** The script says where they are.
* **OpenSearch's snapshots** on dev and prod. They expire by themselves, after 14 and 30 days.
* **What Substrate keeps of its agents:** the agent's template was still there an hour after the cleaning on kind, and the empty atespace, which has the name of the namespace, stays. The state of sessions stays too, if nobody [deletes them first](#before-you-delete).
* **Traces, metrics and logs** in the platform's shared tools, until they expire there.
* **People.** They are users of the installation and not of the tenant. They only lose the tenant's groups.
* **The tenant's Git repo and its images.**

### Before you delete
1. **Agree with the tenant** on a date, and on what has to be kept. After `tenant`, only what was copied out is left, and ClickHouse's backups.
2. **Stop what writes,** or the copy is older than the data. The tenant does that in its repo, for example with `replicas: 0`. The databases have to run for the copy.
3. **Copy what has to be kept to a place outside of the tenant:**
   * **PostgreSQL:** one file for each database. A backup in the tenant's bucket isn't enough, because on kind it is deleted too:

     ```bash
     kubectl -n acme-shop exec shop-db-g1-1 -c postgres -- pg_dump -Fc -d <database> > shop-db.dump
     pg_restore --list shop-db.dump | head   # the file can be read
     ```

   * **ClickHouse:** `scripts/clickhouse/restore.sh backup acme_shop`. This backup outlives the tenant ([how to restore](../platforms/clickhouse/README.md#10-backups-and-restore)).
   * **Buckets, indices, catalogs, topics and dashboards:** the platform has no script for them. The tenant copies them with its own programs, while they still have their rights.
4. **If it has agents,** delete their kagent sessions first, or their state is left over: [`scripts/kagent/sessions-as.sh`](../scripts/kagent/sessions-as.sh).
5. **Look which cluster `kubectl` uses:** `kubectl config current-context`.

### Stop a tenant
Nothing is deleted except the tenant's account, so Argo CD can't change anything for it any more. **Its programs go on running.**

1. Take its document out of the configuration repo, merge, and run `deploy-argo-cd.sh <env>`. Otherwise the account comes back.
2. `kubectl delete namespace tenant-acme`

To go on, or to clean up later, put the document back and run `deploy-argo-cd.sh <env>`. Argo CD deletes with that account, so without it `unit` refuses, and so does `tenant` as long as there are units.

### One unit
1. The tenant takes the unit's folder out of its repo, and merges. The unit goes on running.
2. `scripts/bootstrap/clean-tenant.sh unit acme shop`

The namespace stays. If nothing else will run there, go on with the next part.

### One namespace
1. Remove its [unit](#one-unit).
2. Take the namespace out of the document, also where `buckets`, `secrets` and other grants name it. Merge, and run `deploy-argo-cd.sh <env>`.
3. `scripts/bootstrap/clean-tenant.sh namespace acme-shop`

An approval gate goes the same way.

### The whole tenant
The units' folders may stay in the tenant's repo, and you don't have to remove units and namespaces first.

1. Do what is in [Before you delete](#before-you-delete).
2. **Take the folder `<env>/tenants/acme` out of the configuration repo,** merge, and run `deploy-argo-cd.sh <env>`. At the end it says that the tenant has no document and is still there. Everything still runs.
   * **If it was the last tenant,** Git doesn't keep the empty folder, and the script stops with `is no folder`. Then run it without `TENANTS_DIR`.
3. **Delete it:**

   ```bash
   scripts/bootstrap/clean-tenant.sh tenant acme
   ```

   Read the list before you type the name: units, namespaces, buckets, tables with their rows, indices, roles and groups. Save the output. On EKS it is the only place that says where the files of the catalogs are.

**If it stops halfway,** it says what couldn't be deleted. Repair that, and run the same command again. The account and the policies go last, so that this works. One exception: roles and groups that Keycloak didn't delete are named once, and the next run doesn't find them. Delete those in Keycloak's console.

### Afterwards
1. **Is anything left?** All of these should find nothing:

   ```bash
   kubectl get namespaces -l platform.karchistrate.dev/tenant=acme
   kubectl -n argocd get applications.argoproj.io,applicationsets.argoproj.io,appprojects.argoproj.io,secrets -l platform.karchistrate.dev/tenant=acme
   kubectl get validatingadmissionpolicies,validatingadmissionpolicybindings -l platform.karchistrate.dev/tenant=acme
   ```

2. **ClickHouse's backups,** as soon as nobody needs them. For each of its databases:

   ```bash
   scripts/clickhouse/restore.sh list acme_shop
   scripts/clickhouse/restore.sh delete acme_shop
   ```

3. **On EKS,** its secrets in AWS Secrets Manager, and the files of its catalogs in S3.
4. **Credentials that somebody else gave out:** revoke the token for its Git repo, and the keys of its secrets from outside.
5. **People who only used this tenant:** `scripts/keycloak/user.sh delete <env> --username <name>`.
6. **In Keycloak,** roles and groups that were taken out of the document before it was removed. The script knows only those that the document had last.

A new tenant may have the same name later. On kind it starts with nothing of the old one, except what you left in this list, and what [no command deletes](#what-happens-to-the-data).
