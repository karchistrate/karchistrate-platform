# What a tenant may do

For whoever writes the workloads of a tenant, and for the platform's owner who gives it its grants. A tenant is a team or repo
that brings its own workloads. Its document, `<environment>/tenants/<tenant>/tenant.yaml`, says what it may use
([ADR 0014](../docs/adr/0014-workload-tenancy-and-delivery-contract.md)). How the owner adds or removes one:
[ADDING-A-TENANT.md](ADDING-A-TENANT.md). Who decides what, and what stays private: [OPERATORS-MANUAL.md](../docs/OPERATORS-MANUAL.md).

Three things keep a tenant inside its document:

* **Argo CD's project** `tenant-<tenant>`: which repos, namespaces and kinds
* **The rights of its account** `tenant-<tenant>:deployer`: which kind in which namespace
* **Policies** (`ValidatingAdmissionPolicy`, named `tenant-<tenant>-…`): names and contents, which the other two don't look at.
  Kubernetes checks them itself on every creation, change and deletion. Nothing has to run for them

The kinds are in [`kinds.yaml`](charts/platform-tenant/files/kinds.yaml). What isn't there is refused.

## How to read a refusal

It is in the unit's Application in Argo CD, and `kubectl` prints the same. The last sentence is the reason:

```
ValidatingAdmissionPolicy 'tenant-acme-routes' with binding 'tenant-acme-routes' denied request: The route takes the
hostname iam.example.com, and the grant gateway.hostnames has only acme-*.example.com
```

* **It names a grant** (`gateway.hostnames`): change the manifest, or ask the owner for the grant. That is a pull request for the
  tenant's document and a run of `deploy-argo-cd.sh`.
* **It says that no grant changes it:** there is no way to allow it. The sentence says what to do instead, if there is something.
* **It says that somebody has to confirm:** see [Deleting a database](#deleting-a-database).
* `is forbidden: User "system:serviceaccount:tenant-…"`: not a policy, but a right that the account doesn't have.
* `is not permitted in project`: a kind, namespace or repo that isn't the tenant's.

Argo CD tries a refused sync again up to ten times. After a fix in Git it starts again by itself.

## The charts

[`charts/golden-path/`](charts/golden-path/README.md) has charts for a program, a database, an MCP server and an agent. They know the platform's addresses and certificates, and what they make fits the policies below. Nobody has to use them.

Argo CD gives every unit that is a Helm chart (a `Chart.yaml` in `<unit>/deploy/envs/<environment>/`) these values, as `global.platform`: `environment`, `tenant`, `domain`, `registry` and `snapshots`. So no domain has to be in the tenant's repo.
They win over what the unit has there itself. A `Chart.yaml` that isn't YAML stops changes for all units of this tenant until it is repaired. What runs goes on running.

### A chart and plain manifests in one unit

It isn't one or the other: what the charts don't have goes next to them, in the folder `templates/` of the same unit. Here a database comes from `platform-db`, and a workflow and a Spark job are plain manifests. All of it is in `apps/lake/deploy/envs/kind/`, and runs in `acme-lake`.

```yaml
# Chart.yaml
apiVersion: v2
name: lake
version: 0.0.0
dependencies:
  - {name: platform-db, version: 0.1.0, repository: "oci://ghcr.io/karchistrate/charts"}
```

```yaml
# values.yaml
platform-db:
  name: trades
  generations: [{name: g1}]
  inUse: g1
```

```yaml
# templates/report.yaml
apiVersion: v1
kind: ServiceAccount
metadata: {name: report, labels: {app.kubernetes.io/name: report}}
---
# What Argo Workflows needs of the account of a step.
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: report, labels: {app.kubernetes.io/name: report}}
rules:
  - {apiGroups: [argoproj.io], resources: [workflowtaskresults], verbs: [create, patch]}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: report, labels: {app.kubernetes.io/name: report}}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: report}
subjects: [{kind: ServiceAccount, name: report, namespace: acme-lake}]
---
apiVersion: argoproj.io/v1alpha1
kind: CronWorkflow
metadata: {name: report, labels: {app.kubernetes.io/name: report}}
spec:
  schedules: ["0 6 * * *"]
  workflowSpec:
    entrypoint: report
    serviceAccountName: report
    archiveLogs: false
    templates:
      - name: report
        container:
          image: ghcr.io/acme/apps/report:1.0.0
          args: ["--day", "{{`{{workflow.scheduledTime}}`}}"]   # for Argo, not for Helm
```

```yaml
# templates/bars.yaml
apiVersion: spark.apache.org/v1
kind: SparkApplication
metadata: {name: bars, labels: {app.kubernetes.io/name: bars}}
spec:
  mainClass: com.acme.Bars
  jars: local:///opt/acme/bars.jar
  runtimeVersions: {sparkVersion: 4.0.4}
  sparkConf:
    spark.kubernetes.container.image: ghcr.io/acme/apps/bars:1.0.0
    spark.kubernetes.authenticate.driver.serviceAccountName: spark   # the platform makes this account, for runs: [spark]
```

In `tenant.yaml` this needs `runs: [spark]` for the namespace, and for the database the grants of [A database and its backups](#a-database-and-its-backups). The policies check the plain manifests like those of the chart.

* **A plain manifest has to be in `templates/`.** Next to `Chart.yaml`, Helm leaves it out, and nobody says so. Only a unit without a `Chart.yaml` may have its manifests directly in the folder.
* **Helm reads `{{ }}` in `templates/` first,** and Argo Workflows uses the same signs. So write ``{{`{{workflow.scheduledTime}}`}}``. Without that, the unit isn't rendered.
* **Don't run a program with the account of the database** (`trades` here): that one can delete the backups.

## What the policies allow

**In `kafka`** (needs the grant `kafka`)
* `KafkaTopic` whose name, and `spec.topicName` if it is there, begin with one of `kafka.prefixes`
* `KafkaUser` whose name begins with one of `kafka.users`. Its ACLs name topics, groups and transactional IDs within
  `kafka.prefixes`, with operations of `kafka.operations`, and on the cluster only `kafka.clusterOperations`

**In `keycloak`** (needs the grant `keycloak`)
* `KeycloakOIDCClient` in the realm `platform` whose name begins with one of `keycloak.clients`
* Redirect addresses, web origins and `appUrl` are `https://` with a hostname of `gateway.hostnames`
* Realm roles of `keycloak.realmRoles`, in `serviceAccountRoles`
* The secret of a client is a Secret whose name begins with `<tenant>-`: [below](#keycloak-for-a-tenant)

**In the tenant's own namespaces.** These go by the namespace, so they also apply to what a pod or an operator creates there.
* **Images** come from the installation's own registry, or from a repository of the grant `images.repositories`. That grant is
  optional, and it names a path (`ghcr.io/acme/apps/`), not a whole registry. An object whose operator would choose an image
  itself has to name one: `spec.image` of a `KafkaConnect`, `spec.imageName` of a database, `spark.kubernetes.container.image`
* **Routes** lead from `kgateway-system/platform-gateway` or `agentgateway/agentgateway` to Services of the same namespace, with
  hostnames of `gateway.hostnames`. On agentgateway a route may do without a hostname if its path is `/mcp/<name>` or
  `/mcp/actors/<name>` and the name begins with the tenant's prefix
* **Backends and policies of the gateways** have only the fields that can't reach further than the tenant itself. A backend leads to
  a Service of the tenant or to an address of `egress.origins`
* **Shared services:** which ones a namespace may connect to is in the document, [below](#shared-services)
* **Who connects to a program:** the same namespace, and the platform (gateways, operators, Prometheus). Not the tenant's other namespaces, and not agents: they come through agentgateway, which knows each agent and its tools. A `NetworkPolicy` of
  the tenant can open more, also for agents (the namespace `ate-system`). Then every agent of every tenant can connect
* **To let in less:** rules add up, so a `NetworkPolicy` can't take anything away from the platform's. Pods with the label `platform.karchistrate.dev/own-ingress` are left out of it: nobody can connect to them, except whom a `NetworkPolicy` of the tenant
  lets in. A program that believes its gateway about who is calling needs that. `platform-mcp`, and `platform-app` with `callers: jwt`, do it by themselves
* **The network:** a `NetworkPolicy` may open pods and namespaces. An `ipBlock` is for the internet and needs `egress.origins`. It can
  only say "the internet, on these ports", because a NetworkPolicy knows no hostnames
* **Agents:** their models, MCP servers, skills and `EgressPolicy` lead to Services of the cluster or to `egress.origins`. The snapshots
  of a `Harness` are in the folder of its own namespace: `<location of the installation>/<namespace>/`
* **An approval gate** has only what it needs: [below](#an-approval-gate)
* **Databases** keep the archive of their backups, and `cnpg.io/skipEmptyWalArchiveCheck` is refused: [below](#what-the-platform-refuses)
* **Certificates** come from a CA of the tenant's own, in the same namespace: an `Issuer` with `selfSigned` or `ca`, and no `ClusterIssuer`. They are for
  traffic inside the cluster, like that between a program and its database
* **The label `app.kubernetes.io/name`** on `Deployment`, `StatefulSet`, `Job`, `CronJob`, `Cluster`, `KafkaConnect` and
  `SparkApplication`
* **Not possible:** a priority class, a chosen node, a Service of type `ExternalName` or with `externalIPs`, a dashboard in the
  shared Grafana, a `PodMonitor` for another namespace, and options of Spark with which its operator would use its own rights

Every rule has an example of what is allowed and what isn't: [`tenancy-test/policies/`](../scripts/staging/tenancy-test/policies/).

## Shared services

Kafka, Polaris, ClickHouse, OpenSearch, Jaeger and, on kind, RustFS accept connections only from namespaces with a label,
`access.platform.karchistrate.dev/<service>`. Only the platform sets it, from the tenant's document:

```yaml
namespaces:
  names:
    - name: wl-ledger
      access: [kafka, traces]     # clickhouse, kafka, polaris, traces
    - name: wl-lake
      runs: [kafkaConnect, spark] # kafkaConnect brings the access to Kafka
      access: [polaris]
buckets:
  - {name: wl-lake, readWrite: [wl-lake/sink], read: [wl-ledger/ledger]}   # brings both namespaces the access to buckets
```

A namespace that the document names for a bucket, a database in ClickHouse or an index in OpenSearch has the access to that service by this already ([below](#data)).

* **Without `access`, a namespace reaches none of them.** Give each namespace only what its pods need.
* **It opens the network and nothing else.** What a program may do there is decided by its own identity: a `KafkaUser`, a role in
  Polaris, a user in ClickHouse. `kafka` also needs the grant `kafka`.
* **`traces` is different: Jaeger has no sign-in for what sends traces.** Whoever has it can send traces under any name, also under that of
  another tenant. It can't read any. The address is `http://jaeger-collector.jaeger.svc.cluster.local:4317` (gRPC) or `:4318` (HTTP).
* **Not for agents or an approval gate.** Agents connect through Substrate, not from their namespace: they reach data through an MCP
  server, and its namespace gets the access. An example: `{name: wl-platform-mcp, access: [polaris]}`.
* **Prometheus isn't there,** because it has no sign-in and shows the metrics of everybody.
* **Taken out of the document,** the access ends within seconds for new connections, and the certificate goes.

**The certificates** to verify the services come with the access, each with the key `ca.crt`:

* `kafka`: the ConfigMap `kafka-ca-bundle`. Java clients can read it as it is: `ssl.truststore.type=PEM` and `ssl.truststore.location=<file>`.
  Where `kafkaConnect` runs there is also a Secret of the same name, because Strimzi takes nothing else:
  `tls: {trustedCertificates: [{secretName: kafka-ca-bundle, certificate: ca.crt}]}`
* `clickhouse`, buckets and OpenSearch: the ConfigMap `platform-ca-bundle`
* Polaris and Jaeger are reached without TLS inside the cluster

Strimzi renews Kafka's CA once a year. The new certificate is there after at most 15 minutes, and a program that reads it only at its start has to be
restarted.

## An approval gate

A gate is for an action that an agent may ask for, but that a person has to approve: publish, deploy, delete. It is a namespace in
which one `WorkflowTemplate` of the tenant waits for that person ([ADR 0011](../docs/adr/0011-approval-gates-for-application-workflows.md)).
It needs Argo Workflows. The tenant asks for it in its document:

```yaml
namespaces:
  names:
    - name: wl-notice-gate
      gate:
        template: publish-notice      # the only WorkflowTemplate here
        parameters:                   # what a request says, and what a person approves
          - {name: title, maxLength: 80}
          - {name: text, maxLength: 500}
```

Use a new namespace for it: the rules check requests, not what is there already. `gate` and `runs` exclude each other.

**What the tenant brings,** as a unit in its repo:
* The `WorkflowTemplate`. Its waiting step has fixed names, so that no answer is a rejection, and nobody approves by sending the form unread:

  ```yaml
  - name: approval
    suspend: {duration: 30m}
    inputs: {parameters: [{name: approve-or-reject, default: choose, enum: [choose, approve, reject]}]}
    outputs: {parameters: [{name: approve-or-reject, valueFrom: {supplied: {}, default: no-answer}}]}
  ```

  The step with the action comes after it, with `when: "'{{steps.approval.outputs.parameters.approve-or-reject}}' == 'approve'"`, quotes included
* In each step with a container, `archiveLocation: {archiveLogs: false}`: a gate has no storage for logs. Without this line the pod never starts, so
  a person approves and nothing happens
* A service that makes the requests, for example an MCP server for the agent. Its Role has `create` and `get` on `workflows`
* A Role for the steps' account: `create` and `patch` on `workflowtaskresults`
* More about the template, and what an approver sees: [platforms/argo-workflows/README.md](../platforms/argo-workflows/README.md#approval-gates-of-applications)

**A request** is a `Workflow` with the name `<template>-<20 digits of 0-9a-f>`, `spec.workflowTemplateRef.name`, and the parameters. All of them are
there, as one line of plain text. Take the digits from a hash of the parameters: then the same request can't be made twice. It may have the annotation
`platform.karchistrate.dev/requested-by`, and nothing else. A gate holds 50 requests, the finished ones included; then Kubernetes says
`exceeded quota: platform-quota`. Set a `ttlStrategy` in the template. For the first minutes after Argo Workflows is installed, it says
`status unknown for quota` and refuses every request: it doesn't count them yet. That ends by itself.

**Who approves** isn't the tenant's decision: people in the Keycloak group `approval-gate-approvers`, for all gates of the installation. They get a link from
the tenant's service, `/argo-workflows/workflows/<namespace>/<name>`. No client's service account can have their role.

**What the rules guarantee,** for every caller, administrators included:
* `submit`: a request can't say that it is approved already, and can't be anything else than the one template with its parameters
* `decide`: only Argo's controller and an approver who signed in change a request, and never what was asked for. The tenant can't delete one
* `results`: a step reports only its own result, so it can't report an approval

**What they don't:**
* They don't look at what the template does. One that acts before it asks isn't refused. A gate protects from those who make requests, not
  from whoever writes the tenant's repo
* They don't keep anybody from the action itself. Only the account of the step behind the approval may have the right to it

**Taken out of the document,** a gate loses its rights and its approvers at once. Its rules stay until `clean-tenant.sh namespace` has deleted
the namespace, because what makes the requests is still there.

## Keycloak for a tenant

A tenant writes its clients itself. What else they need is in its document, because it can't write anything else in `keycloak`
([ADR 0015](../docs/adr/0015-keycloak-realm-reconciler.md)):

```yaml
keycloak:
  clients: [wl-]
  realmRoles: [wl-ledger-reader]  # what the service account of a client may have
  roles: [{name: wl-ledger-reader, description: Reads the ledger}]
  groups: [{name: wl-ledger-readers, roles: [wl-ledger-reader]}]
  clientSecrets: [{name: ledger, namespaces: [wl-ledger]}]
```

* **`roles` and `groups`** are the tenant's own. Their names begin with a prefix of `clients`, and a group has only roles of the tenant. The roles are in the
  token of whoever has them: claim `groups`, scope `microprofile-jwt`. But only in the tokens of the tenant's own clients, and of kagent, Grafana and Argo Workflows. **The platform's
  roles are in none of the tenant's tokens**, whoever signs in ([ADR 0020](../docs/adr/0020-tokens-only-for-their-service.md)). **Who is in a group** is the owner's decision, in Keycloak. A service account
  gets such a role only if `realmRoles` has it too
* **A route that takes only tokens for its own program** needs an audience in them. A client with the annotation `platform.karchistrate.dev/token-audience: "true"` has its own name as `aud` in
  its access tokens, within 30 seconds. `platform-app` writes it
* **A program that signs in as itself** has the roles in `serviceAccountRoles`, which have to be in `realmRoles`. **Its client needs `SERVICE_ACCOUNT` as its only flow, or the
  token has no roles:** if people signed in with it too, the program would get these roles in their tokens. For them, make a second client. A role that begins with `polaris-` also gives the tokens the audience `polaris`. Otherwise no service of the platform takes a token of a tenant
* **`clientSecrets`** are generated in the cluster, in no repo and no vault. In this example the tenant `workloads` gets the Secret `workloads-ledger`, key
  `client-secret`, in `keycloak` and in `wl-ledger`. The client names it, and so does the tenant's pod:

  ```yaml
  apiVersion: k8s.keycloak.org/v2alpha1
  kind: KeycloakOIDCClient
  metadata: {name: wl-ledger, namespace: keycloak}      # for the people who use the program
  spec:
    keycloakCRName: keycloak
    realm: platform
    client:
      enabled: true
      loginFlows: [STANDARD]   # DEVICE too, for a command line
      auth: {method: client-secret, secretRef: {name: workloads-ledger, key: client-secret}}
      redirectUris: ["https://wl-ledger.example.com/oauth2/callback"]
  ---
  apiVersion: k8s.keycloak.org/v2alpha1
  kind: KeycloakOIDCClient
  metadata: {name: wl-ledger-job, namespace: keycloak}  # for a job that signs in as itself
  spec:
    keycloakCRName: keycloak
    realm: platform
    client:
      enabled: true
      loginFlows: [SERVICE_ACCOUNT]
      auth: {method: client-secret, secretRef: {name: workloads-ledger, key: client-secret}}
      serviceAccountRoles: [wl-ledger-reader]
  ```

* **To change a secret,** the owner deletes it: `kubectl -n keycloak delete secret <tenant>-<name>`. A new one is there at once, in Keycloak within a minute, and in the
  tenant's namespace within 5 minutes. In between, the client can't sign in. A pod that reads it at its start has to be restarted
* **Taken out of the document,** a role or group stays in Keycloak, with the people in it, until the owner deletes it there. `clean-tenant.sh tenant` deletes
  those that the document has last. A secret is deleted at once in `keycloak`, and the client stops working

## Secrets from outside

The key of an API, or the token of a repo: nobody can generate it, and it must not be in Git. The document has its name and who gets it
([ADR 0018](../docs/adr/0018-secrets-for-tenants.md)):

```yaml
secrets:
  - {name: github, namespaces: [wl-platform-mcp]}
```

* **The value** is written by the operator of the installation, in a place where the tenant has no rights
  ([OPERATORS-MANUAL.md](../docs/OPERATORS-MANUAL.md#give-a-tenant-a-secret)). Tell the operator which keys it needs. Never put it into a repo or an issue.
* **The copy** is the Secret `<tenant>-<name>` in each of these namespaces, here `workloads-github`, with the same keys. A pod uses it like any other Secret. The tenant's other namespaces don't get it.
* **A new value** is in the copy after at most 5 minutes on kind and 15 on EKS. A pod that reads it only at its start has to be restarted.
* **Until the value is there,** the Secret doesn't exist, and a pod that needs it waits (`CreateContainerConfigError`, or `ContainerCreating` for a volume). Nothing else of the tenant waits for it. After that, the copy comes within 7 minutes.
* **Taken out of the document,** the copy is deleted at once.
* A tenant can't write a Secret, a `SecretStore` or an `ExternalSecret`: Argo CD says `is not permitted in project`.

## Data

Who may use which bucket, index, catalog or database is in the document ([ADR 0017](../docs/adr/0017-data-grants-for-tenants.md)). The platform makes what is missing, gives these rights and no others, and takes them away again:

```yaml
buckets:
  - {name: wl-lake, readWrite: [wl-lake/sink], read: [wl-ledger/ledger]}             # <namespace>/<ServiceAccount>
opensearch:
  indexPatterns: [wl-*]
  readWrite: [wl-ledger/ledger]                                                      # <namespace>/<ServiceAccount>
  read: [wl-platform-mcp/mcp]
polaris:
  catalogs:
    - {name: wl-lake, readWrite: [wl-sink], read: [wl-report]}                       # clients of the tenant in Keycloak
clickhouse:
  databases:
    - {name: wl_ledger, readWrite: [wl-ledger/ledger], read: [wl-platform-mcp/mcp]}  # <namespace>/<name>: the platform makes this SQL user
grafana:
  roles: [wl-ledger-reader]                                                          # of keycloak.roles
```

**What belongs here, and what doesn't:** the document says who may read and write which store. Tables, index mappings, topics and the services themselves are the tenant's, in its repo. A new table, or a new program
with an account that the document has already, needs no change of the document.

**How a program signs in:**

| Store | With what | Good to know |
| --- | --- | --- |
| Bucket (kind) | the token of its ServiceAccount, for the audience `rustfs-sts`: `AssumeRoleWithWebIdentity` at `https://rustfs-svc.rustfs.svc.cluster.local:9000`. A pod with this ServiceAccount gets the token, the certificate and the AWS variables by itself, when it is created | the platform makes the bucket. On EKS buckets don't work yet. Java needs its own trust store ([platforms/rustfs](../platforms/rustfs/README.md#onboarding-a-consumer)) |
| OpenSearch | the token of its ServiceAccount, for the audience `opensearch`, as `Authorization: Bearer` | `indexPatterns` is for all of the tenant's programs. The program makes its index itself, with `PUT /<index>` before the first document: a document for an index that isn't there is refused with 404 |
| Polaris | a token of its client from Keycloak, scope `microprofile-jwt`. The client asks for the role: `serviceAccountRoles: [polaris-<client>]`, and has only the flow `SERVICE_ACCOUNT`. That also gives its tokens the audience `polaris`. Its namespace needs `access: [polaris]` | the tenant makes its namespaces and tables. The files are in `tenants/<catalog>/` of the lakehouse bucket, and Polaris hands out the credentials for them |
| ClickHouse | the Secret `<tenant>-clickhouse-<name>` in the namespace: `host`, `url`, `username`, `password` | a writer may use the MergeTree engines, `Memory`, `Null` and views. Not dictionaries, and no engine or function that connects to something else |

**People** read the tenant's data in Grafana. Each tenant with `grafana` has an organization `tenant-<tenant>`, with a data source for its databases in ClickHouse and for its catalogs (as `<catalog>_lake`).
* **One role is enough:** whoever has one of `grafana.roles` can sign in to Grafana and read all of the tenant's data there. No role of Grafana or ClickHouse is needed too. Put the role into a group of the tenant; who is in the group
  is the owner's decision.
* Everybody asks as the same SQL user. ClickHouse can't tell them apart, and nobody sees only a part.
* Who uses more than one organization changes it in Grafana's menu, at the top left.

**Good to know**
* **Changed or taken out of the document,** a right is gone when the job has run, about a minute after `deploy-argo-cd.sh`. Nothing is deleted: the bucket, catalog, database or organization stays, and nobody of the tenant gets in. `clean-tenant.sh tenant`
  deletes it, and first shows what is there.
* **`polaris-lakehouse-reader` and `-writer`** in `keycloak.realmRoles` are for the platform's catalog, with the tables of everybody in it. A tenant with a catalog of its own needs neither.
* **A new password** for a SQL user: [platforms/clickhouse/README.md](../platforms/clickhouse/README.md), "Rotate".
* **If it doesn't work:** the jobs are `tenant-<tenant>-buckets` in `rustfs`, `-polaris` in `polaris`, `-clickhouse` in `clickhouse` and `-grafana` in `monitoring`. Their logs say what they did. One that failed is also what makes the Application
  `tenant-<tenant>-delivery` Degraded. To run one again, delete it: Argo CD makes it again.

## A database and its backups

A tenant brings its databases itself, in its repo. The chart [`platform-db`](charts/golden-path/README.md) makes the database with its backups and the restore drill, and [`examples/tenant-database/`](examples/tenant-database/README.md) uses it, with
every pull request below as a patch of a few lines. Why it is built like this: [ADR 0016](../docs/adr/0016-database-backups-and-restores-from-git.md).

In the tenant's document:

```yaml
buckets:
  - {name: acme-orders-db, databases: [acme-orders/orders]}    # <namespace>/<ServiceAccount> of the database
secrets:
  - {name: orders, namespaces: [acme-orders]}                  # its first user: username (orders) and password
```

* **The name of the `Cluster` is the generation,** `orders-g1`, and also its folder in the bucket. **Never use a name twice:** not for a restored database, and not after the cluster was made again.
* **Programs connect to the Service `orders`,** never to `orders-g1-rw`: the next generation has another name. They run with a ServiceAccount of their own.
* **Nothing else may have the name of a database,** no `Role` and no `RoleBinding`: CloudNativePG makes its own with this name, and then a restore waits without an end.
* **Backups** are the write-ahead log (WAL) all the time, and a base backup every day. Before the first base backup, nothing can be restored. A change is in the archive after at most 5 minutes.
* **On EKS** buckets for tenants don't work yet (step D.6).

### What the platform refuses
* **Another archive for a database that has one,** also none at all, and another address in its `ObjectStore`. The write-ahead logs of two databases in one folder destroy the backups of both, and nothing reports it. A new archive needs a new generation.
* **`cnpg.io/skipEmptyWalArchiveCheck`,** which turns off the check for that.
* **A program with the database's ServiceAccount,** if the document has it in `buckets[].databases`. Whoever has it can delete the backups. Only CloudNativePG starts pods with it. An account in `readWrite` has the same rights without this
  protection, so use `databases` for a database.

### Is there a backup?
* **In Argo CD,** the unit is *Degraded* when its database can't archive, and says why.
* **Every hour** the platform looks at all databases: no backup at all, none in the last 50 hours, archiving fails, or the last restore drill failed. Then the operator gets an alert. A database that needs no backup says so, with the annotation
  `platform.karchistrate.dev/no-backup: "<reason>"`.
* **The restore drill** is the proof. Every Sunday a workflow restores the newest backup into a copy, asks it something and deletes it:
  `kubectl -n acme-orders get workflows -l platform.karchistrate.dev/restore-drill`. Write a query (`drill.query`) whose answer shows that the data is there. It follows `inUse`.

### Restore to a point in time
Three pull requests in the tenant's repo, with a look at the database after each, and later one that deletes. Nobody needs a script or rights in the cluster until the deletion.

1. **Restore** (`1-restore.patch`). Add `{name: g2, from: g1, targetTime: …}` to `generations`, with a time just before the mistake, at least 5 minutes ago. `orders-g1` runs on and isn't touched. The namespace needs room for both: `quota`.
   Before you go on:
   * `orders-g2` is *Healthy*, and its data is right: `kubectl -n acme-orders exec orders-g2-1 -c postgres -- psql -d orders -c '<query>'`
   * it has its first backup: `kubectl -n acme-orders get backups`
2. **Switch** (`2-switch.patch`): `inUse: g2`, and `state: stopped` for `g1`. The chart refuses one without the other. `orders-g1` stops, and then the Service leads to `orders-g2`. Programs lose their connections and have to connect again. **What was written to `orders-g1` after the `targetTime` isn't in `orders-g2`.**
   It also works if `orders-g1` is broken or can't archive any more.
3. **Sleep** (`3-sleep.patch`): `state: asleep` for `g1`, as soon as the programs work. `orders-g1` keeps its volume and uses no CPU and no memory. The unit then shows *Suspended*. The fence of step 2 goes at the same time, because a fenced
   database never falls asleep. So `orders-g1` starts once more for about half a minute, and no program notices: the Service leads to `orders-g2`.
4. **Remove** (`4-remove.patch`), days later: take `g1` out of the list. The database stays, the unit is *OutOfSync*, and the platform's owner confirms the deletion: [Deleting a database](#deleting-a-database). Then the same for its backups.

**Back to the old one,** instead of step 3: `back.patch`. What was written to `orders-g2` is lost. Don't use `git revert`: it would start `orders-g1` last, after the Service has changed.

**To move a database without losing anything:** stop the programs, put the old one to sleep, and restore without a `targetTime`. It is down for as long as the restore takes.

**The waves matter,** and the chart sets them. Argo CD waits for everything in a wave before it starts the next, except in the last one. So databases are in the last wave, and only during a switch in an earlier one. A sleeping database in an earlier wave would stop every later sync.

### When the cluster was made again
The bucket outlives the cluster, and Git still says `orders-g1`. That name has a folder already, so **the database doesn't come back by itself:**

| How that generation began | What you see |
| --- | --- |
| with `initdb` | the database runs, but it is **empty**. It can't archive, so the unit is *Degraded*. The reason is in the log of its container `plugin-barman-cloud`: `Expected empty archive` |
| with `recovery` | it doesn't start. The unit stays *Progressing*, with "Setting up primary" |

The old backups are safe in both cases. On kind, `deploy-argo-cd.sh` names these databases before it deploys the tenants, and so does this command, on EKS too:

```bash
scripts/bootstrap/check-database-names.sh <folder with the tenants' documents>
```

**What to do:** a pull request with the next generation, `{name: g2, from: g1}` without a `targetTime`, and `inUse: g2`. If `g1` is still in the list, it needs `state: stopped`. Best is to merge it before the tenant is deployed: then no program ever writes
into the empty database. If that has happened already, do the restore and the switch above. What was written to the empty one is lost.

If several people deploy the same repo on clusters of their own, a restore of one of them can't be in it: the others don't have that backup.

## Deleting a database

A database, its backup schedule, its volumes and the `ObjectStore` of its backups are only deleted after the platform's owner has
confirmed it, one by one. That applies to the tenant, to Argo CD, and to an administrator with `kubectl delete`.

1. The tenant takes it out of its repo. With the chart `platform-db`, Argo CD leaves the database there and shows the unit as *OutOfSync*. Without `Prune=false`, as in plain manifests,
   Argo CD tries to delete it and is refused. It stays too, but every sync fails until it is confirmed, and the Application shows the reason.
2. The owner runs `scripts/bootstrap/clean-tenant.sh confirm <namespace> cluster/<name>`. It shows the database, asks for its name, and
   deletes it. While the file is still in the repo it refuses, because the database would come back, empty.
3. **The backups of an old generation** stay in the bucket, and nothing deletes them by itself. When the next generation has backups for the whole `retentionPolicy`, the owner runs
   `scripts/bootstrap/clean-tenant.sh backups <namespace> <ObjectStore>/<name>`. It shows the folder, asks for its name, and refuses if it is too early. On kind only; EKS comes with step D.6.

`clean-tenant.sh unit`, `namespace` and `tenant` ask once for everything, and a deleted namespace takes its databases with it. **A deleted
database is gone.** Its backups stay in their bucket, but on kind `tenant` deletes the bucket too. What happens to all other data:
[ADDING-A-TENANT.md](ADDING-A-TENANT.md#what-happens-to-the-data).

The confirmation is the annotation `platform.karchistrate.dev/confirm-delete: <name of the object>`. Only a person can set it: from a
program's account, and so from Git, it is refused. A shorter `retentionPolicy` deletes backups, so it
is similar: the tenant changes it in Git, Argo CD is refused, and the owner sets the same value on the cluster with `kubectl edit`. A longer one
needs nobody.

**If the script or Argo CD doesn't work,** an administrator does the same by hand:

```
kubectl -n <namespace> annotate cluster.postgresql.cnpg.io/<name> platform.karchistrate.dev/confirm-delete=<name>
kubectl -n <namespace> delete cluster.postgresql.cnpg.io/<name>
```

**In an emergency,** the group `karchistrate:break-glass` needs no confirmation. Nobody is in it. An administrator takes it for one
command, and the API server's audit log has it, where one is kept:

```
kubectl --as="$USER" --as-group=karchistrate:break-glass --as-group=system:masters -n <namespace> delete <kind>/<name>
```

If a policy itself is the problem, take away its binding. Argo CD puts it back, so also stop the sync of `tenant-<tenant>-base`:
`kubectl delete validatingadmissionpolicybinding tenant-<tenant>-databases`.

**One exception: the copy of a restore drill.** A database with the label `platform.karchistrate.dev/restore-drill` can be deleted without the owner, because it only has what is in the backup. It can get the label only when it is made, its name
ends with `-drill`, it starts from a backup, and it has no backups of its own. No other database can get the label later.

The platform's own databases aren't in a tenant's namespace, and none of this applies to them.

## What the policies don't do

* **Reading.** A tenant sees the names and settings of the others' topics and clients, but no secrets.
* **What was there before.** They check a request, not what exists. After a grant is taken back, its objects stay until somebody
  changes or deletes them, and for those in `kafka` and `keycloak` that is `clean-tenant.sh`.
* **Emptying a database.** They protect the object. Whoever has its password can delete the data in it, and stopping its backups
  (`suspend: true`) isn't refused. The hourly check sees it after 50 hours.
* **The files in a bucket.** Whoever can write the tenant's manifests can also delete its backups. The rule for the database's ServiceAccount helps against mistakes, and against a program that was taken over.
* **An image's content.** They check where it comes from, not who built it.
* **The hostname of a connection** out of ordinary pods. Only agents have that, through Substrate.

## The version

The ConfigMap `platform-contract` in `tenant-<tenant>` has the version of the contract on this cluster, from
[`contract.yaml`](charts/platform-tenant/files/contract.yaml). Its Git tag is `contract-<version>`. A new optional grant or kind raises the
number. CI checks that everything the last tag allowed is allowed still.

## Changing a policy

They are in [`charts/platform-tenant/templates/_policies*.tpl`](charts/platform-tenant/templates/), written for each tenant from its document.

```
scripts/prereqs/install-kyverno.sh                  # once
scripts/staging/test-policies.py cli                # every case that creates something, in seconds
scripts/staging/test-policies.py manifests <folder> # nothing of the platform is refused; the folder is from render-apps.sh
scripts/golden-path/test.py                         # nothing that the golden-path charts make is refused
scripts/staging/test-policies.py live               # also changes and deletions: on a small kind cluster, see its help
scripts/staging/tenancy-test.sh run                 # with Argo CD, on a kind cluster with the platform
scripts/staging/database-test.sh run                # the same for a database: backup, restore, switch, drill, and a rebuilt cluster
scripts/staging/test-health.py                      # when Argo CD calls a database Degraded, in seconds
```

The kyverno CLI treats every request as a creation, so **changes and deletions are only tested on a cluster**. Nothing of Kyverno runs in
the platform.
