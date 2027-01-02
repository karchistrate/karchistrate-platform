# 0014. Workload tenancy and the delivery contract

* **Status:** Accepted (owner, 2026-12-31)
* **Date:** 2026-12-31
* **Roadmap step:** 1.1 (built in 1.2 to 1.4d)
* **Decides:** D8 (how a tenant's applications are delivered) and D10 (how many namespaces). D11, the policy engine, was decided for 1.3: Kubernetes' own policies
* **Corrected:** 2026-12-31 after building it in 1.2 (owner agreed): what waits for a tenant's health, names that overlap, and the order of cleaning up a tenant. Again on
  2026-12-31 while building 1.3a (owner agreed): one set of policies per tenant and not one for all, a grant for image registries, who confirms the deletion of a database. Again on 2026-12-31 while building 1.3b: what it
  said about example 08
* **Amends:** [ADR 0013](0013-installation-settings-and-product-dependencies.md): an installation's configuration repo also has its tenants

## Context
A **tenant** is a team or a repo that delivers into one installation of the platform, within limits that the platform's owner sets. The first one is
karchistrate-workloads. A paying customer is something else (Phase S).

Today a workload outside of the platform's own repo is an example. Its scripts run as an administrator: they create objects in the namespaces of Kafka and
Keycloak, and Argo CD applies the rest with rights on nearly everything. That is fine for our own examples. It isn't for agents that write
their own deployments (Phase 7).

The plan (§1.5) had the pattern *the platform owns tenancy, tenants own delivery*: a document per tenant with its grants, and
Applications that Argo CD applies with the tenant's rights. Three things have changed since:

* **This repo is public and installed by others.** The plan put the tenants into `infrastructure/tenants/`. Every installation would get ours.
* **ADR 0013** replaced the include list. The root Application renders a chart from one installation's settings and products.
* **1.0d4** showed on EKS that one Application that never gets healthy stops the whole rollout.

## Options

### Where the tenant documents live

| Option | For | Against |
|---|---|---|
| **In this repo** (the plan) | one repo | everybody's installation gets our tenants, or everybody has a fork. D63 rules out forks |
| **In the installation's configuration repo** ★ | it exists since 1.0c: private, one per owner, with the settings and products. This repo has only the schema, the charts, the policies and an example | the owner of an installation keeps a second repo, as for dev and prod already |
| **In the tenant's own repo** | nothing to coordinate | the tenant would set its own limits |

### How they reach the cluster

| Option | For | Against |
|---|---|---|
| **A. `deploy-argo-cd.sh` puts them into the root Application's values**, like the settings ★ | validated before anything changes; one wrong document changes nothing; the chart knows the tenants when it renders kagent, Strimzi and Spark, which need their namespaces; no token for a private repo in the cluster | a changed grant needs a merge **and** a run of the script, like every setting |
| **B. Argo CD reads the configuration repo** (`tenantsRepoURL`, an ApplicationSet with a Git generator) | a merge is enough | the root chart doesn't see the tenants, so kagent's, Strimzi's and Spark's lists would need a second mechanism. In the trial one malformed document stopped the changes of *all* tenants. The cluster needs a token for the private repo |

### Who applies a tenant's manifests (D8)

| Option | For | Against |
|---|---|---|
| **1. ApplicationSets of the platform, with sync impersonation** ★ | the tenant can't choose its project, destination or account; a unit is a folder | a feature that Argo CD calls beta |
| **2. ApplicationSets of the tenant in its own namespace** (*apps in any namespace*) | a tenant decides how it delivers | more to secure: the tenant writes Applications, and each check of theirs has to be right. For a second human team |
| **3. The project's limits only**, without impersonation | nothing new | the project's list of kinds counts for all its namespaces: who may write a `KafkaTopic` into `kafka` may write every kind on that list there |

### How many namespaces (D10)

| Option | For | Against |
|---|---|---|
| **One per unit**, created by the platform from a list ★ | rights, quotas and Substrate's authorization are per namespace; the owner sees every one before it exists | a new unit needs a line in the tenant document |
| **One per unit, created for each folder** in the tenant's repo | a new unit needs nothing | unlimited in number and cost. The lists of kagent, Strimzi and Spark can't follow |
| **One per tenant or system** | fewer namespaces | all units share their Secrets, quota and rights. An agent could read a database password of another unit |

## Decision
**The tenant documents are in the installation's configuration repo, and the deploy script passes them on (A). The platform's ApplicationSets deliver, as an
account of the tenant (1). A namespace per unit.**

### The document
1. **`<environment>/tenants/<tenant>/tenant.yaml` in the configuration repo**, next to that environment's settings: one document per tenant and environment. So a grant can be
   tried in dev without giving it in prod, and a tenant without a document isn't let into that environment. A document says which environment it is for, so a
   copy in the wrong folder is refused. **This repo has no tenant, and none is the default.** Otherwise every stranger's cluster would run what is on the `main` of our
   karchistrate-workloads. Examples for kind and dev are in
   [`infrastructure/schemas/v1alpha1/examples/`](../../infrastructure/schemas/v1alpha1/examples/kind/tenants/workloads/tenant.yaml); nothing deploys them.
2. **The schema is [`tenant.json`](../../infrastructure/schemas/v1alpha1/tenant.json).** A grant that isn't in the document isn't given, and an unknown field is an
   error. `check-tenants.py` also checks what a schema can't: names are within the tenant's prefixes, and prefixes don't overlap with those of
   another tenant or with the platform's own names. The names of tenants can't overlap either: the unit `b-c` of a tenant `a` and the unit `c` of a tenant `a-b` would both be the
   Application `a-b-c`. So `a` and `a-b` can't both be tenants, and `kind`, `dev`, `prod`, `tenant` and `ex` are refused as names, because names of the platform and of the examples
   begin with them. **The schema is meant to grow:** a new grant is a new optional field, and existing documents stay valid (point 12).
3. **`deploy-argo-cd.sh` validates the documents** and puts them into the values of the root Application, **in every environment: kind, dev and prod**. For dev and prod it takes only
   committed files and records the commit, and `--check` compares them with the cluster, all as for the settings. On kind any folder will do.
4. **No domain, bucket name of AWS or account is in a document.** It says `wl-*`, and the installation makes `wl-*.<domain>` of it.

### The delivery
5. **Two Applications of the platform per tenant,** which the root chart renders from a template, not from a file in `appsets/`:
   * *base*, before all products: the namespaces with their quota, limits and network rules, and the tenant's account with its rights there
   * *delivery*, after all products: the rights in the namespaces of products, the worker pools for agents, the project `tenant-<name>`, and the
     ApplicationSet of the units

   The namespaces come first because kagent, Strimzi and Spark create Roles in them. Neither is in a RollingSync, but both are in a sync wave of the root
   Application, and Argo CD waits for the health of a wave. So a health rule in Argo CD's settings makes every Application with a tenant's label count as healthy **for the root**; its
   own status stays true. If a product is faster than *base*, its sync is retried. Both have a project of their own (`tenancy`), which can create only the kinds that they need.
6. **One ApplicationSet per tenant** finds its units by their folders, `<unit>/deploy/envs/<environment>`. The project, the destination and the account
   are written in it, not read from the tenant's repo. There is no matrix over all tenants: an error in one part of a matrix is an error of the whole ApplicationSet (`matrix.go`), so one
   unreachable repo would stop the changes of every tenant. Two settings protect what is deployed: `applicationsSync: create-update` never deletes an Application, and `preserveResourcesOnDeletion: true`
   keeps its objects if somebody deletes it.
   * **A private tenant repo needs a token for Argo CD.** It is never in the document. The platform puts it into a repository Secret with `project: tenant-<name>`,
     so that the token is for this tenant only. Argo CD's Git generator accepts such a Secret because the project isn't templated. `deploy-argo-cd.sh` names a repo that it
     can't read. karchistrate-workloads is public and needs none. The Secret doesn't protect the content: Argo CD's cache is per repo, not per project. What
     keeps a tenant out of another one's repo is `sourceRepos` in its project, which comes from its document.

### The account (impersonation)
7. **One account per tenant, `tenant-<name>/deployer`,** in a namespace where the tenant can't run anything. In one of its own namespaces, any of
   its pods could use the account. Argo CD's controller may impersonate exactly this account (`resourceNames`), by a Role in that namespace and in no other. There is no
   token to rotate: Argo CD sends the account's name with its own credentials.
8. **The account has the listed kinds in the tenant's namespaces, and single kinds in namespaces of products** (`KafkaTopic` and `KafkaUser` in `kafka`). It has no
   `bind` or `escalate`, so it can't hand out more than it has, and no `deletecollection`. It can't write Secrets, SecretStores, namespaces, quotas, WorkerPools or anything of Argo CD.
9. **Existing applications keep Argo CD's own rights:** each of today's projects maps all destinations to `argocd-application-controller`.
   First comes the mapping, then the switch. `enabled` and `enforced` are both written out as `true`.

   This is needed. With impersonation on, an Application whose project has no `destinationServiceAccounts` **doesn't sync any more**
   (`controller/sync.go`, and the trial). `enforced: false` would avoid that, but then a tenant with a forgotten mapping would get Argo CD's rights,
   and only a line in the log would tell. CI has to check that every project has a mapping (1.2).

### The namespaces
10. **The platform creates every namespace, from the list in the document.** Its name is the tenant's prefix and the unit's folder: `apps/ledger` is in `wl-ledger`. A
    unit may have more than one, for parts that need different rights.
11. **A namespace with agents has only agents.** Substrate's worker pod runs as root with `SYS_ADMIN`, without seccomp and AppArmor, and with a folder of the
    node (`workerpool_apply.go`, 1.0.1). Its image is a field of the `WorkerPool`: whoever may write one can take over the node. So the platform creates the
    `WorkerPool`, and the tenant creates no pods there. All other namespaces of tenants refuse such pods (Pod Security, `baseline`).

### The version of the contract
12. **`apiVersion` says what fits together, a Git tag says what is there.** The contract is the schemas, the names and labels that tenants rely on, the rights of
    the account, and the policies.
    * Something new and optional: the next tag, `contract-v1alpha1.<N>`
    * A document or manifest that was right would be refused: a new `apiVersion`, and the platform reads both until no tenant uses the old one
    * Closing a security hole is the exception: at once, and announced in the release notes

    From the first tag on, CI validates the examples of the last tag with the new schema, so that a change can't break existing documents by accident (1.3).

    karchistrate-workloads pins a tag in `platform-contract.lock`, and its CI checks against that. The cluster shows its own version in a
    ConfigMap in `tenant-<name>`. The first tag comes with the policies (1.3).

## What each grant becomes
*RBAC* works from 1.2 on. *Policy* means that RBAC can't check it, because it knows kinds but not names or contents.

| Grant | Enforced by | kind and EKS |
|---|---|---|
| namespaces, quota | the platform creates them | the same |
| Kafka prefix, operations | RBAC for the kinds, policy for names and ACLs, also when something is changed or deleted | the same |
| OpenSearch index pattern | roles in OpenSearch for each tenant ([ADR 0017](0017-data-grants-for-tenants.md)) | the same |
| Polaris catalogs, ClickHouse databases, an organization in Grafana (optional) | a job for each tenant and product ([ADR 0017](0017-data-grants-for-tenants.md)) | the same |
| Keycloak clients, realm roles | RBAC for the kind, policy for names, redirects and roles, also when something is changed or deleted (1.3) | the same |
| realm roles, groups and client secrets of its own (optional) | the platform creates them from the document ([ADR 0015](0015-keycloak-realm-reconciler.md)); `check-tenants.py` for the names, policy for which secret a client uses | the same |
| images (optional) | policy. The installation's own registry is always allowed. The grant adds repositories, for example those that a tenant's own CI pushes to | the same |
| gateway hostnames | policy, because the gateways accept routes from all namespaces | the policy is the same. kind has a list of hostnames (`KIND_HOSTNAMES`), on EKS ExternalDNS makes a public record for every one |
| buckets | the object store | **different:** RustFS's `iam.yaml` and web identity on kind; Terraform and a Pod Identity role per ServiceAccount on EKS |
| secrets from outside (optional) | the platform creates the store and the copies ([ADR 0018](0018-secrets-for-tenants.md)); `check-tenants.py` for the namespaces and names | **different:** a vault namespace on kind, Secrets Manager with a path of the tenant on EKS |
| egress | for agents: Substrate, and policy for the `EgressPolicy`. **For other pods only "the internet or not":** a NetworkPolicy doesn't know hostnames | the same rules, but another network plugin |
| an approval gate (`gate` of a namespace, optional) | the platform creates it, with three policies for every caller ([ADR 0011](0011-approval-gates-for-application-workflows.md#gates-of-tenants-step-13b)) | the same |
| autonomy | the charter compiler and policy (Phase 5) | the same |

**Secrets on EKS needed a change first** (done in 1.4d, [ADR 0018](0018-secrets-for-tenants.md)). The store `aws-secrets-manager` had no `conditions`, so an `ExternalSecret` in any namespace can read
every secret of the platform, before it had them. And a `SecretStore` without `auth` uses the AWS role of External Secrets itself (its documentation, `aws-access.md`). So the
platform's store has `conditions`, and tenants can't create stores.

**The policies are Kubernetes' own** (`ValidatingAdmissionPolicy`, D11), so nothing runs for them in the cluster, and nothing can be down. They cover route hostnames,
Kafka names and ACLs, Keycloak clients, `NetworkPolicy`, image registries, what a tenant's objects make the platform's operators and gateways do, and the deletion of databases. What each one allows is in
[TENANTS.md](../../infrastructure/TENANTS.md). Until all of 1.3 is verified, only dummy tenants are let in.

**In `kafka` and `keycloak`, which all tenants share, the policy is the only thing between them.** RBAC gives a tenant every object of the kind there, also those of others and of the
platform. So a policy for a shared namespace has to (each point was tried, see Trial):
* check **create, change and delete**, and on a change the old and the new object
* check **the name that counts**. A `KafkaTopic` has a second one, `spec.topicName`: `wl.x` can stand for a topic of somebody else
* find the tenant by its account, and **refuse an account without a grant**
* **not depend on an object that can be missing.** With the grants in a ConfigMap (`paramRef`) and `parameterNotFoundAction: Deny`, a missing ConfigMap also stopped the platform's own
  topics. So the chart writes the grants into the policy when it is rendered

**Each tenant has its own set of policies,** in its two Applications, one sync wave before the rights that they limit. They stay as long as the rights do, and `clean-tenant.sh` deletes them after the account.
This ADR first wanted one policy for all tenants, written from the documents. That can't work with the way a tenant is cleaned up: its document goes first, the policy would then refuse its account, and
Argo CD deletes with that account. A set per tenant also means that a mistake in one tenant's policies stops only this tenant.

In a tenant's own namespaces, a policy goes by the namespace and not by the account, because the tenant's pods can have rights there too.

A policy doesn't see reading: a tenant can list the topics and clients of the others, with their settings but without their secrets. Fine for teams of one owner; for customers it is a
point for S.1.

## Questions

### What if a grant's product isn't deployed?
Example: Kafka, with `products: [kagent]`. A grant is a permission, not a need. It doesn't deploy the product, because then a tenant document would decide what runs. And it
isn't an error, because the same document is used in environments with different products. The chart leaves the grant out, and `deploy-argo-cd.sh` names it. The unit
that needs a topic fails alone, with an error that names the missing kind.

### Can a broken tenant stop the platform?
No, as long as nothing in the platform's order waits for something of a tenant. Argo CD waits for the health of a wave before it starts the next one, so:
* a tenant's units are Applications of a separate ApplicationSet, which the root Application doesn't wait for
* *base* and *delivery* have only files of the platform, and *delivery* is in the last wave. They can still be unhealthy, for example with a unit's repo that can't be read, so the
  health rule of point 5 keeps the root from waiting for them
* a tenant's repo is read only by its own ApplicationSet

The trial also shows the opposite: an ApplicationSet with an unreachable tenant repo in an early wave stopped every product after it.

What remains shared are the nodes, Kafka, Keycloak and Argo CD itself. Quotas limit a tenant's pods, but not its load on those.

### What does a namespace cost?
* **Nothing** without agents.
* **One pod that always runs** with agents, because a worker pool belongs to one namespace. It idles at 1m CPU and 15 MiB.
* On EKS a node takes 29 pods, so four nodes take 116. The core uses about 85. **So there is room for about 30 agent namespaces,** and less with
  every further product. Two more nodes add 58 pods. A setting of the network plugin (prefix delegation) raises the limit; we never tried it.

**This doesn't change D10.** Agents with the same rights may share a namespace; agents with different rights may not (D23). The document shows which
namespaces have agents, so each of these pods is approved.

### Who creates and deletes, and what protects the data?
The platform creates, and **nothing that is taken out of a document or a repo deletes data**:

| Taken away | What happens |
|---|---|
| a unit's folder in the tenant's repo | its Application and everything in it stay. Files inside of a folder that stays are pruned, as everywhere |
| a namespace in the document | it stays with its contents. Argo CD shows that it isn't in Git any more |
| a grant | the right goes at once, the objects stay: topics, clients and buckets |
| the whole tenant | **everything stays, also its rights, and its units are still updated.** The document says who may come in, but taking it away doesn't remove anybody |

**Cleaning up is a second step, on purpose** (tried, see Trial). Taking something out of Git never deletes data. Somebody has to say so:

1. *One object:* take its file out of the unit's folder. Argo CD deletes it. **Only the platform's owner can confirm the deletion of a database**, its backup schedule, its volumes or the store of its backups
   (owner, 2026-12-31): Argo CD is refused until then, and so is an administrator's `kubectl delete`. An agent that merges its own changes can't delete a database alone. The confirmation is an annotation that no
   program's account can set: `clean-tenant.sh confirm`. For emergencies the group `karchistrate:break-glass` is exempt ([TENANTS.md](../../infrastructure/TENANTS.md#deleting-a-database)). A deleted namespace takes its
   databases with it, because deleting a namespace is an administrator's decision already.
2. *A unit:* take its folder out of the repo, then delete its Application **with cascade** (`argocd app delete <tenant>-<unit>`). This deletes all that the unit made, also its topics
   and clients in namespaces of products. `preserveResourcesOnDeletion` doesn't stand in the way: it only means that a plain deletion deletes no objects. If the folder is still there, the
   Application comes back. Objects with `Delete=false` stay until the next step.
3. *A namespace:* take it out of the document, run `deploy-argo-cd.sh`, then delete the namespace with everything in it.
4. *A tenant:* backup, then **take its document away first** and run `deploy-argo-cd.sh`, or the platform makes everything again. That deletes nothing, and the account still works. Then the
   script deletes the ApplicationSet, so that no unit comes back, the units with cascade, the namespaces, the project, and **`tenant-<name>` last**. The units' folders may stay in the
   tenant's repo. The tenant's data goes too: buckets (on kind), catalogs, databases, indices and its organization in Grafana ([ADR 0017](0017-data-grants-for-tenants.md)). Argo CD deletes with the tenant's account too: without that namespace the Applications can't be deleted, and topics and clients would be left over.

**To stop a tenant at once,** without deleting anything, delete only the namespace `tenant-<name>`: the right to impersonate is in it. If its document still exists, take that away first, or the namespace
comes back. To clean up later, put the document back.

The script `scripts/bootstrap/clean-tenant.sh` does this for a unit, a namespace or a tenant: it shows what it will delete, and asks (1.2). A runbook follows (1.7).
`deploy-argo-cd.sh` names every tenant and namespace on the cluster that has no document any more, so that nobody believes they are gone. Buckets on EKS get `prevent_destroy`.

### How is a tenant added to a running platform?
The same way as the first one, at any time and without an interruption:
1. a pull request in the configuration repo with `<environment>/tenants/<tenant>/tenant.yaml`; for a private repo, also its token in the platform's secrets
2. `deploy-argo-cd.sh <environment>`, which checks the document against the other tenants and the platform's names before it changes anything
3. *base*, *delivery* and the units come up by themselves. If the tenant has agents, Kafka Connect or Spark, the script also syncs those products, because their lists of namespaces change

In the trial a second tenant's unit was there within seconds, and nothing of the first one was synced or changed.

### Do the grants cover the examples 01, 08 and 11?
**The examples become a tenant of their own, `examples`, with the prefix `ex-`** (owner, 2026-12-31). They go the same way as a real workload: document, account, policies and
charts, and one of them comes from a private repo. So they show what the platform does, and not a special case of it.

Their own namespaces, topics, clients and routes fit the grants. What doesn't fit, and the step that solves it:

* **All with agents:** they write their own `WorkerPool` → the platform's (1.2). The Role for Argo CD in their namespace isn't needed any more.
* **01:** a throwaway Keycloak user. Not a grant: people aren't a tenant's to create. It stays a step of the test script.
* **08:**
  * its MCP server is already in a namespace of its own, the gate, since E.8 (corrected in 1.3b: this said that it is next to the agent, as in 02, 03, 05 and 07)
  * a realm role for approvers, its group and its place in the token → the platform has one for all gates since 1.3b. *Who* approves stays with the platform
  * the secret of its Keycloak client has to be in the namespace `keycloak`, where a tenant can't write one → 1.4a. The same in 11
  * the approver's account in `argo-workflows-system` and two cluster-wide policies ([ADR 0011](0011-approval-gates-for-application-workflows.md)) → 1.3b, with the gate as
    a part of the platform: the field `gate`. In E.9 the names of its requests and its annotation change
  * Roles that its own pods need (create workflows, write a ConfigMap) → the account has to have these rights itself to hand them out (1.2)
* **11:**
  * names with `ex11.` and `ex-11-…` → the tenant `examples` (E.9)
  * a consumer group of ClickHouse (`clickhouse.ex11_markets`) → groups of the platform's ClickHouse get the tenant's prefix (E.9)
  * bucket policies, Polaris principals and roles, a ClickHouse database and user → optional fields of the document ([ADR 0017](0017-data-grants-for-tenants.md))
  * its console reads `KafkaTopic`s and the cluster's state in `kafka` → a read-only Role with the Kafka grant (1.2)
  * a copy of Kafka's CA → the trust bundle `kafka-ca-bundle`, for namespaces with access to Kafka (1.4b)
  * its own hostname `kafka-lab` → fits, as an exact name
  * network access to Polaris, ClickHouse and RustFS → by label, from `access` and `buckets` in the document (1.4b). Prometheus stays with one named pod

### Does this block Phase S?
No. A pooled customer can be a tenant, and a silo is an installation with its own configuration repo. Four points for S.1: a worker pod per agent
namespace is a cost per customer; all tenants share one Keycloak realm, so a customer with its own needs a new field; and somebody has to write the documents, which
a service would do instead of a person. And tenants can read each other's names in shared namespaces.

## Trial
On 2026-12-31, on a throwaway kind cluster on the workstation (Kubernetes 1.37.0, amd64), deleted afterwards. It had Argo CD 3.5.2 from the real
bootstrap chart with kind's values, its real rights and projects, the real chart `infrastructure/environments` with four small dummy products, and one
dummy tenant. The tenant chart was a prototype.

**Existing applications**

| State | Result |
|---|---|
| impersonation off | all synced |
| on, no mapping | the next commit isn't deployed: `no matching service account found for destination server … and namespace argocd` |
| on, `enforced: false`, no mapping | they sync, as Argo CD's controller. But a tenant project without a mapping then wrote into a namespace of the platform |
| **on and enforced, today's projects mapped to the controller** | **they sync,** and five new versions of the products were rolled out |

**The tenant**

| Attempt | Result |
|---|---|
| deploy into its own namespace, and the one granted kind into a product's | works |
| write into another namespace | refused by the project |
| write another kind into the product's namespace | refused by RBAC. The project alone would have allowed it |
| create a ClusterRole or a namespace | refused by the project |
| choose another project: an `Application` with `project: kind` in its repo | refused by the project. The ApplicationSet reads only folder names from the repo |
| hand out more rights than its account has | refused by RBAC |
| read Secrets, start pods or get a token in `tenant-<name>` | not allowed (`kubectl auth can-i`) |

**Things that go wrong**

| Case | Result |
|---|---|
| five broken units while the platform rolls out | the platform's rollout finished |
| the tenant's repo is gone | its ApplicationSet is Degraded, the platform's rollout finished |
| control: the same in an early wave | the products after it stayed on the old version, until an administrator stopped the sync |
| folder, namespace, grant or tenant taken away | as in the table above; the namespace kept its UID and contents |
| option B, one malformed document | the change of another tenant didn't arrive |

**Policies in a shared namespace.** On a second throwaway cluster (Kubernetes 1.37.0, Strimzi's real `KafkaTopic` CRD, no Argo CD, `kubectl --as` the tenant's account), with
tenants A, B and C, of which C has no grant:

| Policy | Result |
|---|---|
| checks only new objects, and only their Kubernetes name | A can't create `b.new`. But A changed and deleted a topic of B and one of the platform, and created `a.x` for the real topic `b.orders` |
| checks create, change and delete, old and new object, and `spec.topicName` | all of that is refused, also deleting everything at once. A and B can work within their prefixes, B with two of them. C is refused. The platform isn't affected |
| the same, and the ConfigMap with the grants is missing | A is refused, **and so is the platform** |
| one ConfigMap per tenant, selected by label, with `matchConditions` that compare the account | works for A and B. **C isn't checked at all** and took a name of B |
| the grants are written into the policy | works for A and B, C is refused, the platform isn't affected, and nothing can be missing |

**Adding, cleaning up, private repos.** On a third throwaway cluster (Argo CD 3.5.2 from the bootstrap chart, impersonation enforced), with tenants A and B, each with a private repo of its own.
A `Service` stood for an object in a namespace that tenants share:

| Case | Result |
|---|---|
| a private repo without a Secret | the ApplicationSet reports an error, and makes no Application |
| with a Secret for the tenant's project | its units are synced |
| tenant C may use B's repo by its project, but only B has a Secret | **C could read it from Argo CD's cache.** So `sourceRepos` is the limit, not the Secret |
| B is added while A runs | B's unit is synced within seconds; A's objects are the same, without a new sync |
| delete an Application whose folder still exists | its objects stay, and the ApplicationSet makes it again |
| folder out of the repo, then delete with cascade | the unit's objects are gone, also the one in the shared namespace. The one with `Delete=false` and the namespace stay |
| `tenant-a` deleted first, then the Application | **the deletion hangs:** `cannot impersonate`. Everything stays, and is deleted once the account is back |

Learned on the way:
* The account needs `get` on its namespaces, because Argo CD applies Roles with `kubectl auth reconcile`.
* A failed sync isn't tried again at the same commit. After a grant is raised, the unit needs a new commit or a manual sync.
* A changed grant that changes a product's list needs `sync-changed-apps.sh`, as every change without a commit (ADR 0013).
* With impersonation on, Argo CD's UI can't show live objects in `argocd` any more. Applications and their state are still there.
* `project` in a `templatePatch` is ignored by Argo CD on purpose. So **our own Keycloak applications run in the privileged project** and not in `keycloak-tenant`,
  although `kind-keycloak.yaml` says so for six of them, and dev and prod too. 1.2 sets the project in the template.

### Assumptions
* **Nothing of this ran on EKS.** Namespaces, projects, impersonation and policies are parts of Kubernetes and Argo CD, so we expect the same there.
* Buckets through Pod Identity: the mechanism works on EKS for the platform's own controllers (1.0d), but not yet for a workload's bucket.
* The tenant's path in Secrets Manager, `conditions` on the store, and hostnames of tenants through ExternalDNS: read, not tried.
* Pod Security `baseline` fits Spark, Kafka Connect and databases: not tried. That agents work with a `WorkerPool` of the platform, in a namespace without pods of the
  tenant: neither.
* That the policies work on EKS, and the break-glass group there: they are parts of Kubernetes, but it wasn't tried.
* What Spark's operator and kagent do with some fields that the policies refuse was read in their CRDs and charts, not tried. If a field is harmless, it can be allowed later.
* Removing a whole tenant, with its namespaces and buckets, in the order above: the parts were tried, not the whole.
* The trial had dummy products. kagent, Strimzi and Spark with namespaces from a tenant document come with 1.2 and 1.4b.

## Consequences
* **Raising a grant is a pull request in the configuration repo and a run of `deploy-argo-cd.sh`.** Both are a person's decision. An agent may propose it. Everything
  within a grant needs only a merge in the tenant's repo.
* That is slower than a merge alone. If it becomes a burden (Phase 7), a job can run the script after the merge. The documents don't change for that.
* A new unit needs a line in the document. Preview environments (2.4) need namespaces that come and go, so that step has to add them within a prefix and a limit.
* The configuration repo decides who gets which rights. Ours has a ruleset since 2026-12-31: `main` changes only through a pull request. **That isn't enough:** today `deploy-argo-cd.sh` takes any committed
  file, also from a branch, and only warns if it isn't pushed. For tenant documents, and for prod, it has to refuse what isn't on `main` (1.2).
* This repo has the schema, and no private data. Names of teams and repos stay with the owner of the installation.
* **What was allowed can't be refused later without a new `apiVersion`.** So the policies began strict: a field of a gateway that isn't known to be harmless is refused, and allowing it is only a new version.
* All tenants get the same chart, so a mistake in it reaches all of them at once. With one tenant that is no problem. With more, the script can update one first.
* Impersonation is beta in Argo CD, so every upgrade has to repeat the negative tests (1.2 makes them a script).

**Hard to change later:**
* **The prefixes.** Topics, client IDs, buckets and indices can't be renamed, only copied. That is why each prefix is a list: a second one allows a move.
* **The namespace per unit.** Volumes, databases and AWS roles are bound to the namespace.
* **The tenant's name:** it is in the project, the account and the path of its secrets.
* **The fields of the document,** once a second owner uses them.

**Easy to change:** how the documents reach the cluster (A or B), the policy engine, quotas, and the number of agents per namespace.

## References
* The schema, the example and the invalid ones: `infrastructure/schemas/v1alpha1/`. The check: `scripts/staging/check-tenants.py`, `.github/workflows/tenants.yml`
* [ADR 0002](0002-static-applicationsets.md), [0004](0004-product-owned-keycloak-clients.md), [0008](0008-kagent-agents-in-application-namespaces.md),
  [0010](0010-data-plane-grants-for-application-namespaces.md), [0011](0011-approval-gates-for-application-workflows.md), [0013](0013-installation-settings-and-product-dependencies.md)
* Plan §1.5, §1.6, §1.16 and steps 1.2 to 1.7, E.9
* Argo CD 3.5.2: `util/settings/impersonation.go`, `controller/sync.go`, `applicationset/controllers/template/patch.go`, `applicationset/generators/{git,matrix}.go`
