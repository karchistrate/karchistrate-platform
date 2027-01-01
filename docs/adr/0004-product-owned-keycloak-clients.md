# 0004. Products own their Keycloak clients

* **Status:** Accepted (retroactive)
* **Date:** recorded 2026-12-13
* **Roadmap step:** 0.5

## Context
Keycloak (realm `platform`) is the identity provider for human SSO and machine-to-machine clients. Most products
need an OIDC client: Argo CD, Argo Workflows, kagent, Grafana, OpenSearch, Kafka, agentgateway, and more. The obvious
place to declare them all is Keycloak's own `KeycloakRealmImport`. That couples the identity tier to every product:
toggling or removing a product forces an edit to the Keycloak tier, and one product's change to the shared realm file
can break another's client.

## Decision
Each product **owns its client registration**:
* The realm import stays minimal: the realm, the bootstrap `argocd` client, and the shared realm roles, groups and
  kind seed users.
* A product ships its own `KeycloakOIDCClient` (or `KeycloakSAMLClient`) in
  `environments/<env>/<product>/manifests/keycloak-client.yaml`. Its own ApplicationSet delivers it into the
  `keycloak` namespace at wave `0`. The CR has to live there, because the operator only reconciles clients against a
  `Keycloak` CR in its own namespace. Ownership is about lifecycle, not namespace.
* Client secrets match the need. If an in-cluster consumer (e.g. oauth2-proxy) shares the secret, source it once
  through ESO. If there is no second consumer, use a namespace-local dev Secret on kind. Never put a real secret
  inline in Git.
* The CR also has the realm roles of the client's service account (`serviceAccountRoles`). What it can't express (the
  device grant, roles, groups and scope mappings in an existing realm) is added by `keycloak-realm-reconciler`
  ([ADR 0015](0015-keycloak-realm-reconciler.md), since step 1.4a. Before, a script did it, also for the roles).

## Consequences
* Toggling or removing a product adds or removes its client with zero edits to the Keycloak tier.
* `KeycloakOIDCClient` has no protocol-mapper field. Products that authorize on groups request the built-in
  `microprofile-jwt` scope (realm roles in `groups`), and their roles and groups go in the realm import.
* `KeycloakRealmImport` only creates realms, so a change reaches an existing realm through the reconciler, and only if it adds something.
* Each PR that adds or changes a client must also update
  [platforms/keycloak/README.md](../../platforms/keycloak/README.md) and [AUTH.md](../../infrastructure/AUTH.md), so
  the identity tier keeps a full record of who depends on the realm.

## References
* [infrastructure/ADDING-A-PRODUCT.md, "Application-owned identity clients (Keycloak)"](../../infrastructure/ADDING-A-PRODUCT.md#application-owned-identity-clients-keycloak).
* [infrastructure/IDENTITIES.md](../../infrastructure/IDENTITIES.md) and [infrastructure/AUTH.md](../../infrastructure/AUTH.md).
* Examples: [kagent](../../infrastructure/environments/kind/kagent/manifests/keycloak-client.yaml) (ESO-shared
  secret), [kafka](../../infrastructure/environments/kind/kafka/manifests/keycloak-client.yaml) (minimal).
