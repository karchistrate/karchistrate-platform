# 0015. A small reconciler brings into Keycloak's realm what its operator can't

* **Status:** Accepted
* **Date:** 2026-12-31
* **Roadmap step:** 1.4a

## Context
Products and tenants own their Keycloak clients ([ADR 0004](0004-product-owned-keycloak-clients.md)), and Keycloak's operator (26.7.3) creates them. Three things it doesn't do:

* `KeycloakRealmImport` creates a realm once. A new role, group or scope mapping never reaches a realm that exists.
* It ignores `loginFlows: [DEVICE]`, also in the source of 26.8.4.
* It has no way to give a tenant realm roles and groups.

Until now a person ran `scripts/bootstrap/sync-keycloak-realm.sh` after each such change. With tenants that would be after changes in repos that the platform's owner doesn't see.

**What we had wrong:** our docs said that `spec.client.serviceAccountRoles` is read-only, so the script granted the realm roles of service accounts, from an annotation. The field works. The operator grants exactly the roles that it lists, tries
again every 10 seconds until a role exists, and **takes away every other one when it updates the client**. That is why granted roles disappeared after a client changed.

Compared, on a throwaway cluster:

| | keycloak-config-cli 6.6.0, as a PostSync Job | a small reconciler |
|---|---|---|
| the device grant of a client that comes later | missed until the next sync of Keycloak's tier. A tenant's unit doesn't cause one | within 30 seconds |
| a client that isn't there yet | creates it, with `fullScopeAllowed: true`, although `no-delete` is set | left for later |
| a service account that isn't there yet | its roles are skipped silently, and the Job succeeds | not its task: the operator does it |
| a role that a person gave to a group | taken away, although `no-delete` is set | stays |
| the content of the realm | a second copy of it, in its own format | reads `KeycloakRealmImport` from the cluster |
| who maintains it | others. One more image to mirror and upgrade | we: about 250 lines of Python without dependencies, with tests |

## Decision
**1. The realm roles of a service account are in `spec.client.serviceAccountRoles`,** and the operator grants them. The annotation `platform.karchistrate.dev/service-account-realm-roles` is gone.

**2. `keycloak-realm-reconciler` does the rest:** one pod in the namespace `keycloak` ([products/keycloak/realm-reconciler](../../infrastructure/products/keycloak/realm-reconciler)). Every 30 seconds it reads the
`KeycloakRealmImport`, the ConfigMaps with the label `platform.karchistrate.dev/realm-content` and the `KeycloakOIDCClient`s, and adds what is missing in the realm.

* **It only adds.** It deletes nothing and takes no role away. One exception since step 1.8: it keeps the shared scope `microprofile-jwt` empty ([ADR 0020](0020-tokens-only-for-their-service.md)). A change of a client sends the one missing field, so what the operator wrote stays. Starting it again changes nothing.
* **The audience of a client's tokens** (added in 1.6). The operator has no field for a mapper, so a tenant's client had no audience of its own, and a gateway that insists on one refused its tokens. With the annotation
  `platform.karchistrate.dev/token-audience: "true"`, the reconciler puts the client's own name into its access tokens. It can't be another name: that would be a token for somebody else's program. It comes within 30 seconds, and stays when
  the operator changes the client (tried on a cluster).
* **The pod is ready only if everything that Git wants is in the realm.** Its log names what is missing. So Argo CD shows the problem.

**3. Its account is small, and its pod is closed** (the owner's conditions):

* The account is a client of the realm `platform`, not of `master`. It has four roles of `realm-management`: `manage-clients`, `manage-users`, `view-realm` and `manage-realm`. Without the last one, Keycloak refuses to create a realm role and to
  put one into a client scope (403).
* **What that account could do if somebody took it over:** change users, passwords, clients and settings of this realm. So it could become anybody in the realm. It can't touch `master`, and couldn't give itself `realm-admin`.
* So the pod runs without root, with a read-only filesystem and no capabilities. Its Kubernetes account only reads three kinds in `keycloak` and one Service, and no Secrets. The network lets it reach only Keycloak and the API server, without DNS, and
  nobody can connect to it.
* The account is in `realm-import.yaml` and not a `KeycloakOIDCClient`: clients of the operator have `fullScopeAllowed=false`, and with that no administration role gets into the token.

**4. A tenant's own realm roles and groups are in its document** (`grants.keycloak.roles`, `.groups`). Names begin with a prefix of its clients. The platform's chart writes them into a ConfigMap in `keycloak`, where a tenant can't write. The reconciler
refuses a ConfigMap that has a role of the platform. Who is in a group is the owner's decision, in Keycloak.

**5. The secret of a tenant's client is generated in the cluster** (`grants.keycloak.clientSecrets`). External Secrets generates it as `<tenant>-<name>` in `keycloak`, and copies it into the tenant's namespaces that the document lists. The account that copies it
can `get` only these Secrets. A tenant's client can name only a Secret that begins with `<tenant>-`, so two tenants can use the same name, and none can use the other's.

## Consequences
* A new product or tenant needs no script for Keycloak. `sync-keycloak-realm.sh` stays for three things: to give the reconciler its account in a realm from before this step (`--account`, which `deploy-argo-cd.sh` runs by itself), to create missing kind test
  users, and as a way without the reconciler.
* **Nothing is taken away by itself.** A role or group that leaves Git stays in the realm until somebody deletes it. `clean-tenant.sh tenant` deletes those of a tenant.
* A program of ours has wide rights in the realm, all the time. Every change of it needs the same care as a policy.
* A changed client secret takes up to a minute until Keycloak knows it: the operator looks every 60 seconds. The tenant's copy follows within 5 minutes.
* The operator doesn't repair a role that somebody took from a service account by hand, until the client changes.
* **With Keycloak 26.8** this needs a look ([UPGRADING.md](../../infrastructure/UPGRADING.md)): the operator then reads only Secrets with a label, and a client like the reconciler's needs another client scope.

### Assumptions
* Proven on throwaway kind clusters, with a new realm and with one from before this step. **dev and prod are only rendered:** the address ranges of the API server in their NetworkPolicy were never tried.

## References
* [AUTH.md §5.1](../../infrastructure/AUTH.md#51-keycloak-operator--keycloak), [TENANTS.md](../../infrastructure/TENANTS.md#keycloak-for-a-tenant), [platforms/keycloak/README.md](../../platforms/keycloak/README.md#updating-an-existing-realm)
* `infrastructure/charts/platform-tenant/templates/_keycloak.tpl`, `scripts/staging/check-tenants.py`, `scripts/staging/tenancy-test.sh`
* [ADR 0004](0004-product-owned-keycloak-clients.md), [ADR 0014](0014-workload-tenancy-and-delivery-contract.md)
