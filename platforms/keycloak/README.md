# Keycloak platform

Keycloak delivered as a **vendored operator manifest** (no Helm chart) + a
**dedicated CloudNativePG database** + per-environment raw manifests, wired into
**Argo CD** as an **isolated tier** (`kind-keycloak` ApplicationSet). Keycloak is
the **identity root of trust** for the platform: if it fails, no user can log in
to any app and no developer can SSO into the cluster — so it is deliberately
isolated, locked down, and given its own blast shield.

> TL;DR of the decisions on this page:
> - Keycloak is its **own** ApplicationSet (not folded into shared-infra). It
>   **consumes** the shared ESO (shared-infra) and CloudNativePG (postgres)
>   operators and stands up its **own dedicated** database.
> - **Two-plane / two-project** split: a privileged control plane
>   (`keycloak-system`, operator + CRDs, project `kind`) and a strictly-scoped
>   data plane (`keycloak`, project `keycloak-tenant`, **no** cluster kinds).
> - Keycloak's DB is a **fully independent** CNPG cluster in `keycloak` using
>   **local SCRAM-SHA-256** (native k8s Secret) — never Keycloak SSO to log into
>   itself. mTLS and WAL archiving are documented **future** steps.
> - Argo CD SSO runs through a Keycloak `argocd` OIDC client, with the local
>   `admin` kept as a **break-glass** account and `selfHeal` as the automatic
>   circuit breaker.

---

## Why the operator is handled differently

Every other product here is a **vendored Helm chart** + mirrored image + values.
The **Keycloak Operator ships no Helm chart** — the [official install
guide](https://www.keycloak.org/operator/installation) uses **kustomize**. So
instead of `charts/keycloak/…` we render the official kustomization into a
vendored manifest and deliver it as a `type: path` ApplicationSet element:

```
infrastructure/products/keycloak/operator/keycloak-operator.yaml   # v26.7.3, generated
infrastructure/environments/<env>/keycloak/manifests/operator/     # its images, from this installation's registry
scripts/staging/vendor-keycloak-operator.sh                        # regenerates the first, sets the version in the second
```

This is the **"operator without a Helm chart"** archetype now documented in
[ADDING-A-PRODUCT.md](../../infrastructure/ADDING-A-PRODUCT.md). It has no
`registry.yaml` chart entry and `mirror-charts.sh` ignores it; its **images**
are still tracked/mirrored like any other product
([images/keycloak-operator](../../infrastructure/images/keycloak-operator/images.yaml),
[images/keycloak](../../infrastructure/images/keycloak/images.yaml)). The
vendoring script renders the **cluster-wide** kustomize base (so the operator in
`keycloak-system` can watch the *separate* `keycloak` namespace) and applies the
repo conventions (namespace, `WATCH_NAMESPACE`,
`imagePullPolicy`) as **kustomize transforms** — never hand edits — so upgrades
stay reproducible. See [UPGRADING.md](../../infrastructure/UPGRADING.md).

---

## Architecture: two planes, four layers

Keycloak is split across **two namespaces** mapped to **two Argo CD Applications
under two AppProjects** — the control plane and the data plane.

```
                         Argo CD (app-of-applicationsets)
                                     │
                          kind-keycloak ApplicationSet
                 ┌───────────────────┴────────────────────┐
     CONTROL PLANE (project: kind, privileged)   DATA PLANE (project: keycloak-tenant, scoped)
     namespace: keycloak-system                  namespace: keycloak
     ┌───────────────────────────────┐           ┌───────────────────────────────────────────┐
     │ Keycloak Operator             │  watches  │ Keycloak CR ─▶ StatefulSet (kind: 1 replica)│
     │  • CRDs (keycloaks, …)        │ ────────▶ │ Service (keycloak-service:8080)             │
     │  • ServiceAccount             │           │ HTTPRoute (iam.kind.karchistrate.test)               │
     │  • Cluster{Role,RoleBinding}  │           │                                             │
     │  • Deployment (controller)    │           │ CloudNativePG Cluster `keycloak-db` (2)     │
     └───────────────────────────────┘           │  • PVCs → dedicated Retain PVs              │
                                                  │  • Services keycloak-db-rw / -ro            │
                                                  │ NetworkPolicy (default-deny :5432)          │
                                                  │ Secrets: keycloak-db-app, -superuser,       │
                                                  │          keycloak-bootstrap-admin (ESO)       │
                                                  │ KeycloakRealmImport (argocd OIDC client)    │
                                                  └─────────────────────────────────────────────┘
```

### 1. Control plane — `keycloak-system`

The **automation infrastructure**. It requires cluster-wide permissions because
the operator watches for Keycloak instructions.

- **CRDs** — globally-registered schemas (`keycloaks`, `keycloakrealmimports`,
  `keycloakoidcclients`, `keycloaksamlclients` in `k8s.keycloak.org`).
- **Deployment** — the operator controller pod.
- **ServiceAccount** — the operator's API identity.
- **ClusterRoles / ClusterRoleBindings** — privileged, cross-namespace reach.
- The operator is pinned to `WATCH_NAMESPACE=keycloak`, so it only manages the
  data-plane namespace even though its RBAC is cluster-wide.

### 2. Data plane (application) — `keycloak`

The **highly isolated perimeter**: the functional identity provider. **No**
cluster-wide/global resources live here.

- **Keycloak CR** — declares the identity engine; the operator reconciles it.
- **StatefulSet** — 2 running Keycloak pods (Web UI + token endpoints).
- **Service** — `keycloak-service:8080`.
- **HTTPRoute** — external gate via kgateway (`iam.kind.karchistrate.test`).

### 3. Storage layer — CloudNativePG

- **Cluster CR** `keycloak-db` — tells the shared CNPG operator to deploy the DB.
- **Pod replicas** — primary + read replica (2 instances).
- **PVCs** — bound to dedicated local PVs on the kind worker (Retain).
- **Services** — `keycloak-db-rw` (writes) / `keycloak-db-ro` (reads).

### 4. Security & secret layer

- **NetworkPolicies** — default-deny; only Keycloak app pods (and CNPG
  operator + replication) may reach `:5432`.
- **Kubernetes Secrets** (materialised by ESO from a local mock vault):
  - `keycloak-db-app` — SCRAM-SHA-256 DB credential (owner role **and** Keycloak
    JDBC user — one source of truth).
  - `keycloak-db-superuser` — CNPG superuser (local break-glass DBA).
  - `keycloak-bootstrap-admin` — first Keycloak master-console admin. Must NOT
    be named `keycloak-initial-admin` (`<CR-name>-initial-admin`), which the
    operator reserves for its own auto-generated secret.
---

## Isolation: why Keycloak gets its own everything

Keycloak is the **absolute root of trust** for the organisation's identity
system, so it is treated differently from a standard database app:

| Property | Decision |
| --- | --- |
| **Auth** | Strictly **local** (SCRAM-SHA-256, native Secret). The DB that stores Keycloak's data must **not** use Keycloak SSO to authenticate itself — that would be a cyclic dependency. |
| **Namespace** | Dedicated `keycloak` data plane, separate `keycloak-system` control plane. |
| **Network** | Highly locked-down, **default-deny** NetworkPolicy (below). |
| **Blast radius** | Critical. If it fails, nobody logs into any app and no dev SSOs into the cluster. The `keycloak` namespace is the **blast shield**. |
| **Backups** | High-frequency continuous WAL archiving to a **separate, locked-down** object store — **placeholder** for now (see below). |
| **Database** | **Fully independent** CNPG cluster inside `keycloak`, local password in a Secret, decoupled from application-tier DB maintenance/scaling/outages. |

### The identity-vs-data cyclic dependency (and how it's broken)

Postgres can use an identity provider for SSO, but the identity provider relies
on Postgres to store its data. We break this by giving Postgres **two distinct
operational roles**:

1. **Identity root store (internal auth) — this cluster.** `keycloak-db` holds
   Keycloak's data and authenticates with **SCRAM-SHA-256 / native Secret** (mTLS
   later). It looks **inward**; it never calls out to Keycloak.
2. **Business data store (external SSO) — the app-tier postgres.** Other clusters
   holding application data / user profiles / analytics are the ones that use
   Postgres SSO/OIDC and look **outward** to Keycloak to validate humans and
   services.

### Storage auth (SCRAM now, mTLS later)

`pg_hba` currently allows `host all all all scram-sha-256` (password from the
ESO-materialised `keycloak-db-app` Secret). TLS is **not** yet enforced on the
Keycloak↔Postgres hop to keep the JDBC connection simple on kind. **Future
hardening:** switch to `hostssl … scram-sha-256` with client certs (mTLS). This
is intentionally deferred and flagged in
[db-cluster-values.yaml](../../infrastructure/environments/kind/keycloak/db-cluster-values.yaml).

### WAL archiving (placeholder)

The root of trust should be recoverable independently of the running cluster via
high-frequency continuous archiving (WAL) to a **separate, locked-down** storage
account. A commented `barmanObjectStore` block is left as a placeholder in the
DB values — do **not** enable it until the locked-down bucket + credentials
exist.

### Network policy

[db-network-policy.yaml](../../infrastructure/environments/kind/keycloak/manifests/db-network-policy.yaml)
applies a **default-deny** ingress model to the CNPG pods
(`cnpg.io/cluster: keycloak-db`). The **core rule** is the user-authored "only
pods carrying the Keycloak label (`app.kubernetes.io/name: keycloak`) may reach
`:5432`". Two more rules are **required** for the HA cluster to function at all:
intra-cluster replication (pod↔pod `:5432`) and the CNPG operator status API
(`cnpg-system` → `:5432` + `:8000`). Everything else — app-tier postgres, other
namespaces, the gateway — is denied.

> The Keycloak CR injects `app.kubernetes.io/name: keycloak` onto the app pods
> (via `spec.unsupported.podTemplate`) precisely so this selector matches.

---

## Argo CD delivery: isolated tier, two projects

Keycloak is kept in its **own** ApplicationSet
([kind-keycloak.yaml](../../infrastructure/environments/kind/appsets/kind-keycloak.yaml))
so the root of trust has an independent, reviewable pipeline. The three tiers the
environment brings up are exactly:

1. **shared-infra** — External Secrets Operator.
2. **postgres** — the shared CloudNativePG operator (the shared PostgreSQL
   infrastructure Keycloak depends on).
3. **keycloak** — the Keycloak operator + app + its **own dedicated** CNPG
   cluster. It does **not** ship a second ESO or CNPG operator; it consumes the
   shared ones.

### Two-Application / Two-Project pattern

Argo CD manages **both** namespaces, but through two distinct pipelines mapped to
two AppProjects (via each ApplicationSet element's `project`, which really applies since Step 1.2a: before, it was in the
`templatePatch`, where Argo CD ignores it):

| Layer | Deploys | AppProject | Why |
| --- | --- | --- | --- |
| **Control plane** | operator CRDs + ClusterRoles + Deployment; prereq namespaces/RBAC; DB StorageClass/PVs | `kind` (privileged) | Introduces **global CRDs** and needs **cluster-wide** permissions. |
| **Data plane** | Keycloak CR, CNPG Cluster, NetworkPolicy, Secrets, HTTPRoute, realm import | `keycloak-tenant` (scoped) | **Banned** from cluster-scoped resources (`clusterResourceWhitelist: []`); may only create namespaced resources inside `keycloak`. |

The scoped `keycloak-tenant` AppProject is rendered by the bootstrap chart's
generic `additionalProjects` mechanism
([templates/additional-projects.yaml](../../infrastructure/bootstrap/templates/additional-projects.yaml)),
configured per-env in
[environments/kind/bootstrap/values.yaml](../../infrastructure/environments/kind/bootstrap/values.yaml).

### Sync-wave ordering (RollingSync)

```
-2  prereq (namespaces + Argo CD RBAC)                     [project kind]
 0  operator (CRDs/ClusterRoles/Deployment)                [project kind]
 0  DB storage (StorageClass + PVs)                        [project kind]
 0  DB secrets (ESO SecretStore/ExternalSecrets)           [project keycloak-tenant]
 0  DB NetworkPolicy                                        [project keycloak-tenant]
 1  DB cluster (CNPG Cluster keycloak-db)                  [project keycloak-tenant]
 2  Keycloak CR (1 replica) +  HTTPRoute + realm import    [project keycloak-tenant]
```

Cross-tier readiness (CNPG/ESO CRDs from the other tiers) is handled by Argo CD
sync **retry/backoff**, the same as the app-tier postgres cluster depends on its
operator.

---

## Argo CD SSO (Keycloak OIDC) + break-glass

Argo CD authenticates humans through a Keycloak `argocd` OIDC client **and** it
manages Keycloak — a cyclic dependency. Three circuit breakers keep you from
being locked out:

1. **Local "break-glass" admin.** The default `admin` account stays **enabled**
   (we do **not** disable it). During an identity outage, admins skip the SSO
   screen and log in via the Argo CD **CLI/UI** using the password in the native
   `argocd-initial-admin-secret`, then Sync the fix. This is the primary
   recovery path.
2. **`selfHeal` as the automatic circuit breaker.** Every Application here runs
   `syncPolicy.automated.{prune,selfHeal}: true`. If a Keycloak setting is
   mutated or a pod crashes on bad drift, Argo CD's controller overrides the
   cluster back to Git **with no human login**.
3. **Git is the source of truth.** Even if both Keycloak and Argo CD are down,
   you can force-sync the data plane directly:
   `scripts/lib/settings.sh fill infrastructure/environments/kind/keycloak/manifests/<file> | kubectl apply -f -`.
   Once the DB and Keycloak pods are restored, the OIDC handshake recovers and
   the Argo CD UI re-authenticates automatically.

**How it's wired.** The Keycloak
[realm import](../../infrastructure/environments/kind/keycloak/manifests/realm-import.yaml)
creates a `platform` realm with a confidential `argocd` client and an
`argocd-admins` and `argocd-viewers` groups. Argo CD's OIDC config, RBAC
(`g, argocd-admins, role:admin`, `g, argocd-viewers, role:readonly`, no
default role) and the client secret live in
[environments/kind/bootstrap/values.yaml](../../infrastructure/environments/kind/bootstrap/values.yaml).
The secret itself is generated: on kind by `deploy-keycloak.sh`, in dev and prod by `seed-aws-secrets.sh` in AWS Secrets
Manager, from where External Secrets writes it to `argocd/argocd-oidc-client` and `keycloak/keycloak-realm-seed`.

> **The one exception.** Because we use Keycloak to protect Argo CD, keeping that
> break-glass local account is **mandatory**, not optional.

### Split-horizon DNS (resolved)

The OIDC `issuer` is Keycloak's **public** URL `https://iam.kind.karchistrate.test/realms/platform`,
and it must be identical for the browser redirect and the in-cluster discovery /
token exchange — so `argocd-server` cannot substitute an internal
`keycloak-service.keycloak.svc` name. On kind, `/etc/hosts` (or DNS, for a domain that has it) serves `iam.kind.karchistrate.test` only
on the host, so in-cluster resolution is provided by a **CoreDNS `rewrite`**
(wired in [deploy-kgateway.sh](../../kind/scripts/deploy-kgateway.sh)) that points
`iam.kind.karchistrate.test` at the kgateway Service
(`platform-gateway.kgateway-system.svc.cluster.local`). Two related kind-only
settings complete the loop:

- **TLS trust:** the gateway serves a Let's Encrypt certificate
  ([deploy-cert-manager.sh](../../scripts/bootstrap/deploy-cert-manager.sh)) or, without a Cloudflare
  token, one from the per-machine local CA. Argo CD verifies the issuer with its system roots plus
  that CA (ConfigMap `kind-gateway-ca`, `SSL_CERT_DIR`; `oidc.tls.insecure.skip.verify: "false"` in
  [bootstrap/values.yaml](../../infrastructure/environments/kind/bootstrap/values.yaml)).
- **Scopes:** Argo CD requests `openid profile email`; the `groups` claim is
  emitted by the `argocd` client's dedicated group mapper. The realm import must
  **not** override the realm's built-in default client scopes (doing so drops
  `profile`/`email` and Keycloak then rejects the login with `invalid_scope`).

SSO login is now **end-to-end verified**; the local `admin` remains the
break-glass path.

## Argo Workflows SSO (product-owned client)

The Argo Workflows UI uses the same `platform` realm, but — unlike Argo CD,
which is bootstrap and lives in the realm import — it is a **product** and owns
its client: a `KeycloakOIDCClient` named `argo-workflows` shipped by the
argo-workflows ApplicationSet into this namespace
([environments/kind/argo-workflows/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/argo-workflows/manifests/keycloak-client.yaml)).

`KeycloakOIDCClient` has no protocol-mapper field, so the client cannot carry
Argo CD's group-membership mapper. The argo-server therefore requests the
built-in optional **`microprofile-jwt`** scope, whose `groups` claim lists the
user's effective **realm roles**. The realm import adds the realm-level pieces
Argo Workflows needs: realm role `argo-workflows-admin` (group
`argo-workflows-admins`; kind also adds the seeded `platform-admin` user to
it) and `argo-workflows-viewer` (group `argo-workflows-viewers`). Users with
neither role get no access. `approval-gate-approver` (group `approval-gate-approvers`) is
for people who decide about the requests in the approval gates of tenants. Example 08 still has a role
of its own (kind: `ex-08-approval-gate-approver`, created by its `deploy.sh`, not in the realm import). The realm's built-in default client scopes are
still **not** overridden.
See [platforms/argo-workflows/README.md "SSO"](../argo-workflows/README.md#sso-keycloak-oidc).

## agentgateway UI SSO (product-owned client)

Same shape as Argo Workflows: agentgateway owns the `agentgateway-ui`
`KeycloakOIDCClient`
([environments/kind/agentgateway/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/agentgateway/manifests/keycloak-client.yaml)),
and its oauth2-proxy only admits users whose `microprofile-jwt` `groups` claim
contains realm role `agentgateway-ui-viewer`. The realm import adds that role,
group `agentgateway-ui-users`, the scope mapping, and (kind only) the seeded
`limited-user` (least privilege: this group
only). The seeded `platform-admin` is in the group too.

## OpenSearch Dashboards SSO (product-owned client)

OpenSearch owns the `opensearch-dashboards` `KeycloakOIDCClient` (STANDARD)
([environments/kind/opensearch/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/opensearch/manifests/keycloak-client.yaml)).
Its secret comes through ESO from the same vault key Dashboards reads
(`opensearch-local-vault` → AWS SM `karchistrate-<env>/opensearch`). Dashboards uses
native OIDC and requests `microprofile-jwt`. The OpenSearch security plugin then
reads the `groups` claim as backend roles, both for Dashboards users and for any
Keycloak JWT sent to the REST API, which includes client-credentials agents.

| Realm role (group) | OpenSearch access |
| --- | --- |
| `opensearch-admin` (`opensearch-admins`) | `all_access` + `security_manager` |
| `opensearch-user` (`opensearch-users`) | read-only (`readall`) + Dashboards |
| `opensearch-rag-reader` (`opensearch-rag-readers`) | search the `rag-*` knowledge base (agents/MCP; people via user-token-passthrough agents) |
| `opensearch-rag-writer` | read/write `rag-*` (ingestion) |
| `opensearch-agent-memory` | read/write agent memories (agentic-memory container `platform-agents`) |

The realm import adds the five roles, the three groups (`opensearch-admins`,
`opensearch-users`, `opensearch-rag-readers`), their scope mappings, and
(kind only) puts `platform-admin` in `opensearch-admins`. See
[platforms/opensearch/README.md](../opensearch/README.md).

**Service-account (M2M) clients (phase 2):**

| Client (owner) | Flows | Service-account realm roles | Used for |
| --- | --- | --- | --- |
| `data-prepper` (opensearch tier) | SERVICE_ACCOUNT | — | Kafka principal (`azp`) via OAuth-over-PLAIN on the `internal` listener; secret shared with Data Prepper from `opensearch-local-vault/data-prepper-oidc-client-secret` |
| `spark` (spark tier) | SERVICE_ACCOUNT | `polaris-lakehouse-writer` | Polaris catalog principal `service-account-spark` + Kafka principal `spark` |
| `clickhouse` (clickhouse tier) | SERVICE_ACCOUNT | `polaris-lakehouse-reader`, `polaris-clickhouse` | Polaris catalog principal `service-account-clickhouse` + Kafka principal `clickhouse` |

Roles are in `spec.client.serviceAccountRoles` of the product-owned client, and the operator grants them. It grants exactly these:
when a client changes, Keycloak takes every other role away from its service account. So don't grant one by hand.

The `kagent` client is browser-SSO only (STANDARD). kagent **agents** no longer
use a Keycloak service account for MCP tools: each agent authenticates with
its own Substrate Actor JWT (issuer `https://idp.ate-system.svc`, see
[platforms/substrate](../substrate/README.md#41-per-agent-identity-actor-jwts-for-downstream-services)).
An agent can instead act as the **calling user** (user token passthrough: the
user's own `kagent` client token is forwarded by `tokenPassthrough`). Per-user
access then follows the user's groups, with no new client. This is not OAuth
OBO: with token exchange, a client would trade that token at Keycloak for an
`opensearch`-audience token (the hardening path in
[IDENTITIES.md §7.6](../../infrastructure/IDENTITIES.md#user-token-passthrough-is-not-oauth-obo)). Restricting which users may start which
agents is not a Keycloak setting: kagent itself has no per-user authorization.
See [IDENTITIES.md §7.6](../../infrastructure/IDENTITIES.md#76-per-user-access-to-agents-and-tools-in-practice).
**Cleanup on a realm that predates this change.** Nothing revokes a role by itself. A realm imported before the change keeps the
now-unused `service-account-kagent` user and its `opensearch-rag-reader` grant.
Fresh realms (every kind recreate, a new dev/prod) never have it. The client
no longer enables service accounts, so the user cannot obtain tokens. Remove
the grant anyway (same admin Secret the sync script reads):

```bash
POD=$(kubectl -n keycloak get pods -l app.kubernetes.io/name=keycloak -o jsonpath='{.items[0].metadata.name}')
KC_ADMIN_USER=$(kubectl -n keycloak get secret keycloak-bootstrap-admin -o jsonpath='{.data.username}' | base64 -d)
KC_ADMIN_PASSWORD=$(kubectl -n keycloak get secret keycloak-bootstrap-admin -o jsonpath='{.data.password}' | base64 -d)
KC=(kubectl -n keycloak exec "$POD" -- /opt/keycloak/bin/kcadm.sh)
"${KC[@]}" config credentials --config /tmp/kcadm-cleanup.config --server http://localhost:8080 \
  --realm master --user "$KC_ADMIN_USER" --password "$KC_ADMIN_PASSWORD"
"${KC[@]}" remove-roles --config /tmp/kcadm-cleanup.config -r platform \
  --uusername service-account-kagent --rolename opensearch-rag-reader
```

## Spark SSO + Polaris catalog roles (product-owned clients)

The spark tier owns three `KeycloakOIDCClient`s
([environments/kind/spark/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/spark/manifests/keycloak-client.yaml));
their secrets come through ESO from `spark-local-vault` (AWS SM
`karchistrate-<env>/spark` in dev/prod), shared with the in-cluster consumers:

| Client | Flows | Used for |
| --- | --- | --- |
| `spark` | **SERVICE_ACCOUNT** (realm role `polaris-lakehouse-writer`) | Every Spark job + Spark Connect: Polaris catalog (principal `service-account-spark`) and Kafka OAuth-over-PLAIN (`azp` → KafkaUser `spark`) |
| `spark-history` | STANDARD (`microprofile-jwt`) | oauth2-proxy in front of the Spark History Server (`allowed-groups: spark-history-viewer`) |
| `spark-connect` | public, **DEVICE** | CLI/notebook token for Spark Connect (kgateway JWT + RBAC `spark-connect-user`). The operator ignores `DEVICE`; `keycloak-realm-reconciler` enables the grant |

| Realm role (group) | Grants |
| --- | --- |
| `polaris-lakehouse-admin` (`lakehouse-admins`) | Polaris `PRINCIPAL_ROLE:lakehouse-admin` → catalog role `catalog-admin` |
| `polaris-lakehouse-writer` (service account `spark`) | `PRINCIPAL_ROLE:lakehouse-writer` → `content-writer` |
| `polaris-lakehouse-reader` (`spark-users`) | `PRINCIPAL_ROLE:lakehouse-reader` → `content-reader` |
| `polaris-clickhouse` (service account `clickhouse`) | `PRINCIPAL_ROLE:clickhouse` → `tenant-reader` in the catalogs of tenants with `grafana` |
| `polaris-<client>` (service account of that client of a tenant) | `PRINCIPAL_ROLE:<client>` → `tenant-writer` or `tenant-reader` in the tenant's catalogs. Made from its document |
| `spark-history-viewer` (`spark-users`, `lakehouse-admins`) | Spark History Server sign-in |
| `spark-connect-user` (`spark-users`, `lakehouse-admins`) | Spark Connect through kgateway |

Polaris itself registers no client: it validates any `platform` realm JWT
(in-cluster JWKS), maps `preferred_username` to a Polaris principal that must
already exist (polaris config Job payload) and `groups` `polaris-<role>` to
principal roles. kind seeds `platform-admin` into `lakehouse-admins` (and a
matching Polaris principal). See [platforms/spark](../spark/README.md) and
[platforms/polaris](../polaris/README.md).

## Agent Substrate CLI (product-owned client)

The substrate tier ([platforms/substrate](../substrate/README.md)) owns the
**public** client `substrate` (`loginFlows: [DEVICE]`,
`environments/<env>/substrate/manifests/keycloak-client.yaml`). Operators use
`scripts/substrate/substrate-token.sh` to obtain an **ID token** (aud
`substrate`) for `kubectl ate --token-file=-`. ate-api-server trusts this realm
as its `keycloak` JWT provider (`substrate/manifests/bootstrap/providers.json`).
On kind it verifies the `https://iam.kind.karchistrate.test` issuer with the per-machine gateway
certificate, which `scripts/bootstrap/deploy-substrate.sh` seeds.

- **No secret.** It is a public client.
- **No realm roles, groups or test users.** Substrate authorizes by individual
  principal (`user:<sub>`) in its own access policies and has no group mapping,
  so a realm role would grant nothing. Admins grant people with
  `kubectl ate update access-policy` (see the substrate README §4).
- `keycloak-realm-reconciler` enables the device grant, the same as for
  `spark-connect`.

## Grafana SSO (product-owned client)

The monitoring tier ([platforms/monitoring](../monitoring/README.md)) owns the
`grafana` `KeycloakOIDCClient` (STANDARD)
([environments/kind/monitoring/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/monitoring/manifests/keycloak-client.yaml)).
Its secret comes through ESO from the same vault key Grafana reads
(`monitoring-local-vault` → AWS SM `karchistrate-<env>/monitoring`,
`grafana-oidc-client-secret`). Grafana uses native OIDC (`auth.generic_oauth`,
PKCE, `auto_login`) and requests `microprofile-jwt`; its `role_attribute_path`
maps the realm roles in `groups`, re-evaluated at every login:

| Realm role (group) | Grafana access |
| --- | --- |
| `grafana-admin` (`grafana-admins`) | GrafanaAdmin: server admin + org Admin |
| `grafana-editor` (`grafana-editors`) | Editor: create/edit dashboards and alert rules |
| `grafana-viewer` (`grafana-viewers`) | Viewer: read-only |
| `clickhouse-admin` (`clickhouse-admins`) | Admin of the organization `ClickHouse` only |
| `clickhouse-user` (`clickhouse-users`) | Editor in the organization `ClickHouse` only: read-only SQL through its data source |
| none of them | login refused (`role_attribute_strict`) |

The `clickhouse-*` roles are the clickhouse tier's
([AUTH.md §3.8](../../infrastructure/AUTH.md#38-native-oidc-with-realm-roles--grafana)
explains the separate organization). They grant nothing in ClickHouse itself.

The realm import adds the roles and groups, and [clients.yaml](../../infrastructure/products/keycloak/realm-reconciler/clients.yaml) gives them to the client; kind also
adds the seeded `platform-admin` to `grafana-admins`. Logout ends the Keycloak
session too (`signout_redirect_url` with `id_token_hint`); the CRD has no
post-logout field, so `https://grafana.<host>/login` is listed in
`redirectUris`. Break-glass: Grafana's local `admin`
(`grafana-admin-credentials`) at `/login?disableAutoLogin=true`.

## Jaeger SSO (product-owned client)

The jaeger tier ([platforms/jaeger](../jaeger/README.md)) owns the `jaeger`
`KeycloakOIDCClient` (STANDARD)
([environments/kind/jaeger/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/jaeger/manifests/keycloak-client.yaml)).
Its secret comes through ESO from the same vault key `jaeger-oauth2-proxy`
reads (`jaeger-local-vault` `jaeger-oidc-client-secret` → AWS SM
`karchistrate-<env>/jaeger` `oidc-client-secret`). The Jaeger UI has no
authentication of its own, so oauth2-proxy (PKCE, scope `microprofile-jwt`)
completes the flow and admits only the realm role in `groups`:

| Realm role (group) | Jaeger access |
| --- | --- |
| `jaeger-viewer` (`jaeger-users`) | Jaeger UI + query API: search and view **every** trace, Monitor (SPM) tab. Jaeger has no per-trace or admin permissions. |
| none | denied by oauth2-proxy |

The realm import adds the role and group in every env, and [clients.yaml](../../infrastructure/products/keycloak/realm-reconciler/clients.yaml) gives the role to the client; kind
also adds the seeded `platform-admin` to `jaeger-users`. Redirect URI:
`https://jaeger.<host>/oauth2/callback`. No break-glass user exists (Jaeger has
none); operators can `kubectl -n jaeger port-forward svc/jaeger-query 16686`.

## Agent Registry SSO + CLI (product-owned clients)

The agentregistry tier ([platforms/agentregistry](../agentregistry/README.md))
owns two `KeycloakOIDCClient`s
([environments/kind/agentregistry/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/agentregistry/manifests/keycloak-client.yaml)):

- `agentregistry` — confidential, STANDARD flow, for
  `agentregistry-oauth2-proxy` in front of the UI. Its secret comes through ESO
  from the same vault key the proxy reads (`agentregistry-local-vault`
  `agentregistry-oidc-client-secret` → AWS SM `karchistrate-<env>/agentregistry`
  `oidc-client-secret`). Redirect URI:
  `https://agentregistry.<host>/oauth2/callback`.
- `agentregistry-cli` — public, DEVICE flow, for `arctl`
  (`scripts/agentregistry/agentregistry-token.sh`).
  `keycloak-realm-reconciler` enables the device grant (the operator ignores
  `DEVICE`).

The Agent Registry server has no authentication or authorization of its own.
oauth2-proxy and agentgateway enforce the realm roles from the
`microprofile-jwt` `groups` claim:

| Realm role (group) | Agent Registry access |
| --- | --- |
| `agentregistry-user` (`agentregistry-users`, also in `agentregistry-admins`) | sign in to the UI; read API (`GET`/`HEAD`/`OPTIONS` `/v0`); registry MCP server (`/mcp/agentregistry`) |
| `agentregistry-publisher` (`agentregistry-admins`) | every other API call: publish/apply, edit, delete, deploy |
| none | denied by oauth2-proxy (UI, edge API) and agentgateway (API, MCP) |

The realm import adds the roles and groups in every env, and [clients.yaml](../../infrastructure/products/keycloak/realm-reconciler/clients.yaml) gives them, and the
audience `agentgateway`, to both clients; kind
also adds the seeded `platform-admin` to `agentregistry-admins`. kagent agents
need no Keycloak identity: they reach the registry MCP server with Substrate
actor JWTs. No break-glass user exists (the server has none); operators can
`kubectl -n agentregistry port-forward svc/agentregistry 12121` (bypasses every
check — use sparingly).

## RustFS console SSO (product-owned client, kind only)

The rustfs tier ([platforms/rustfs](../rustfs/README.md)), the kind stand-in
for AWS S3, owns the `rustfs` `KeycloakOIDCClient`
([environments/kind/rustfs/manifests/keycloak-client.yaml](../../infrastructure/environments/kind/rustfs/manifests/keycloak-client.yaml)):
confidential, STANDARD flow with PKCE, `client_secret_post`. Its secret comes
through ESO from `rustfs-oidc-local-vault` `oidc-client-secret` (the same entry
RustFS reads). RustFS requests the optional `microprofile-jwt` scope and uses
each `groups` value verbatim as a RustFS IAM policy name:

| Realm role (group) | RustFS console access |
| --- | --- |
| `rustfs-admin` (`rustfs-admins`) | policy `rustfs-admin`: every bucket, IAM, configuration |
| `rustfs-viewer` (`rustfs-viewers`) | policy `rustfs-viewer`: list buckets and objects; no object reads (backups hold database contents) |
| none | signs in, but every request is denied |

The kind realm import adds the roles and groups, [clients.yaml](../../infrastructure/products/keycloak/realm-reconciler/clients.yaml) gives the roles to the client, and the import puts the
seeded `platform-admin` in `rustfs-admins`. Redirect URI:
`https://rustfs.kind.karchistrate.test/rustfs/admin/v3/oidc/callback/default`. Workloads never
use SSO. They get 1h STS credentials for their Kubernetes ServiceAccount
(web identity against the cluster issuer, the kind analog of IRSA / Pod
Identity). Only Polaris and Argo Workflows keep a least-privilege static IAM
user. Break-glass: the RustFS root keys in
`rustfs-local-vault`.

## Updating an existing realm

The realm import is **bootstrap only**: the operator's import Job skips a realm that exists. `keycloak-realm-reconciler`, a pod in `keycloak`,
brings the rest in, every 30 seconds ([ADR 0015](../../docs/adr/0015-keycloak-realm-reconciler.md),
[products/keycloak/realm-reconciler](../../infrastructure/products/keycloak/realm-reconciler)). **It only adds**, with one exception: it takes every role
out of the shared scope `microprofile-jwt`, because every client may ask for that one ([ADR 0020](../../docs/adr/0020-tokens-only-for-their-service.md)).

| Read from | What it adds to the realm |
| --- | --- |
| `KeycloakRealmImport` (`realm-import.yaml`) | realm roles, groups with their roles, redirect addresses and web origins of its clients, and the groups of its users |
| ConfigMap `platform-clients` ([clients.yaml](../../infrastructure/products/keycloak/realm-reconciler/clients.yaml)) | which roles and which audiences the tokens of each client of the platform may have, and that `agentgateway` may exchange tokens |
| ConfigMaps with the labels `platform.karchistrate.dev/realm-content: "true"` and `platform.karchistrate.dev/tenant` | roles and groups of a tenant, from its document ([TENANTS.md](../../infrastructure/TENANTS.md#keycloak-for-a-tenant)). The tenant's clients get its roles, and so do `kagent`, `grafana` and `argo-workflows` (`tenantRoles`) |
| `KeycloakOIDCClient` | with `loginFlows: [DEVICE]`, the device grant, which the operator ignores. With only `[SERVICE_ACCOUNT]`, the client's `serviceAccountRoles` in its tokens, and the audience `polaris` if one of them begins with `polaris-`. With the annotation `platform.karchistrate.dev/token-audience: "true"`, its own name as an audience |

Not its task: the clients and the realm roles of their service accounts (the operator), the realm's settings, new users, descriptions of roles that exist, and deletions.

**Is something missing?** The pod is ready only if everything is in the realm, and its log names what isn't:

```bash
kubectl -n keycloak logs deploy/keycloak-realm-reconciler
```

**Adding a product's roles:** add the role and group (plus the kind user's group) to EVERY env's `realm-import.yaml`, and the client with its roles to [clients.yaml](../../infrastructure/products/keycloak/realm-reconciler/clients.yaml), which is one file for all
environments. Without that, the `groups` claim of its tokens is empty, and everybody is refused. A test compares the files. Nothing to run.

**Which audience?** If its tokens go to agentgateway, OpenSearch, Polaris or Spark Connect, the client needs the one of that service. For the service itself, which others call with a token of
Keycloak, take its name as a new audience, refuse every other token there, and add it to `scripts/staging/token-test.sh`.

**Its account** is the client `realm-reconciler` of the realm `platform`, in `realm-import.yaml`, with the secret `realm-reconciler-client-secret` of Keycloak's vault entry. A realm from before
step 1.4a doesn't have it yet. `deploy-argo-cd.sh` adds it, or by hand, also after its secret changed:

```bash
export KUBECONFIG=~/.kube/config-remote          # any cluster; defaults to ~/.kube/config_kind for kind
scripts/bootstrap/sync-keycloak-realm.sh kind --account   # kind | dev | prod, about 25 seconds
```

On dev and prod, first put a random value under that key into the AWS Secrets Manager entry `karchistrate-<env>/keycloak`
([seed-aws-secrets.sh](../../scripts/bootstrap/seed-aws-secrets.sh) does it, also for an entry that exists).

Without `--account`, the script does all of it by hand: for the time when the reconciler doesn't work, for missing kind test users, and for redirect addresses that have to go (after a restored backup). `--dry-run` shows
what would change. Each `kcadm` call starts a JVM, so it takes one to three minutes.

Manual fallback for one role and group. Not idempotent:
a second run fails with `409 Conflict` on `create`:

```bash
NS=keycloak; POD=keycloak-0
USER=$(kubectl -n $NS get secret keycloak-bootstrap-admin -o jsonpath='{.data.username}' | base64 -d)
PASS=$(kubectl -n $NS get secret keycloak-bootstrap-admin -o jsonpath='{.data.password}' | base64 -d)
KC="kubectl -n $NS exec $POD -- /opt/keycloak/bin/kcadm.sh"
$KC config credentials --server http://localhost:8080 --realm master --user "$USER" --password "$PASS"

ROLE=agentgateway-ui-viewer; GROUP=agentgateway-ui-users; CLIENT=agentgateway-ui   # adjust per product
$KC create roles  -r platform -s name=$ROLE
$KC create groups -r platform -s name=$GROUP
$KC add-roles     -r platform --gname $GROUP --rolename $ROLE
# operator-created clients have fullScopeAllowed=false: this client may have the role in its tokens, and no other
CID=$($KC get clients -r platform -q clientId=$CLIENT --fields id --format csv --noquotes)
$KC create clients/$CID/scope-mappings/realm -r platform -b "[$($KC get roles/$ROLE -r platform --fields id,name)]"
```

To create **users** (yourself, testers) or **M2M clients** outside Git, use the
idempotent, untracked `scripts/local/identities.sh` described in
[infrastructure/IDENTITIES.md](../../infrastructure/IDENTITIES.md).

---

## Local access

Add hosts entries (the keycloak secret-seeder / bootstrap does this):

```
127.0.0.1   iam.kind.karchistrate.test
127.0.0.1   cd.argo.kind.karchistrate.test
```

- Keycloak console: `https://iam.kind.karchistrate.test` (admin from `keycloak-bootstrap-admin`).
- Apps: kind seeds `platform-admin` (admin in every product) and
  `limited-user` (least privilege) with generated passwords (keys
  `<user>-password` of Secret `keycloak/keycloak-local-vault`). Your own users and M2M clients:
  [infrastructure/IDENTITIES.md](../../infrastructure/IDENTITIES.md).
- Argo CD: `https://cd.argo.kind.karchistrate.test` — "LOG IN VIA KEYCLOAK" **or** the local admin.

### Rotating the kind credentials

```bash
scripts/bootstrap/rotate-keycloak-credentials.sh   # new values in the vault and in Keycloak
scripts/bootstrap/cnpg-backups.sh backup           # older backups hold the old credentials
```

It covers the master admin, the operator client, `platform-admin`, `limited-user`, the clients `argocd` and `realm-reconciler`, and the
database passwords. For another product's OIDC client: remove its key from `<product>-local-vault`, re-run
`deploy-<product>.sh`, and restart the workloads that read the Secret at startup (argo-server, the oauth2-proxies). The
operator updates the client in Keycloak.

---

## Layout

```
infrastructure/
├── products/keycloak/operator/keycloak-operator.yaml     # vendored operator (no chart), v26.7.3
├── products/keycloak/realm-reconciler/                   # what the operator can't do, with tests (ADR 0015)
├── images/keycloak-operator/images.yaml                  # operator image mirror
├── images/keycloak/images.yaml                           # server image mirror
├── environments/kind/keycloak/
│   ├── db-cluster-values.yaml                            # dedicated CNPG cluster (2 replicas)
│   └── manifests/
│       ├── prereq/namespaces.yaml                        # wave -3: keycloak-system + keycloak
│       ├── prereq/argocd-rbac.yaml                       # wave -2: controller RBAC per ns
│       ├── storage.yaml                                  # dedicated StorageClass + PVs (Retain)
│       ├── db-secrets.yaml                               # ESO SecretStore + credentials
│       ├── db-network-policy.yaml                        # default-deny :5432
│       ├── keycloak-instance.yaml                        # Keycloak CR (2 replicas)
│       ├── networking.yaml                               # HTTPRoute iam.kind.karchistrate.test
│       ├── realm-import.yaml                             # argocd OIDC client + argocd-admins; argo-workflows-admin role/group
│       └── realm-reconciler/                             # image and the API server's address for products/keycloak/realm-reconciler
├── environments/kind/appsets/kind-keycloak.yaml  # the isolated tier
└── bootstrap/
    ├── templates/additional-projects.yaml                # generic scoped AppProjects
    └── ../environments/kind/bootstrap/values.yaml        # keycloak-tenant project + Argo CD OIDC
```

## Deploy

Keycloak ships with the environment's normal bootstrap:

```bash
scripts/bootstrap/deploy-argo-cd.sh kind    # one-time; then GitOps takes over
```

Then push + sync (or wait for auto-sync). Verify:

```bash
kubectl -n argocd get applications | grep keycloak
kubectl -n keycloak-system get deploy keycloak-operator
kubectl -n keycloak get keycloak,cluster,statefulset,networkpolicy
```

## Operations / gotchas

- **Upgrades:** re-run [scripts/staging/vendor-keycloak-operator.sh](../../scripts/staging/vendor-keycloak-operator.sh)
  at the new version and bump the image tags together — see
  [UPGRADING.md](../../infrastructure/UPGRADING.md) "Special case — operator with
  NO Helm chart (Keycloak)". Review the CRD diff; keep the operator at sync-wave
  `0`.
- **Secrets are generated** per kind cluster by
  [deploy-keycloak.sh](../../scripts/bootstrap/deploy-keycloak.sh). In dev/prod,
  swap the ESO SecretStore provider to a real vault and provision the OIDC client
  secret via `KeycloakOIDCClient`/vault rather than inline in Git.
- **Realm import** only works against the **real DB** (not `dev-file`) and is
  **bootstrap only**. `keycloak-realm-reconciler` brings later additions into the realm
  (see "Updating an existing realm").
