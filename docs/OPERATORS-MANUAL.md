# The operator's manual

> **Placeholder.** The manual is step 11.0b of [the roadmap](roadmap/PLAN.md), and is written when the large parts of the platform are done. It will have 20 to 50 pages and 14
> chapters, which the plan lists. Until then, this file keeps the material that is already known. Whoever writes the manual works it into the chapters, and then this note goes.

## Material for the chapters: who decides what, and where

For whoever runs an installation of the platform, and for whoever brings workloads to one. It says who is responsible for what, where each decision is
written down, and how it gets from there into the running products. The details are in [TENANTS.md](../infrastructure/TENANTS.md) (what a tenant may do),
[AUTH.md](../infrastructure/AUTH.md) (how each product signs in) and [IDENTITIES.md](../infrastructure/IDENTITIES.md) (who exists, and how to add somebody).

Where it belongs:
* **Chapter 2, the ideas behind the platform:** A, B, C, J
* **Chapter 5, daily work, with users and roles:** E, F, K
* **Chapter 8, adding a tenant:** D, G, H, I. The steps, and the runbook for removing one, are in [ADDING-A-TENANT.md](../infrastructure/ADDING-A-TENANT.md)
* **Chapter 11, security:** F, G, I
* **The end of the manual:** the table of who may do what, which is in the plan with step 11.0b

**Planned** marks what is decided but not built yet, and **still open** what the step has to settle first. Everything else works today on kind. On EKS, tenants haven't been tried.

## A. Who is who

* **The project** writes this public repo. It has no access to anybody's installation.
* **The operator** runs one installation: a cluster, its configuration repo, its Keycloak and its secrets. Whoever installs the platform is the operator of that
  installation, and decides everything in it. It can be one person or a team. Some of our documents say *the owner* or *the platform's owner*: for an installation, that is the operator.
* **A tenant** is a team or repo that brings workloads into an installation, within limits that the operator sets
  ([ADR 0014](adr/0014-workload-tenancy-and-delivery-contract.md)). A tenant is not a person, and not a customer with an installation of their own.
* **People** sign in through Keycloak. Groups decide what they may do.
* **Programs** have an identity of their own each: a Keycloak client, a ServiceAccount or a database user. None uses a person's.

## B. Where each decision is written down

| Decision | Where | Who changes it |
| --- | --- | --- |
| Which products exist, how they are set up, the platform's roles and groups | this repo | the project, by pull request |
| Domain, products and sizes of an installation, and who has an SQL user of their own in ClickHouse | `<env>/settings.yaml` in the operator's private configuration repo | the operator |
| Which tenants there are, and what each may use | `<env>/tenants/<tenant>/tenant.yaml` in the same repo | the operator. A tenant can propose a change by pull request |
| What a tenant runs, and its clients, topics and routes | the tenant's own repo, public or private | the tenant, within its document |
| Which people exist, and who is in which group | Keycloak's database | the operator |
| The values of secrets | kind: Secrets in the cluster, which the scripts generate. EKS: AWS Secrets Manager. The secrets of tenants' clients and SQL users: generated in the cluster. Those of tenants from outside: [section G](#g-secrets) | the operator, or nobody, because a program generates them |

Two things are never in this repo or a tenant's: **secrets** and **people**. Git has the name of a secret and the name of a group, not the value and not the members. The one list of people in Git is in the operator's private settings: who has an SQL user in ClickHouse.

After a change to this repo, Argo CD does the rest. After a change to the configuration repo, the operator also runs `deploy-argo-cd.sh <env>`, because only the script reads that repo.
After a change to a tenant's repo, Argo CD does the rest, as the tenant's own account.

## C. How Keycloak gets its content from Git

Keycloak doesn't read Git. Argo CD makes Kubernetes objects of the files, and two programs in the cluster bring them into Keycloak through its API.

```mermaid
flowchart LR
  subgraph git [Git]
    R["realm-import.yaml<br/>roles, groups, scopes"]
    C["keycloak-client.yaml<br/>of each product"]
    D["tenant.yaml<br/>configuration repo"]
    T["KeycloakOIDCClient<br/>tenant's repo"]
  end
  subgraph cluster [Namespace keycloak]
    RI[KeycloakRealmImport]
    OC[KeycloakOIDCClient]
    CM["ConfigMap<br/>tenant-NAME-realm"]
    OP[Keycloak's operator]
    RR[keycloak-realm-reconciler]
  end
  R -- Argo CD --> RI
  C -- Argo CD --> OC
  T -- "Argo CD, as the tenant's account" --> OC
  D -- "deploy-argo-cd.sh, Argo CD" --> CM
  RI -- "once, creates the realm" --> OP
  OC -- "always" --> OP
  RI --> RR
  CM --> RR
  OC -- "only the device login" --> RR
  OP --> K[(Keycloak)]
  RR -- "every 30 s, only adds" --> K
```

* **The realm:** [`realm-import.yaml`](../infrastructure/environments/kind/keycloak/manifests/realm-import.yaml) has the platform's roles and groups, and which roles get into tokens. The operator of
  Keycloak (a program, not the person of section A) reads it once, when it creates the realm.
* **Clients:** each product has its own in its `keycloak-client.yaml`, with the roles of its service account ([ADR 0004](adr/0004-product-owned-keycloak-clients.md)).
  Keycloak's operator keeps them as they are in Git: it also takes away a role that Git doesn't have any more.
* **The rest:** `keycloak-realm-reconciler` adds what Keycloak's operator can't: new roles and groups in a realm that exists, and the device login
  ([ADR 0015](adr/0015-keycloak-realm-reconciler.md)). **It never takes anything away.** A role or group that leaves Git stays in Keycloak until the operator deletes it there.
* **Not from Git:** people, who is in a group (except the test users on kind), and passwords. What somebody takes away in the console comes back if Git has it. What somebody adds there stays, and nothing reports it.

The examples in karchistrate-workloads aren't tenants yet. Their scripts still create roles with Keycloak's admin account. That ends with step E.9 of the roadmap.

## D. One client for each way of signing in

A Keycloak client is the identity of a program. Every application has its own, and a second one if it signs in in a second way. `spark` runs jobs and has a secret, `spark-history` is a web page, and
`spark-connect` is for people on a command line and has no secret, because a program on somebody's laptop can't keep one.

What that gives:
* **Own rights.** The client of ClickHouse can read the lakehouse, the one of Spark can write it
* **Own secret.** If one leaks, one is replaced
* **A name to check.** A token says which client it is for. Kafka uses it as the user's name, and its ACLs and logs have it
* **Own ways in.** Only the logins and redirect addresses that it needs

### How a tenant gets its own

1. **The operator allows a part of the names** in the tenant's document, and runs `deploy-argo-cd.sh <env>`:

   ```yaml
   keycloak:
     clients: [wl-]                                        # names of its clients begin with this
     realmRoles: [wl-ledger-reader]                        # all that its service accounts may have
     roles: [{name: wl-ledger-reader, description: Reads the ledger}]
     groups: [{name: wl-ledger-readers, roles: [wl-ledger-reader]}]
     clientSecrets: [{name: ledger, namespaces: [wl-ledger]}]
   ```

   `check-tenants.py` refuses a prefix that the platform or another tenant has.
2. **The platform creates** the roles and groups, and generates the secret `<tenant>-ledger`. It is in `keycloak` for Keycloak, and in `wl-ledger` for the tenant's pod. No person has to see or copy it.
3. **The tenant writes the client** as a `KeycloakOIDCClient` in its own repo ([example](../infrastructure/TENANTS.md#keycloak-for-a-tenant)). It can have as many as it needs.
4. **Kubernetes checks each one** before it is stored: the name, the redirect addresses, the roles and the name of the secret have to be within the document. Otherwise it is refused, with the reason.
5. **Keycloak's operator creates it.** The operator of the installation has nothing to do, for this client or the next one.
6. **People get in by a group.** The operator puts them into `wl-ledger-readers`.

So the tenant decides which clients it has, and the operator decides what they may reach and who may use them.

## E. People

**No person is in a public repo, and no user is created for a tenant.** One person is one user in the realm `platform`, whatever they use. Groups decide the rest.

To add somebody:
1. **Create the user** with its groups: `scripts/keycloak/user.sh create <env> --username <name> --groups <a,b>`. It asks for what is missing, and for the password.
   **Always name the groups:** without `--groups`, the user is an administrator of Argo CD. Or use Keycloak's
   console. An installation with a company directory connects that instead, and creates nobody by hand
   ([AUTH.md](../infrastructure/AUTH.md#where-a-domain-controller-or-corporate-idp-would-plug-in)).
2. **The groups** are in [IDENTITIES.md §3](../infrastructure/IDENTITIES.md#3-human-sso-which-group-grants-what), and those of a tenant in its document. Give people groups, never roles.
3. **Three products need one step more,** because a Keycloak group isn't enough for them: Polaris needs a *principal* with the user's name, ClickHouse a SQL user if somebody wants a desktop client instead of
   Grafana, and Substrate an access policy.

**An SQL user in ClickHouse,** for DBeaver or `clickhouse-client`: add the person to your settings file and run `deploy-argo-cd.sh <env>`. Everybody is a reader; with `admin`, they may switch to `clickhouse_admin`.

```yaml
global:
  settings:
    clickhouse:
      people: [{name: ann, admin: true}, {name: bob}]   # lower-case letters and digits
```

`kubectl -n clickhouse logs job/clickhouse-people` says whom it made, and whom it couldn't. The cluster makes the password. Read it once, give it to the person, and they keep it in a password manager:

```bash
kubectl -n clickhouse get secret clickhouse-person-ann -o jsonpath='{.data.password}' | base64 -d; echo
```

**Read it again after a rebuild of the cluster,** which makes new passwords, and after you changed one. A change of the settings leaves the passwords of the others as they are. To change one, delete it, and let the Job `clickhouse-people` run again:

```bash
kubectl -n clickhouse delete secret clickhouse-person-ann
kubectl -n argocd patch application <env>-clickhouse-people --type merge -p '{"operation":{"sync":{}}}'
```

More, also if that Job fails: [platforms/clickhouse/README.md §14](../platforms/clickhouse/README.md#14-desktop-sql-clients).

**To let somebody read a tenant's data,** put them into the tenant's group with a role of `grafana.roles`. That is all: this one role gives the sign-in to Grafana and the tenant's data in ClickHouse and Polaris.

To take access away, take the person out of the group, or delete the user (`user.sh delete`). It applies at the next sign-in, or at once when the operator ends the session in the console. The principal
and policy of step 3 have to be deleted too, and the SQL user goes when you take the person out of the settings. Grafana keeps a user of its own for everybody who signed in once. If you delete somebody in Keycloak and create them again with the same name, Grafana refuses the sign-in
until you delete the old user there, under *Administration → Users*.

Who may approve an agent's action is such a group as well, and always the operator's decision ([TENANTS.md](../infrastructure/TENANTS.md#an-approval-gate)).

## F. What somebody may do inside a product

Three layers, and each has its own place:

* **The limits of a tenant:** which databases, topics, consumer groups and tables it may touch at all. In its `tenant.yaml`, which the operator reviews. The platform and its policies enforce them.
* **Programs:** each has an identity of its own, with rights inside those limits.
* **People and the agents that act for them:** their user and groups are in Keycloak. The product turns a role of the token into rights, as far as it can.

Keycloak says **who** it is and which roles they have. **What** a role may do is decided in the product, and written down in Git:

| Product | Rights of programs | Rights of people |
| --- | --- | --- |
| Kafka | ACLs in a `KafkaUser` with the client's name. A tenant writes its own, within `kafka.prefixes` and `kafka.operations` | none: people don't sign in to Kafka |
| Polaris (the lakehouse catalog) | a tenant's: `polaris.catalogs` in its document. The platform's: [`polaris.json`](../infrastructure/environments/kind/polaris/manifests/config/files/polaris.json): which principal has which role, and which privileges the role has on a catalog | the same file, and the group for the realm role. **Both** are needed |
| ClickHouse | a tenant's: `clickhouse.databases` in its document. The platform's: SQL files in [`access/files/`](../infrastructure/environments/kind/clickhouse/manifests/access/files/), with one SQL user per workload, and its role | in Grafana by group. Each organization in Grafana reads through **one** ClickHouse user, so everybody in it sees the same databases |
| OpenSearch | a tenant's: `opensearch` in its document. The platform's: roles in the product's configuration | roles in the product's configuration, mapped from realm roles |
| Buckets | a tenant's: `buckets` in its document (on kind). Under `databases`, accounts that only a database may use. The platform's: [`iam.yaml`](../infrastructure/environments/kind/rustfs/manifests/iam.yaml) | – |
| Web pages behind a sign-in | – | the group, yes or no |

### Polaris

A sign-in has to pass two gates: the principal exists in Polaris and has the role there, and the token has the realm role `polaris-<role>`. The role then has privileges on a catalog, a namespace or a table,
for example `TABLE_READ_DATA`. Polaris 1.8 doesn't create a principal at the
first sign-in, so somebody has to. Today there are three roles, `lakehouse-admin`, `-writer` and `-reader`, and **each is for the whole catalog**.

* **A tenant has a catalog of its own,** and these roles say nothing about it. Each of its clients has a role of its own, `polaris-<client>`.
* **Don't give a tenant `polaris-lakehouse-reader` or `-writer`** in `keycloak.realmRoles`: with it, its programs read the tables of everybody in the shared catalog. The writer could even change the catalog's settings.
* The job that applies `polaris.json` only adds. A privilege that leaves the file stays in Polaris until somebody revokes it. The jobs for tenants do take away.

### ClickHouse

The open-source version can't check Keycloak's tokens: that is a feature of ClickHouse Cloud, and the [pull request](https://github.com/ClickHouse/ClickHouse/pull/140370) for
the open-source version is open (January 2027). So programs have a SQL user with a password, and people come through Grafana. A role has its rights from one `GRANT … WITH REPLACE OPTION` in the SQL files, so a right
that leaves Git is revoked.

* **People can't be told apart inside ClickHouse.** What `clickhouse_reader` may read, everybody in `clickhouse-users` can read. The databases of a tenant aren't in that role. They are in the tenant's own organization in Grafana, which has its
  own SQL user
* **What a table may be made of** is a right too. ClickHouse has engines that connect to other servers, and its default gives them to everybody who can create a table. Here only the role `table_engines` has any, and
  only those that store their data in ClickHouse
* A finer rule, for single tables, columns or rows, is possible in SQL, and is written in the same files

### What a tenant can ask for

[ADR 0017](adr/0017-data-grants-for-tenants.md) has the reasons, and [TENANTS.md](../infrastructure/TENANTS.md#data) what a program does with it.

```yaml
polaris:
  catalogs:
    - {name: wl-lake, readWrite: [wl-sink], read: [wl-report]}                       # client IDs of the tenant
clickhouse:
  databases:
    - {name: wl_ledger, readWrite: [wl-ledger/ledger], read: [wl-platform-mcp/mcp]}  # the platform creates these SQL users
grafana:
  roles: [wl-ledger-reader]                                                          # who has this role reads all of it
```

* **Names** begin with the tenant's prefix, and **rights** are only `read` and `readWrite`. The platform translates them into privileges and SQL. Before anything is deployed, `check-tenants.py` refuses a name that isn't the tenant's.
* **No SQL in the document.** A field like `grant: "SELECT ON …"` would be run by ClickHouse's administrator. One wrong line, and a tenant reads or deletes the data of another one.
* **No names of Polaris roles or privileges either.** With `CATALOG_MANAGE_CONTENT` or `CATALOG_MANAGE_ACCESS`, a tenant could give itself everything else.
* **Something finer** (a table, a column, rows) is a pull request for the platform's files at first. If several tenants need the same, it becomes a field.
* **What doesn't belong in the document** is what changes with the daily work: tables, topics, index mappings, replicas. The owner reviews the document, so it should have only what needs a review.
* **Taking a grant away revokes it** and deletes no data. To delete the data of a tenant that is gone: `clean-tenant.sh tenant`.

**What happens in Grafana when a tenant is added.** Grafana maps roles to organizations in one setting, and ignores all of it while one of the organizations is missing. So the platform makes the new organization first, and only then gives
Grafana the new setting. Nobody else notices a new tenant, except that Grafana gets a new pod.

## G. Secrets

A tenant gets two kinds of secrets, and writes neither of them itself:

* **Those that the platform generates:** for its Keycloak clients and its SQL users. Nobody has to do anything.
* **Those from outside,** like the key of an API. You write the value, and the tenant's document says which of its namespaces gets a copy ([ADR 0018](adr/0018-secrets-for-tenants.md)):

  ```yaml
  secrets:
    - {name: github, namespaces: [wl-platform-mcp]}
  ```

**Where the value is:** in one place outside of Git, and only the operator of the installation writes it. For the tenant `acme`:

| | The value | The copy in each namespace of the list |
| --- | --- | --- |
| kind | the Secret `github` in the namespace `tenant-acme-vault` | the Secret `acme-github`, with the same keys |
| EKS | `<namePrefix>/tenants/acme/github` in AWS Secrets Manager, one JSON object | the same |

A **vault namespace** is an ordinary Kubernetes namespace with nothing in it but one tenant's secrets. The platform makes it. No pod runs there, and the tenant has no rights in it. It has nothing to do with the product HashiCorp
Vault. The products on kind do the same on a smaller scale, with their Secret `<product>-local-vault`.

### Give a tenant a secret
1. Put the entry into its document and run `deploy-argo-cd.sh <env>`. On kind it says which secrets have no value yet. Everything else of the tenant works without it.
2. **On kind,** write the value. This asks for it, so that it is neither on the screen nor in the shell's history. For a second key, repeat `--from-file`, each with a file:

   ```bash
   printf 'token: '; read -rs value; echo; printf %s "$value" | kubectl -n tenant-acme-vault create secret generic github --from-file=token=/dev/stdin; unset value
   scripts/bootstrap/local-vaults.sh snapshot kind   # saves it for a rebuild of the cluster, outside of Git. Every deploy-argo-cd.sh does it too
   ```

   **On EKS:**

   ```bash
   printf 'token: '; read -rs value; echo; printf %s "$value" | jq -Rs '{token: .}' \
     | aws secretsmanager create-secret --name <namePrefix>/tenants/acme/github --secret-string file:///dev/stdin; unset value
   ```
3. The copy is there after at most 7 minutes, and a changed value after at most 5 on kind and 15 on EKS. At once: `kubectl -n wl-platform-mcp annotate --overwrite externalsecret acme-github force-sync=$(date +%s)`.

**To change a value:** on kind `kubectl -n tenant-acme-vault delete secret github`, then step 2 again. In between, the copies keep the old value. On EKS `aws secretsmanager put-secret-value --secret-id …` instead of `create-secret --name …`.
A pod that reads the secret only at its start has to be restarted.

**To take one back:** take it out of the document and run `deploy-argo-cd.sh <env>`. The copy is deleted, and the value stays in the vault. To delete that too, on kind, delete what was saved with it:
otherwise the next `deploy-argo-cd.sh` brings it back.

```bash
kubectl -n tenant-acme-vault delete secret github && rm -f local_mount/local-vaults/tenant-acme-vault.github.yaml
```

If somebody may have seen the value, change it at its source.
With a whole tenant, `clean-tenant.sh tenant` deletes the vault on kind and what was saved of it. In AWS you delete the secrets yourself.

**The platform's own secrets on EKS** are in the same Secrets Manager. Its store `aws-secrets-manager` accepts only the namespaces of the platform, by name. A new product adds its own ([ADDING-A-PRODUCT.md](../infrastructure/ADDING-A-PRODUCT.md)).

## H. The network

Shared services like Kafka, Polaris or ClickHouse accept connections only from namespaces that they know. The platform's own are listed by name in the product's files. For tenants there is no list,
because every new tenant would be a change to many files of the platform.

* **A label on the namespace decides.** The operator reviews `access: [kafka, polaris]` in the tenant's document, and the platform turns it into labels `access.platform.karchistrate.dev/<service>`. A tenant can't set one: it has no right to create or
  change a namespace. Every namespace gets its own list, so only what needs Kafka can reach Kafka. [TENANTS.md](../infrastructure/TENANTS.md#shared-services) has the values.
* **What needs no entry:** a namespace with `runs: [kafkaConnect]` gets Kafka, and one that is named in a bucket, a database of ClickHouse or an index of OpenSearch gets that service.
* **The network isn't the permission.** It only says who may knock. What a program may do is decided by its identity, as in section F.
* **Two services have no sign-in, and so the network is all there is.** *Jaeger's* entrance for traces: with `traces` a tenant can send traces under any name, but read none. That is accepted. *Prometheus:* whoever reaches it reads the metrics of everybody, so no
  label opens it for a namespace.
* **Agents and approval gates get no access.** An agent's connections come from Substrate's namespace, so a label on its own would do nothing. Agents use an MCP server, and the access belongs to its namespace.
* **Kafka's CA** comes with the access: a trust bundle puts the public certificate into a ConfigMap. The operator has nothing to do when Strimzi renews it.
* **Hostnames need no label.** The gateways take routes from every namespace (`allowedRoutes: All`), and a policy of each tenant checks the hostname, the path and the backend of every route. Without the grant `gateway`, no hostname is allowed. A label would only say once
  more what the policy says already, and would say less.
* **The accounts of External Secrets** may only `get` the Secrets that they copy. They could `list` all Secrets of a namespace before, and a list has the contents.

To see who has access: `kubectl get namespaces -l access.platform.karchistrate.dev/kafka=true`.

## I. Private tenants

A tenant may have a private repo, and its document is in the operator's private configuration repo. This is what stays private, and what doesn't:

* **From the public: everything.** Nothing about a tenant is in this repo. One exception: on EKS, its hostnames are public DNS records. Don't put anything confidential into a name.
* **From other tenants: contents, not names.** They can't read its secrets, but they see the names and settings of its topics and clients, because these are in shared namespaces. Shared tools don't separate tenants either: whoever
  is in `jaeger-users` sees all traces, and whoever reads Prometheus sees all metrics. Don't give those groups to the people of a tenant if another tenant is confidential.
* **From the operator: nothing.** Whoever administers the cluster, or the AWS account, can read every secret and all data in it. No setting changes that, and where the secrets are stored doesn't either. A tenant has to trust the operator. One that can't needs an
  installation of its own.
* **If only the operator writes secrets,** a tenant has to send theirs to somebody. Use a password manager or something similar for it, never a pull request, mail or chat. **An idea for later,** not agreed: the tenant's own people write the values into their
  own place, and can read nobody else's.
* **On kind,** Secrets aren't encrypted: whoever has the machine has them. It is for development, and not for the real secrets of somebody else.

## J. How the platform uses labels

> **Placeholder.** To be written with the manual (step 11.0b). Below is only what it has to cover.

* **What a label is for here.** Some only describe an object. Others decide something: who may connect, what a program reads, what is deployed first. The reader has to know which is which before they change one.
* **Labels of the platform that decide something,** to start from:
  * `access.platform.karchistrate.dev/<service>` on a namespace opens a shared service (section H)
  * `platform.karchistrate.dev/trust-bundle` and `substrate-trust-bundle` on a namespace bring the CA certificates
  * `platform.karchistrate.dev/tenant` marks what the platform made for a tenant. The tenant's policies select its namespaces by it, and it keeps the pods of other tenants out
  * `platform.karchistrate.dev/clickhouse-client` on a pod lets the platform's own jobs reach ClickHouse
  * `platform.karchistrate.dev/realm-content` on a ConfigMap tells the reconciler to add its content to Keycloak's realm. Who may write one decides which program gets which roles in its tokens
* **Labels of Kubernetes and the products** that the platform relies on, such as `pod-security.kubernetes.io/enforce`, `kubernetes.io/metadata.name`, `strimzi.io/cluster`, `bootstrap.wave` and `app.kubernetes.io/name`.
* **For each one:** who sets it, what reads it, what happens without it, and who is kept from setting it, and how.
* **Labels and annotations.** Kubernetes can select by a label, but not by an annotation. `requires` and `confirm-delete` are annotations.
* **How to look:** the `kubectl` commands that show who has a label, and what selects it.
* **To check first:** whether something reads each label. Nothing in this repo selects by `platform.karchistrate.dev/agent-namespace` or `app-namespace`, so they only describe.

## K. Backups of databases

Every PostgreSQL database copies its changes into a bucket all the time, and all of its data once a day. Why it works the way it does: [ADR 0016](adr/0016-database-backups-and-restores-from-git.md).

| | The platform's own on kind | Those of tenants |
| --- | --- | --- |
| Which backup belongs to which database | [`cnpg-backups.sh`](../scripts/bootstrap/cnpg-backups.sh) chooses a folder for each lifetime | the name of the database is its folder: `orders-g1`, `orders-g2` |
| Who restores | you, with the script | the tenant, with pull requests in its repo ([TENANTS.md](../infrastructure/TENANTS.md#restore-to-a-point-in-time)) |
| After a rebuild of the cluster | they come back by themselves | the tenant merges a pull request ([TENANTS.md](../infrastructure/TENANTS.md#when-the-cluster-was-made-again)) |
| Who deletes | you | only you, after the tenant has taken it out of Git |

The platform's own databases on EKS have no backups yet, and neither have buckets for tenants there (step D.6).

### When the alert comes
Every hour the job `database-backups` in `cnpg-system` looks at all databases. If it fails, the alert is `KubeJobFailed`, and the log says what is wrong: `kubectl -n cnpg-system logs -l app.kubernetes.io/name=database-backups --tail=50`

* **It comes 15 minutes after the job has failed. On kind nobody gets a message:** it is only in Alertmanager and Prometheus ([monitoring](../platforms/monitoring/README.md)).
* **It ends within about a minute when the failed job is gone.** That happens by itself after 90 minutes. Or delete the job when the cause is fixed: `kubectl -n cnpg-system get jobs`, then `kubectl -n cnpg-system delete job <name>`.

| What it says | What it is, and what to do |
| --- | --- |
| `has no backup` | nobody has set one up. Set it up, or write down why it needs none: the annotation `platform.karchistrate.dev/no-backup: "<reason>"` |
| `can't archive`, and the log of the container `plugin-barman-cloud` says `Expected empty archive` | its name was used before, for example before the cluster was rebuilt. It is **probably empty, and the data is in the old folder**. Don't delete the folder. The tenant makes the pull request of *When the cluster was made again* |
| `can't archive`, for another reason | the bucket can't be reached, or its rights are missing: `kubectl -n <namespace> logs <database>-1 -c plugin-barman-cloud`. The changes stay in the database's volume until it works again, and can fill it |
| `has no ScheduledBackup`, `has no base backup`, `has no new base backup since …` | `kubectl -n <namespace> get backups,scheduledbackups`, and look at the last one that failed |
| `the last restore drill …` failed, or is too old | **the backup may be useless.** `kubectl -n <namespace> get workflows -l platform.karchistrate.dev/restore-drill`, then the message of the step that failed |

### Before and after a rebuild of the cluster
1. Before: to lose nothing, a tenant puts its database to sleep first. Otherwise the last 5 minutes can be missing.
2. After: `deploy-argo-cd.sh kind` names the databases of tenants that have a backup from before. They need their pull request. To look at any time: `scripts/bootstrap/check-database-names.sh <folder with the tenants' documents>`.
3. On EKS the tenants come last: first the platform without `TENANTS_DIR`, then the pull requests and this check, and then the tenants.

### Delete old backups
Nothing deletes the folder of an old generation by itself. `scripts/bootstrap/clean-tenant.sh backups <namespace> <ObjectStore>/<database>` does, on kind, and only when the next generation has backups for the whole retention time.
