# 0017. Data grants for tenants

* **Status:** Accepted (owner, 2027-01-01)
* **Date:** 2027-01-01
* **Roadmap step:** 1.4c
* **Extends:** [ADR 0010](0010-data-plane-grants-for-application-namespaces.md), which gives an example its data by hand, and [ADR 0014](0014-workload-tenancy-and-delivery-contract.md), whose document gets the
  new fields
* **Secrets** of a tenant from outside: [ADR 0018](0018-secrets-for-tenants.md)

## Context
A tenant's document could name index patterns and buckets, and nothing came of it. There was no field for Polaris and ClickHouse. Every user, role and policy of an example is written by hand, in up to eleven files of
this repo, and a tenant of an installation isn't in this repo at all.

Three things made this more than a list of fields:

* **Polaris, ClickHouse, Grafana and RustFS have no operator for rights.** Their own jobs only add. A grant that leaves a document would stay in the product.
* **The platform's role `polaris-lakehouse-reader` reads the tables of everybody.** So do `-writer` and `-admin`.
* **People.** Polaris and the open-source ClickHouse don't take a person from Keycloak without work by hand, and nobody should get a password per product.

## Options

### Polaris: where a tenant's tables are

| Option | For | Against |
|---|---|---|
| **A catalog for each tenant** ★ | outside of the platform's roles, which are for the catalog `lakehouse`; the tenant makes its own namespaces; ordinary tools work | one more database in ClickHouse for each catalog; moving a table to another catalog probably means copying it; a tenant can find out that another catalog's name exists |
| **A namespace in the shared catalog** | one catalog to know | everybody with a platform role on `lakehouse` reads it; the tenant can't list namespaces (403) or make one at the top |

With both, no dummy tenant could open the table of the other one, and the credentials that Polaris hands out reached only the one table.

### People

| Option | For | Against |
|---|---|---|
| **Grafana, with an organization for each tenant** ★ | a sign-in with Keycloak and one role; no passwords | everybody in it sees all data of the tenant, and ClickHouse can't tell them apart |
| **Grafana, with a data source for each tenant** | fewer organizations | doesn't limit anything: in Grafana OSS every member of an organization can query all of its data sources |
| **A principal in Polaris for each person** | Spark and notebooks as a person | a program of ours would have to follow the groups in Keycloak. Can come later, as a new field |

### How the rights get into the products

| Option | For | Against |
|---|---|---|
| **A job for each tenant and product** ★ | compares, adds and takes away; a broken tenant or product stops only itself | four more Jobs for each tenant, which run for seconds |
| **The products' own jobs, with the tenants in their files** | one job | one mistake in a tenant stops the platform's own rights; those jobs don't take away |

## Decision

### The document
```yaml
opensearch:
  indexPatterns: [wl-*]
  readWrite: [wl-ledger/ledger]       # <namespace>/<ServiceAccount>, as for buckets
  read: [wl-platform-mcp/mcp]
polaris:
  catalogs:
    - {name: wl-lake, readWrite: [wl-sink], read: [wl-report]}                       # clients of the tenant in Keycloak
clickhouse:
  databases:
    - {name: wl_ledger, readWrite: [wl-ledger/ledger], read: [wl-platform-mcp/mcp]}  # <namespace>/<name>: SQL users that the platform makes
grafana:
  roles: [wl-ledger-reader]           # of keycloak.roles
```

1. **All fields are optional**, so what `v1alpha1.3` allowed is allowed still. This is `v1alpha1.4`.
2. **Only `read` and `readWrite`.** No SQL, and no names of privileges: a product's administrator runs what the document becomes, so one wrong line could open everything.
3. **`check-tenants.py` holds every name to the tenant.** Catalogs, and databases with `_` for `-`, begin with a prefix of its namespaces; clients with one of `keycloak.clients`; `grafana.roles` are roles of its own
   `keycloak.roles`, which begin with such a prefix too. Namespaces are its own, and not those of agents or of a gate. No two tenants can have the same name, and none can have one of the platform's.
4. **The network comes with the entry** for ClickHouse and OpenSearch, as for buckets. Polaris still needs `access: [polaris]`, because a client belongs to no namespace.

### What goes into the document, and what doesn't
5. **The document has the limits, the tenant's repo what it does inside them.** It was asked if `tenant.yaml` gets too central. The line is this:
   * **In the document,** because the owner has to review it: namespaces and prefixes, quotas, registries, who may read or write which database, catalog, index pattern or bucket, and the limit of autonomy
   * **Not in it,** because it changes every day: replicas, topics and their partitions, index mappings, tables, models of dbt, prompts. A new table in a database, or a new program with an account that has the
     grant already, needs no change of the document

   Nothing that this step adds is of the second kind.
6. **If a document gets long** (more than about 200 lines), it can be split into several files of the same folder without a change of the schema or the contract: `tenants_values` in `scripts/lib/tenants.sh` and `check-tenants.py`
   would read `<tenant>/*.yaml` as one document. Not built: the full example has 73 lines.

### The jobs
7. **`tenant-<t>-<product>` in the namespace of the product,** part of the tenant's Application *delivery*. It runs again when the grant changes. It makes what is missing and **takes away what the document doesn't have any
   more. It never deletes data**: a database, catalog or bucket stays, and nobody of the tenant can use it. `clean-tenant.sh tenant` deletes it, after a question that lists it.
   **It waits for nothing of the tenant, and for no other product:** all jobs are in the same sync wave as the tenant's ApplicationSet. In a later wave, a tenant could have kept its data by making its own repo unreadable.
8. **It finds what is the tenant's by a mark in the product,** not by a list of what was there: a property in Polaris, the comment of a database and a role without rights in ClickHouse, the `Sid` of a policy in RustFS. So nothing
   gets lost if a job fails halfway. Something with the same name but without the mark is never changed: the job fails and says so.
9. **OpenSearch has no job.** Its security configuration is one file, which its operator applies as a whole. The root Application writes the tenants' roles into it, and what isn't there any more is gone.
10. **Passwords of SQL users** are generated in the cluster, in no repo and no vault. Each namespace gets its own in the Secret `<tenant>-clickhouse-<name>`.

### Polaris
11. **A tenant's catalog is the folder `tenants/<catalog>/` of the lakehouse bucket,** with the platform's storage settings. It needs no new bucket and no new AWS role. Polaris refuses a table outside of it.
12. **A writer doesn't get `CATALOG_MANAGE_CONTENT`.** With it, a tenant could change its catalog itself, and so open it to the whole bucket (tried). The platform's own role `content-writer` has it, which is one more reason
    not to give a tenant `polaris-lakehouse-writer`.
13. **Each client has a principal role of its own, and the realm role `polaris-<client>`,** which the platform makes. The tenant's policy allows it to this client only. Nobody writes it into `realmRoles`.

### ClickHouse
14. **A writer may use only the MergeTree engines, `Memory`, `Null` and views.** ClickHouse has table engines that connect to other servers or open files on its own. Its default lets everybody use them in a `CREATE TABLE`, so this sets
    `table_engines_require_grant`, for everybody. The platform's roles get the engines that they had.
15. **Dictionaries aren't granted**, for the same reason.

### Grafana
16. **An organization `tenant-<t>`, with one data source.** It signs in as `tenant_<t>_grafana`, which reads the tenant's databases and catalogs and nothing else. For each catalog there is a database `<catalog>_lake` in ClickHouse.
17. **One role is enough for a person.** `grafana.roles` names the tenant's reader role or roles, and each one gives both: the sign-in to Grafana and the data behind it. Nobody needs a `grafana-*` or `clickhouse-*` role too. What a
    person needs is in one place, the group in Keycloak.
18. **The organizations exist before Grafana hears of them.** Grafana ignores its *whole* mapping of roles to organizations while one of them is missing, and looks again only after a minute. So a new tenant could have kept
    the people of other tenants out, and ClickHouse's. The root Application writes the mapping and the list of organizations from the same documents, and the small chart `grafana-orgs` makes the organizations, before
    Grafana gets the new mapping. On a new cluster, where there is no Grafana yet, it does so right after.

## Consequences
* A tenant gets its data with one pull request in the configuration repo, and loses it with another one.
* **People see all data of their tenant.** If some of them may see only a part, that is a second tenant, or a later field.
* **An existing ClickHouse user may miss an engine** after the update, if somebody made it by hand: `GRANT table_engines TO …`.
* **Changes of the security configuration of OpenSearch** apply to everybody at once. A tenant adds only roles that begin with `tenant_`.
* **A dashboard in a tenant's organization** is in Grafana's database and not in Git. It survives the end of the grant.
* **On EKS, buckets of tenants don't work yet:** Terraform has to make them, in phase D. The other four are only rendered for dev and prod.
* **ClickHouse can't read a tenant's topics by itself yet** (E.9). Until then the tenant's program or Kafka Connect writes the data.

## Verification
On 2027-01-01, with two dummy tenants. Not on the Mac yet, and never on EKS.
* **Each grant against the real product** in a container ([`test-grants.py`](../../scripts/staging/test-grants.py), also in CI): it works for its own tenant, is refused for the other one, and is gone after it was taken out of the
  document, while the data is still there.
* **All of it through Argo CD,** on throwaway kind clusters ([`tenancy-test.sh`](../../scripts/staging/tenancy-test.sh)): one with Keycloak, RustFS, Polaris, ClickHouse and Grafana, and one with RustFS and OpenSearch, because both together
  don't fit into the memory of one computer. A person who has only the new tenant's role signs in to Grafana at the first try. At the end, `clean-tenant.sh` leaves nothing of the tenants.
* **What contract `v1alpha1.3` allowed is allowed still:** its documents, and its test cases against the new policies.

## References
* [TENANTS.md](../../infrastructure/TENANTS.md#data), for whoever writes a document
* [`files/grants/`](../../infrastructure/charts/platform-tenant/files/grants/): the jobs. [`grafana-orgs/`](../../infrastructure/products/monitoring/grafana-orgs/)
* [`test-grants.py`](../../scripts/staging/test-grants.py), [`tenancy-test.sh`](../../scripts/staging/tenancy-test.sh)
