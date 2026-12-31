# What a tenant may do

For whoever writes the workloads of a tenant, and for the platform's owner who gives it its grants. A tenant is a team or repo
that brings its own workloads. Its document, `<environment>/tenants/<tenant>/tenant.yaml`, says what it may use
([ADR 0014](../docs/adr/0014-workload-tenancy-and-delivery-contract.md)). How the owner adds one:
[bootstrap/README.md](bootstrap/README.md#tenants).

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

## What the policies allow

**In `kafka`** (needs the grant `kafka`)
* `KafkaTopic` whose name, and `spec.topicName` if it is there, begin with one of `kafka.prefixes`
* `KafkaUser` whose name begins with one of `kafka.users`. Its ACLs name topics, groups and transactional IDs within
  `kafka.prefixes`, with operations of `kafka.operations`, and on the cluster only `kafka.clusterOperations`

**In `keycloak`** (needs the grant `keycloak`)
* `KeycloakOIDCClient` in the realm `platform` whose name begins with one of `keycloak.clients`
* Redirect addresses, web origins and `appUrl` are `https://` with a hostname of `gateway.hostnames`
* Realm roles of `keycloak.realmRoles`

**In the tenant's own namespaces.** These go by the namespace, so they also apply to what a pod or an operator creates there.
* **Images** come from the installation's own registry, or from a repository of the grant `images.repositories`. That grant is
  optional, and it names a path (`ghcr.io/acme/apps/`), not a whole registry. An object whose operator would choose an image
  itself has to name one: `spec.image` of a `KafkaConnect`, `spec.imageName` of a database, `spark.kubernetes.container.image`
* **Routes** lead from `kgateway-system/platform-gateway` or `agentgateway/agentgateway` to Services of the same namespace, with
  hostnames of `gateway.hostnames`. On agentgateway a route may do without a hostname if its path is `/mcp/<name>` or
  `/mcp/actors/<name>` and the name begins with the tenant's prefix
* **Backends and policies of the gateways** have only the fields that can't reach further than the tenant itself. A backend leads to
  a Service of the tenant or to an address of `egress.origins`
* **The network:** a `NetworkPolicy` may open pods and namespaces. An `ipBlock` is for the internet and needs `egress.origins`. It can
  only say "the internet, on these ports", because a NetworkPolicy knows no hostnames
* **Agents:** their models, MCP servers, skills and `EgressPolicy` lead to Services of the cluster or to `egress.origins`. The snapshots
  of a `Harness` are in the folder of its own namespace: `<location of the installation>/<namespace>/`
* **The label `app.kubernetes.io/name`** on `Deployment`, `StatefulSet`, `Job`, `CronJob`, `Cluster`, `KafkaConnect` and
  `SparkApplication`
* **Not possible:** a priority class, a chosen node, a Service of type `ExternalName` or with `externalIPs`, a dashboard in the
  shared Grafana, a `PodMonitor` for another namespace, and options of Spark with which its operator would use its own rights

Every rule has an example of what is allowed and what isn't: [`tenancy-test/policies/`](../scripts/staging/tenancy-test/policies/).

## Deleting a database

A database, its backup schedule, its volumes and the `ObjectStore` of its backups are only deleted after the platform's owner has
confirmed it, one by one. That applies to the tenant, to Argo CD, and to an administrator with `kubectl delete`.

1. The tenant takes the file out of its repo. Argo CD tries to delete the database and is refused. It stays, and the
   Application shows the reason.
2. The owner runs `scripts/bootstrap/clean-tenant.sh confirm <namespace> cluster/<name>`. It shows the database, asks for its name, and
   deletes it. While the file is still in the repo it refuses, because the database would come back, empty.

`clean-tenant.sh unit`, `namespace` and `tenant` ask once for everything, and a deleted namespace takes its databases with it. **A deleted
database is gone.** Its backups stay in their bucket.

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

The platform's own databases aren't in a tenant's namespace, and none of this applies to them.

## What the policies don't do

* **Reading.** A tenant sees the names and settings of the others' topics and clients, but no secrets.
* **What was there before.** They check a request, not what exists. After a grant is taken back, its objects stay until somebody
  changes or deletes them, and for those in `kafka` and `keycloak` that is `clean-tenant.sh`.
* **Emptying a database.** They protect the object. Whoever has its password can delete the data in it, and stopping its backups
  (`suspend: true`) isn't refused.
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
scripts/staging/test-policies.py live               # also changes and deletions: on a small kind cluster, see its help
scripts/staging/tenancy-test.sh run                 # with Argo CD, on a kind cluster with the platform
```

The kyverno CLI treats every request as a creation, so **changes and deletions are only tested on a cluster**. Nothing of Kyverno runs in
the platform.
