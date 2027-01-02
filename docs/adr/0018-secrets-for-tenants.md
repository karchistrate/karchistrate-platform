# 0018. Secrets for tenants, and people outside of the public repo

* **Status:** Accepted (owner, 2027-01-01)
* **Date:** 2027-01-01
* **Roadmap step:** 1.4d
* **Extends:** [ADR 0014](0014-workload-tenancy-and-delivery-contract.md) and [ADR 0017](0017-data-grants-for-tenants.md), with one more field of the document
* **Replaces:** in ADR 0014, that a tenant writes its own `ExternalSecret`s. In [ADR 0009](0009-clickhouse-product-design.md) §6, that the SQL users of people are in this repo

## Context
A tenant got only the secrets that the platform generates: for its clients in Keycloak and its SQL users. For a secret from outside, like the key of an API, there was no way. A tenant can't write a Secret in Git, and shouldn't.

* **On EKS, one store was open to everybody.** The `ClusterSecretStore` `aws-secrets-manager` had no conditions, so an `ExternalSecret` in any namespace could read all secrets of the platform. No tenant may be on EKS before that is closed.
* **`15-people.sql` of ClickHouse had a person in it,** in all three environments. Every installation got an SQL user for somebody it doesn't know.

## Options

### Who makes the copies

| Option | For | Against |
|---|---|---|
| **The platform, from the document** ★ | the same way as `clientSecrets`; the operator sees which namespace gets what; no new policy | a new secret needs a change of the document |
| **The tenant, with `ExternalSecret`s of its own** | no change of the document | such an object can also name other stores and generators, so each of these needs a policy. A unit could read the secrets of the tenant's other units |

### Names

| Option | For | Against |
|---|---|---|
| **`tenant-<t>-vault`, `<namePrefix>/tenants/<t>/<name>`, copy `<t>-<name>`** ★ | next to the tenant's own namespace `tenant-<t>`; inside of what the AWS role of External Secrets may read already; the copies are named like those of `clientSecrets` | `check-tenants.py` has to refuse two copies with one name |
| **`vault-<t>`** | shorter | the contract allows a tenant to have the prefix `vault-`; looks like the product HashiCorp Vault |
| **the copy is just `<name>`** | shorter for the tenant | can be the name of a Secret that an operator makes there, like a database's |

### Who may use `aws-secrets-manager`

| Option | For | Against |
|---|---|---|
| **A list of the platform's namespaces** ★ | whatever isn't in it is refused, also a namespace that somebody makes by hand | a new product has to add its own; CI says so |
| **A label on the namespace** | the store never changes | whoever can label a namespace gets all secrets |
| **Every namespace that isn't a tenant's** | nothing to maintain | open by default |

### Where people go

| Option | For | Against |
|---|---|---|
| **The settings of the installation** ★ | its private Git says who has access; a new cluster has them again; out of the list means out of ClickHouse | the password is a new one after a rebuild |
| **A script** | less to build | nothing says who has access; somebody has to run it again after each rebuild |
| **No personal users** | nothing to build | DBeaver and `clickhouse-client` only with a user that somebody makes by hand |

## Decision

### Secrets
```yaml
secrets:
  - {name: github, namespaces: [wl-platform-mcp]}
```

1. **The document says which namespace gets which secret.** The field is optional, so what `v1alpha1.3` allowed is allowed still. It is part of `v1alpha1.4`, like the data grants. The schema has no place for a value.
2. **The value is in one place, and only the operator of the installation writes it:** on kind the Secret `<name>` in the namespace `tenant-<t>-vault`, on EKS `<namePrefix>/tenants/<t>/<name>` in AWS Secrets Manager. No pod runs in
   a vault, and the tenant has no rights there.
3. **The platform copies it** as `<t>-<name>`, with all its keys, into the namespaces of the list. Each of them has a `SecretStore` `platform-secrets`:
   * **kind:** its own account, which may `get` exactly the secrets of this namespace, by name. So the namespaces of one tenant are separate too
   * **EKS:** the store has the prefix `<namePrefix>/tenants/<t>/`, which External Secrets puts in front of every key. It signs in as External Secrets itself, whose AWS role may read everything of the installation. What keeps
     the tenant in its folder is that it can't write a store or an `ExternalSecret`: neither its project nor its account allows that
4. **A secret without a value holds up nothing.** Its copy is in the last sync wave, next to the tenant's ApplicationSet. `tenant-<t>-delivery` is Degraded until the value is there, and on kind `deploy-argo-cd.sh` says which one is missing.
5. **Taken out of the document,** the copy is deleted at once, and the value stays in the vault. `clean-tenant.sh tenant` deletes the vault on kind. In AWS it deletes nothing, and says where the secrets are.
6. **On kind, `local-vaults.sh` saves the vaults of tenants too,** in the same folder outside of Git, because nobody can generate these again. `clean-tenant.sh` deletes what it saved: a later tenant of the same name must not get it.
7. **`check-tenants.py` refuses** a namespace that isn't the tenant's, two copies with one name, and a tenant whose namespace is the vault of another one. Only documents with `secrets` can fail here.

### The platform's store on EKS
8. **`aws-secrets-manager` has `conditions` with the 14 namespaces of the platform that use it.** `check-installation.py render` compares the list with what is rendered, in CI, in both directions: a product that is missing in
   it, and a namespace that doesn't need it any more.

### People in ClickHouse
9. **`global.settings.clickhouse.people`** is a list of `{name, admin}`, empty by default. Everybody in it is a reader, and who has `admin` may switch to `clickhouse_admin` for a session. So nothing changed for the person, only the place.
10. **A job in the small chart [`products/clickhouse/people`](../../infrastructure/products/clickhouse/people/)** makes these users and drops who left the list. It knows them by a role without rights, `platform_people`. It never changes a user without that
    role, so it can't take over one of the platform or of somebody who was there before. With such a name in the list it does everybody else, and then fails.
11. **The cluster makes the password,** in the Secret `clickhouse-person-<name>`. It is in no repo and no vault, and a new cluster makes a new one.
12. **Names have only letters and digits.** SQL users of the platform and of tenants have `_` in them, except three, which the schema refuses. So no person can get the name of a tenant's user that comes later.

## Consequences
* **A tenant may be on EKS now,** as far as secrets go. Before this, one `ExternalSecret` was enough to read all of the platform's.
* **Each secret of a tenant costs about 0.40 dollars a month on EKS.** Several keys of one service fit into one secret.
* **A program that reads a secret only at its start** has to be restarted after a change. A copy is at most 5 minutes old on kind and 15 on EKS.
* **A new product on EKS** adds its namespace to the store, in dev and prod. Without it its `ExternalSecret`s are refused, and CI fails before that.
* **For an installation from before:** the SQL user of a person from `15-people.sql` stays in ClickHouse until somebody drops it ([README §14](../../platforms/clickhouse/README.md#14-desktop-sql-clients)).

## Verification
On 2027-01-01, on a throwaway kind cluster with Argo CD. Not on the Mac yet, and never on EKS.
* **Secrets of tenants** ([`tenancy-test.sh`](../../scripts/staging/tenancy-test.sh), with Keycloak and RustFS, 0 failed): with two dummy tenants, each value is looked for in every Secret of the cluster. It is where the document says and
  nowhere else, also with the same name in both tenants. Taken out of the document, its copy is gone, even while the tenant's repo can't be read. `clean-tenant.sh` leaves no vault and nothing that was saved of it.
* **The store's conditions,** with the list of dev and a provider of External Secrets for tests: `keycloak` got its secret, and a namespace made by hand was refused (`denied by spec.condition`).
* **People in ClickHouse:** the job against the real server in a container ([`test-grants.py`](../../scripts/staging/test-grants.py), also in CI), and through Argo CD with two people: sign-in, the admin's role, a new password, somebody who leaves
  the list, and an old user with the same name. There a mistake came out: because of such a user, somebody who had left the list kept the access. Now the job does everybody else before it fails.
* **Only rendered, or read in the source of External Secrets 2.8.0:** all of EKS, so also that the prefix of a tenant's store holds there.

## References
* [OPERATORS-MANUAL.md](../OPERATORS-MANUAL.md#g-secrets): how the operator writes a value. [TENANTS.md](../../infrastructure/TENANTS.md#secrets-from-outside), for whoever writes a document
* [`_secrets.tpl`](../../infrastructure/charts/platform-tenant/templates/_secrets.tpl), [`products/clickhouse/people`](../../infrastructure/products/clickhouse/people/)
* [`tenancy-test.sh`](../../scripts/staging/tenancy-test.sh), [`test-grants.py`](../../scripts/staging/test-grants.py), [`check-installation.py`](../../scripts/staging/check-installation.py)
