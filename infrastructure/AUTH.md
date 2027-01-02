# Authentication & authorization — how the platform does auth

How every component in this repo proves **who** is calling (authentication) and
decides **what** they may do (authorization), for both **humans** (SSO) and
**machines** (M2M). Companion to [ADDING-A-PRODUCT.md](ADDING-A-PRODUCT.md) and
[ADDING-A-TENANT.md](ADDING-A-TENANT.md).
To create or recreate the identities themselves (break-glass, test users,
your own user, M2M clients, agents), see [IDENTITIES.md](IDENTITIES.md).

> **Living document.** When you add a product, add a row to the
> [summary table](#1-summary-table--every-component-that-does-auth), a section
> under the matching pattern, and a diagram if it introduces a new flow. See
> [§9 Adding a product](#9-adding-a-product--auth-checklist).

---

## 0. Vocabulary (read once)

| Term | Meaning here |
| --- | --- |
| **IdP** | Keycloak, realm **`platform`**. The single identity provider for humans and machines. |
| **Client** | An application *registered* with Keycloak (has a `client_id` + secret). Clients are **owned by the product** (`KeycloakOIDCClient` in `<product>/manifests/keycloak-client.yaml`), except the bootstrap `argocd` client in the realm import. |
| **User** | A human identity in the realm. Users, **groups** and **realm roles** are realm-level (`keycloak/manifests/realm-import.yaml`), never per-client. |
| **Authorization code flow** (`STANDARD`) | Browser SSO: redirect to Keycloak login → code → tokens. |
| **Client credentials** (`SERVICE_ACCOUNT`) | M2M: a client exchanges its own id+secret for an access token. No human. |
| **Direct grant** (`DIRECT_GRANT`) | Username/password → token. Only enabled on M2M test clients for CLI token tests. |
| **JWKS validation** | A resource server verifies a JWT's signature locally with Keycloak's public keys (`/protocol/openid-connect/certs`) and checks `iss` — no call to Keycloak per request. |
| **`groups` claim** | Two sources: Argo CD's client has a **group-membership mapper** (group names). Product clients can't declare mappers, so they request the built-in **`microprofile-jwt`** scope, whose `groups` claim carries **realm roles**: those that the person or service account has, and that [clients.yaml](products/keycloak/realm-reconciler/clients.yaml) gives to this client ([ADR 0020](../docs/adr/0020-tokens-only-for-their-service.md)). The scope itself has no roles, so a tenant's program that asks for it gets none of the platform's. |
| **Audience (`aud`)** | The service that a token is meant for: `agentgateway`, `opensearch`, `polaris` or `spark-connect`. Each refuses every other token. The same file gives a client its audiences; a client that signs in to Polaris with a role of its own gets `polaris` by itself. ID tokens always have their own client as the audience. |
| **Split-horizon `iam.kind.karchistrate.test`** | Tokens carry `iss = https://iam.kind.karchistrate.test/realms/platform` (Keycloak's public URL). On the host, the managed block in `/etc/hosts`, or DNS of your own domain → kgateway; in-cluster a CoreDNS rewrite → kgateway Service ([kind/scripts/deploy-kgateway.sh](../kind/scripts/deploy-kgateway.sh)). JWKS fetches use the in-cluster `keycloak-service:8080` directly. |
| **Static key** | A long-lived access key + secret key (an IAM user's credentials). It must be stored and distributed (vault → ESO → Secret) and works for whoever holds it until someone rotates it. See §4.12. |
| **Web identity** (IRSA / Pod Identity) | No stored secret: the pod presents its short-lived, kubelet-rotated Kubernetes ServiceAccount token to STS (`AssumeRoleWithWebIdentity`) and gets **1h temporary** credentials scoped to that ServiceAccount. EKS Pod Identity in dev/prod; RustFS STS + an admission policy on kind. See §4.12. |

---

## 0.1 Keycloak as the identity provider — and how it differs from a domain controller

### What Keycloak is here

Keycloak plays two roles at once:

- **Identity provider (IdP)** — it holds (or federates) the user accounts, runs
  the login page, verifies credentials, and keeps the user's **SSO session**.
- **OpenID Connect provider / OAuth 2.0 authorization server** — after login it
  issues **signed tokens** (ID token, access token, refresh token) to registered
  **clients**. Applications never see a password; they trust Keycloak's
  signature (JWKS) and the `iss` claim, and read identity and roles from claims
  (`sub`, `email`, `groups`, `azp`, …).

Apps therefore delegate *authentication* entirely to Keycloak and only do
*authorization* themselves, based on token claims (§3, §4).

### Keycloak vs a domain controller

A **domain controller** (Active Directory Domain Services, or an LDAP + Kerberos
server like FreeIPA) is a **directory service** for a network/intranet. Keycloak
is a **web/API token service**. They solve overlapping but different problems:

| | Domain controller (AD DS / LDAP + Kerberos) | Keycloak (this platform) |
| --- | --- | --- |
| Primary job | Directory of users, groups, **computers**, policies for an organisation's network | Single sign-on and token issuance for **web apps and APIs** |
| Protocols | Kerberos / NTLM tickets, LDAP queries/binds | OIDC, OAuth 2.0, SAML 2.0 (HTTPS + JWT) |
| Who authenticates | Users **and domain-joined machines/services** on the LAN | Users in a browser/CLI, and **OAuth clients** (M2M) |
| Credential proof sent to apps | Kerberos ticket, or the app does an LDAP bind with the user's password | Signed JWT — the app never handles the password |
| Authorization data | Group memberships in the directory (LDAP attributes), Group Policy | Claims in the token (`groups`, realm roles, scopes) mapped by Keycloak |
| Scope of trust | Inside the domain / forest | Any app that trusts the realm's issuer + JWKS (works across clusters, clouds, the internet) |
| Machine identity | Computer accounts, service accounts with SPNs | OAuth clients with `client_credentials`; workloads also use K8s ServiceAccounts / EKS Pod Identity |
| Device management | Group Policy, domain join | None — not a device/endpoint manager |

They are **complementary**: in an enterprise, Keycloak often sits *in front of*
a domain controller, presenting its users to modern apps as OIDC tokens.

### How we do user authentication instead

We run **no domain controller and no LDAP**. The **`platform` realm's own user
store** is the system of record:

- **Accounts** live in Keycloak's database (the CNPG `keycloak-db` cluster).
  Passwords are stored hashed by Keycloak (argon2 by default in Keycloak 26) —
  no app ever stores or sees them.
- **Groups and realm roles** live in the realm and drive authorization
  (`argocd-admins`, `argo-workflows-admins`, `agentgateway-ui-users`, …).
- **Provisioning**: kind seeds test users (`platform-admin`, `limited-user`)
  via the realm import; personal users and M2M clients come from an untracked,
  idempotent `kcadm` script, or the Admin Console (`https://iam.kind.karchistrate.test/admin`).
  See [IDENTITIES.md](IDENTITIES.md).
- **Login + SSO**: Keycloak hosts the login page and sets an SSO session cookie
  on its own host. The first app redirects you to log in; every other app that
  redirects to Keycloak afterwards gets a token **without a second prompt**.

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant A1 as App 1 (e.g. Argo CD)
  participant K as Keycloak (iam.kind.karchistrate.test)
  participant DB as keycloak-db (users, hashed passwords)
  participant A2 as App 2 (e.g. agentgateway UI)
  U->>A1: open app
  A1-->>U: redirect to Keycloak (client A1)
  U->>K: username + password
  K->>DB: verify password hash, load groups/roles
  K-->>U: SSO session cookie on iam.kind.karchistrate.test + code for A1
  U->>A1: code, A1 exchanges it for tokens
  U->>A2: open second app
  A2-->>U: redirect to Keycloak (client A2)
  U->>K: request carries SSO cookie
  K-->>U: code for A2 immediately (no login prompt)
  U->>A2: code, A2 exchanges it for tokens
```

### Where a domain controller or corporate IdP would plug in

If user accounts should come from an existing directory or corporate IdP, Keycloak
stays the **only issuer the apps trust** — nothing in the products changes.
Keycloak supports two integration styles:

```mermaid
flowchart LR
  subgraph today [Today - local users]
    U1[User] --> K1[Keycloak login] --> S1[(Keycloak DB)]
  end
  subgraph fed [Option A - User Federation]
    U2[User] --> K2[Keycloak login] -- LDAP bind / Kerberos --> DC[(Active Directory / LDAP)]
  end
  subgraph broker [Option B - Identity Brokering]
    U3[User] --> K3[Keycloak] -- redirect OIDC / SAML --> IDP[Entra ID / Okta / Google]
  end
  K1 --> T[Signed OIDC tokens to apps]
  K2 --> T
  K3 --> T
```

| Option | How it works | When to use |
| --- | --- | --- |
| **Local users** (current) | Accounts + passwords in Keycloak's DB | kind, small teams, break-glass accounts |
| **User Federation (LDAP/AD)** | Keycloak validates the password against AD/LDAP (bind or Kerberos/SPNEGO) and imports/syncs the user and group membership | You already run a domain controller and want AD groups to drive app roles |
| **Identity Brokering (OIDC/SAML)** | Keycloak redirects to the corporate IdP, receives its assertion, links/creates a local user, and maps upstream groups/claims to realm groups/roles | Cloud IdPs (Entra ID, Okta, Google); the planned path for dev/prod real users |

In every option, the apps' configuration (§3, §4) is unchanged: they still
redirect to Keycloak and authorize on the same realm groups/roles.

---

## 1. Summary table — every component that does auth

| Component | Who → what | AuthN mechanism | Credential / secret source (kind → dev/prod) | AuthZ decided by | Keycloak client (flows) |
| --- | --- | --- | --- | --- | --- |
| **Keycloak** (admin) | Admin → Keycloak console / `kcadm` | Username/password, master realm | `keycloak-bootstrap-admin` via ESO (`keycloak-local-vault` → AWS SM `karchistrate-<env>/keycloak`) | Master-realm admin (break-glass) | — |
| **Keycloak operator** | Operator → Keycloak Admin API (`client-admin-api:v2`) | Client credentials, master realm | `keycloak-admin` (`operator-client-id/secret`) via ESO | Master-realm service account | `keycloak-operator` (master realm) |
| **Realm reconciler** | `keycloak-realm-reconciler` → Keycloak Admin API, realm `platform` ([ADR 0015](../docs/adr/0015-keycloak-realm-reconciler.md)) | Client credentials, realm `platform` | `keycloak-realm-reconciler` via ESO (`realm-reconciler-client-secret` of Keycloak's vault entry), mounted as a file | `realm-management`: `manage-clients`, `manage-users`, `view-realm`, `manage-realm`. Nothing in `master`; **NetworkPolicy**: out only to Keycloak and the API server, in from nobody | `realm-reconciler` (realm import) |
| **Keycloak → Postgres** | Keycloak JDBC → CNPG `keycloak-db` | SCRAM-SHA-256 (`pg_hba host all all all scram-sha-256`), no TLS yet | `keycloak-db-app` via ESO | DB owner role + **NetworkPolicy** (only Keycloak/CNPG pods reach :5432) | — |
| **Argo CD** (UI/CLI) | Human → argocd-server | OIDC auth code (native in Argo CD) | Secret `argocd/argocd-oidc-client`: on kind generated by `deploy-keycloak.sh`, in dev/prod via ESO (AWS SM `karchistrate-<env>/keycloak` `argocd-oidc-client-secret`) | `policy.csv`: group `argocd-admins` → `role:admin`, `argocd-viewers` → `role:readonly`; no default role (other users see nothing) | `argocd` (realm import, STANDARD + group mapper) |
| **Argo CD** break-glass | Human → argocd-server | Local `admin` password | `argocd-initial-admin-secret` (generated) | Built-in admin | — |
| **Argo CD** → Git | repo-server → GitHub | none for a public repo; a private fork: HTTPS token | Private fork only: repo credential Secret created by `deploy-argo-cd.sh` from `ARGOCD_REPO_TOKEN` | GitHub token scope | — |
| **Argo CD** → cluster | application-controller → K8s API | ServiceAccount token | K8s | Per-product namespaced `Role` (prereq `argocd-rbac.yaml`) + narrow bootstrap `ClusterRole` + **AppProjects** | — |
| **Argo Workflows** (UI/API) | Human → argo-server | OIDC auth code (native SSO) **or** `client` mode (K8s bearer token, break-glass) | `argo-server-sso` (inline on kind; ESO `karchistrate-<env>/argo-workflows` `oidc-client-secret`) | `rbac-rule` annotations on ServiceAccounts: realm role `argo-workflows-admin` → admin SA; `argo-workflows-viewer` → read-only SA; a gate's approver role → that gate's approver SA (§3.2); everyone else → **no access** (no SA matches) | `argo-workflows` (STANDARD, `microprofile-jwt`) |
| **Argo Workflows** → S3 (dev/prod) | controller/server → S3 | **EKS Pod Identity** (`useSDKCreds: true`) | Terraform `pod-identity-role` associations | IAM policy on the bucket | — |
| **Argo Events** webhook | External caller → `events.<host>/trigger` | Static **bearer token** (`authSecret`) | `argo-events-webhook-auth` (inline on kind; AWS SM `webhook-token`) | Possession of token | — |
| **kagent** (UI) | Human → oauth2-proxy → kagent UI | OIDC auth code at **oauth2-proxy** | `kagent-oauth2-proxy` via ESO (`kagent-local-vault` → AWS SM `karchistrate-<env>/kagent`) | Proxy `allowed-group: kagent-user` (group `kagent-users`); **NetworkPolicy**: UI reachable only from oauth2-proxy | `kagent` (STANDARD, `microprofile-jwt`) |
| **kagent** controller API | Browser `/api/` → oauth2-proxy → **agentgateway** → controller | The session's **access token**, sent by oauth2-proxy in `X-Forwarded-Access-Token`, **verified by agentgateway** (Strict, JWKS, `aud=agentgateway`) | Same session (refreshed every 4m) | agentgateway route policy: CEL `'kagent-user' in jwt.groups`; `X-Agent-Name`/`X-User-Id` stripped; controller `trusted-proxy` | `kagent` |
| **kagent** agents / UI server → controller | Agents (substrate actors, via `ate-system/atenet-egress`), UI SSR → `kagent-controller:8083` | UI SSR: forwarded user JWT, **not verified** (`trusted-proxy`). Agents: substrate-injected **actor JWT** (issuer `https://idp.ate-system.svc`), **verified** by the controller's actor verifier | Propagated from the user's request; actor JWTs minted by substrate | **NetworkPolicy** `kagent-controller-ingress` (agentgateway, UI, substrate egress gateway only) | — |
| **kagent** → LLM | agents → Anthropic or OpenAI | API key | `kagent-anthropic` (`ANTHROPIC_API_KEY`), `kagent-openai` (`OPENAI_API_KEY`) via ESO | Provider account | — |
| **kagent** → Postgres | controller → CNPG `kagent-db` | SCRAM-SHA-256 over TLS; **owner** login (migrations) + **read/write** login (runtime), each `SET ROLE` | `kagent-postgres-owner/-readwrite` via ESO (`kagent-local-vault` → AWS SM `karchistrate-<env>/kagent`); logins created by the `kagent-db-setup` Job (upstream `setup.sql`) | NOLOGIN roles `kagent_owner` / `kagent_readwrite` on schema `kagent` | — |
| **kagent** → **Agent Substrate** API / actors | controller → `api.ate-system.svc:443`, `atenet-router` | **mTLS**, SPIFFE pod certificate `spiffe://cluster.local/ns/kagent-system/sa/kagent-controller` (substrate podcert signer) | kubelet-projected `podCertificate` (rotating) | Substrate **bootstrap owner** (creates atespaces); router `ingressAllowedSPIFFEIDs`; `ate.dev/api-access=true` namespace label | — |
| **Substrate** API (people) | Operator → `kubectl ate` → ate-api-server | **Keycloak ID token** (device flow, `aud=substrate`) via JWT provider `keycloak` | `scripts/substrate/substrate-token.sh` | Substrate **access policies** (OpenFGA) on principal `user:<sub>` — no group mapping | `substrate` (PUBLIC, DEVICE) |
| **Substrate** API (break-glass) | Cluster admin → ate-api-server | ServiceAccount token (aud `api.ate-system.svc`), JWT provider `kubernetes` (auto-detected issuer) | `kubectl -n ate-system create token substrate-admin` | **Bootstrap owner** (global `owner`); kind also `ate-client` | — |
| **Substrate** internals | components, workers, actors | mTLS SPIFFE pod certificates; per-actor JWTs (`actor-id-jwt-pool`); egress CONNECT tunnels | CA/JWT pools generated **in-cluster** by the `substrate-bootstrap` Job | Substrate system roles; egress policies; default-deny ingress NetworkPolicy in `ate-system` | — |
| **Substrate** → Postgres / S3 | ate-api-server → CNPG `substrate-db`; object-store plugins → snapshots | SCRAM over TLS (owner + read/write logins); S3: kind static RustFS keys, dev/prod **EKS Pod Identity** | ESO (`substrate-local-vault` → AWS SM `karchistrate-<env>/substrate`); Terraform `substrate_api_server` / `substrate_atelet` roles | NOLOGIN roles on schema `substrate`; IAM scoped to `<prefix>-substrate-snapshots` (+ ECR pull for atelet) | — |
| **agentgateway** UI | Human → oauth2-proxy → proxy admin `:15000/ui` | OIDC auth code at **oauth2-proxy** (PKCE) | `agentgateway-ui-oauth2-proxy` (inline on kind; ESO `ui-oidc-client-secret`/`ui-cookie-secret`) | Proxy `allowed-groups: agentgateway-ui-viewer` (realm role via group `agentgateway-ui-users`); edge path allow-list; **NetworkPolicy** on :15000; UI read-only | `agentgateway-ui` (STANDARD, `microprofile-jwt`) |
| **agentgateway** East/West | Agent / MCP / A2A caller → `agentgateway:8080` | **JWT bearer**, validated via JWKS (`mode: Strict`) | Caller's Keycloak token | `AgentgatewayPolicy` (a token of the realm with the audience `agentgateway`; CEL `authorization` rules per route) | `agentgateway` (SERVICE_ACCOUNT, DIRECT_GRANT), with which it exchanges people's tokens (§4.5) |
| **agentgateway** LLM egress (OpenAI) | OpenSearch ML connectors → `agentgateway:8080/llm/openai/*` → api.openai.com | **API key** (`x-api-key`) on the route — the route-level policy replaces the Gateway's Strict JWT with `mode: Optional` (field-level merge) and adds `apiKeyAuthentication` | Client keys: `llm-egress-api-keys` via ESO (opensearch: `opensearch-local-vault/llm-gateway-api-key`); OpenAI key `llm-openai` via ESO from `kagent-local-vault` — **injected by the gateway**, never held by clients | Possession of a listed key (`metadata.client` usable in CEL) | — |
| **kagent** agents → MCP tools | Agent actor → substrate egress gateway (`atenet-egress`) → agentgateway `/mcp/actors/*` | **Substrate Actor JWT** — the agent's OWN identity (`sub=actor/kagent/<actor>`, aud `opensearch`, 900 s), minted + injected by substrate (`RemoteMCPServer.spec.actorJwt`); the runtime holds only a placeholder | none (keys: `ate-system/actor-id-jwt-pool`, never leave substrate) | agentgateway route policy: ONLY issuer `https://idp.ate-system.svc` + CEL `actor/kagent/` prefix; OpenSearch `openid_substrate_actor_auth_domain` → `platform_rag_read`; JWKS over TLS via `substrate-ca-bundle` | — (no Keycloak client) |
| **OpenSearch MCP servers** | agentgateway `/mcp/opensearch` → `opensearch-mcp-server:9900`; `/mcp/opensearch-ml` → `opensearch:9200/_plugins/_ml/mcp` | Caller's Keycloak JWT (`aud=agentgateway`), which agentgateway **exchanges** at Keycloak for one with `aud=opensearch` and only the caller's OpenSearch roles (backend auth **`oauthTokenExchange`**); the py server forwards that one (`OPENSEARCH_HEADER_AUTH`) — **no credentials of its own** | Caller's token; `agentgateway-oidc-client` (the secret of the client `agentgateway`) via ESO | Route CEL: `opensearch-rag-reader`/`-writer`/`opensearch-admin` in `groups`; then OpenSearch `roles_mapping.yml` (tools run as the caller); **NetworkPolicy** :9900 from `agentgateway` only | (caller's client) |
| **Kafka** external | App → kgateway (TLS passthrough) → broker `oauth` listener :9095 | **SASL/OAUTHBEARER**; token from **client credentials**; broker validates via JWKS + `iss` | `kafka-app-oidc-client` (inline on kind; ESO `karchistrate-<env>/kafka`) | Strimzi **simple ACLs** on `KafkaUser` named after the client (`principal = azp`) | `kafka-app` (SERVICE_ACCOUNT, DIRECT_GRANT) |
| **Kafka** internal (`internal` :9096, TLS) | In-cluster consumers (Data Prepper) → `kafka-kafka-bootstrap.kafka.svc:9096` | **SASL/OAUTHBEARER** or **OAuth-over-PLAIN** (client sends Keycloak clientId/secret as PLAIN credentials; the broker runs client credentials and validates the token via JWKS — issuer check off for PLAIN only) | `data-prepper-kafka-credentials` = `data-prepper` client secret via ESO (`opensearch-local-vault`) | KafkaUser ACLs on principal = `azp` (`data-prepper`: Read `rag-documents`); `networkPolicyPeers`: `opensearch` pods `app.kubernetes.io/name=data-prepper` only | `data-prepper` (SERVICE_ACCOUNT) |
| **Kafka** inter-broker / operators | Brokers, Strimzi operators | mTLS (Strimzi-managed internal listener + cluster CA) | Strimzi-generated certs | Strimzi super users | — |
| **OpenSearch Dashboards** | Human → kgateway → Dashboards `:5601` | OIDC auth code (native, OpenSearch security plugin `openid`) | `opensearch-dashboards-oidc` (client secret + cookie password) via ESO (`opensearch-local-vault` → AWS SM `karchistrate-<env>/opensearch`) | Realm roles in `groups` (`microprofile-jwt`) → backend roles → `roles_mapping.yml`: `opensearch-admin` → `all_access`, `opensearch-user` → `readall`; **NetworkPolicy**: :5601 only from `kgateway-system` | `opensearch-dashboards` (STANDARD, `microprofile-jwt`) |
| **OpenSearch** REST (in-cluster only, `:9200`, TLS) | Agents / MCP / ingest / pods → `opensearch.opensearch.svc:9200` | Ordered authc chain: **mTLS client cert** (`clientcert`, CN) · **Keycloak JWT** (`openid`, JWKS in-cluster, `required_issuer`, `required_audience: opensearch,opensearch-dashboards`) · **Kubernetes ServiceAccount JWT** (`openid`, `required_audience: opensearch`) · basic (internal users) | cert-manager client certs; caller's Keycloak token; projected SA token | `roles_mapping.yml` (backend roles / users / CNs) → roles `platform_rag_read`/`_write`, `platform_jaeger_write`/`_read`, `all_access`; **NetworkPolicy** :9200 from `opensearch`, `opensearch-system`, `agentgateway`, `jaeger` | consumer's own client (e.g. `kagent`: service account with realm role `opensearch-rag-reader`) |
| **OpenSearch** break-glass / system | Human / operator / Dashboards server → REST | Basic auth, internal users DB (only `admin`, `kibanaserver`) | `opensearch-admin-credentials`, `opensearch-dashboards-credentials` via ESO; **operator** writes the bcrypt hashes | `admin` → `all_access`; `kibanaserver` → `kibana_server` | — |
| **OpenSearch** securityconfig / platform config | `securityadmin` Job, `opensearch-config` Job → REST | mTLS: `CN=opensearch-admin` (`adminDn`, super-admin), `CN=opensearch-config` (→ `all_access`) | cert-manager Certificates from `platform-internal-ca` | `plugins.security.authcz.admin_dn`; `roles_mapping.yml` | — |
| **OpenSearch** node ↔ node | transport `:9300` | mTLS (`nodesDn: CN=opensearch-node`) | cert-manager `opensearch-node-tls` (hot-reloaded) | `plugins.security.nodes_dn` | — |
| **Data Prepper** → OpenSearch | opensearch sink → `opensearch:9200` (`rag-platform`) | **mTLS client cert** `CN=data-prepper` (clientcert authc; sink `authentication.client_certificate`, Data Prepper ≥ 2.16) | cert-manager `data-prepper-client-tls` | `roles_mapping.yml` user `data-prepper` → `platform_rag_write` + `platform_ingest_sink` | — |
| **Spark History Server** (UI) | Human → kgateway → oauth2-proxy → History Server `:18080` | OIDC auth code at **oauth2-proxy** (PKCE) | `spark-history-oauth2-proxy` via ESO (`spark-local-vault` → AWS SM `karchistrate-<env>/spark` `spark-history-oidc-client-secret`/`-cookie-secret`) | Proxy `allowed-groups: spark-history-viewer` (groups `spark-users`, `lakehouse-admins`); **NetworkPolicy**: :18080 only from the proxy, :4180 only from `kgateway-system` | `spark-history` (STANDARD, `microprofile-jwt`) |
| **Grafana** (UI/API) | Human → kgateway → Grafana `:3000` | OIDC auth code + PKCE (native, `auth.generic_oauth`, `auto_login`) | `grafana-oidc-client` via ESO (`monitoring-local-vault` → AWS SM `karchistrate-<env>/monitoring` `grafana-oidc-client-secret`) | Realm roles in `groups` (`microprofile-jwt`) → `role_attribute_path`: `grafana-admin` → GrafanaAdmin, `grafana-editor` → Editor, `grafana-viewer` → Viewer, else **denied** (`role_attribute_strict`); **NetworkPolicy**: :3000 only from `kgateway-system` (+ `monitoring`) | `grafana` (STANDARD, `microprofile-jwt`) |
| **Grafana** break-glass | Human → Grafana | Local `admin` password (`/login?disableAutoLogin=true`, API basic auth) | `grafana-admin-credentials` via ESO (same vault/AWS SM entry, `grafana-admin-password`) | Built-in server admin | — |
| **Grafana → Postgres** | Grafana → CNPG `grafana-db` | SCRAM-SHA-256 over **TLS `verify-full`** (CNPG CA); server rejects non-TLS (`hostnossl … reject`) | `grafana-db-app` (CNPG-generated) | DB owner role + **NetworkPolicy** (Grafana, CNPG peers, `cnpg-system`) | — |
| **Jaeger** (UI/API) | Human → kgateway → oauth2-proxy → jaeger-query `:16686` | OIDC auth code at **oauth2-proxy** (PKCE) | `jaeger-oauth2-proxy` via ESO (`jaeger-local-vault` → AWS SM `karchistrate-<env>/jaeger` `oidc-client-secret`/`cookie-secret`) | Proxy `allowed-groups: jaeger-viewer` (group `jaeger-users`); Jaeger has **no per-trace RBAC** (all traces); **NetworkPolicy**: :16686 only from the proxy, :4180 only from `kgateway-system` | `jaeger` (STANDARD, `microprofile-jwt`) |
| **Jaeger** OTLP ingest | kgateway edge, agentgateway, kagent controller + agents (via `atenet-egress`), substrate → `jaeger-collector:4317/4318` | **None** (OTLP carries no platform identity) | — | **NetworkPolicy** producer allow-list (`kagent-system`, `kagent`, `ate-system`, `agentgateway`, `kgateway-system`); in-cluster only, never routed at the edge | — |
| **Jaeger** → OpenSearch | jaeger-collector (write) / jaeger-query (read) → `opensearch:9200` | **mTLS client certs** `CN=jaeger-collector` / `CN=jaeger-query` (clientcert authc), reloaded hourly | cert-manager `jaeger-{collector,query}-opensearch-client-tls` | `roles_mapping.yml` → `platform_jaeger_write` (jaeger-* templates + bulk) / `platform_jaeger_read` (search jaeger-*) | — |
| **Agent Registry** (UI) | Human → kgateway → agentregistry-oauth2-proxy → agentregistry `:8080` (UI pages; `/v0` goes through agentgateway, next row) | OIDC auth code at **oauth2-proxy** (PKCE); the OSS server has **no authentication** | `agentregistry-oauth2-proxy` via ESO (`agentregistry-local-vault` → AWS SM `karchistrate-<env>/agentregistry` `oidc-client-secret`/`cookie-secret`) | Proxy `allowed-groups: agentregistry-user`; **NetworkPolicy**: server :8080 only from the proxy, agentgateway and Prometheus pods | `agentregistry` (STANDARD) |
| **Agent Registry** REST API (`/v0`) | UI (the session's access token, sent by oauth2-proxy in `X-Forwarded-Access-Token`), `arctl` (device-flow token, edge), in-cluster clients (`agentgateway…:8080/agentregistry`) → agentgateway → server | **Keycloak JWT at agentgateway** (Strict, `aud=agentgateway`; the route for the edge reads the proxy's header, policy `agentregistry-api-token`); edge bearers are also verified by oauth2-proxy (`azp` `agentregistry`/`agentregistry-cli`) | Caller's token | agentgateway CEL per HTTP method: `GET`/`HEAD`/`OPTIONS` → `agentregistry-user`, anything else → `agentregistry-publisher`. The server authorizes nothing | `agentregistry-cli` (DEVICE, public) |
| **Agent Registry** MCP (read-only) | Keycloak principals → `/mcp/agentregistry`; kagent agents → `/mcp/actors/agentregistry` → server `:31313` | Keycloak JWT / **Substrate Actor JWT** (issuer `https://idp.ate-system.svc`, `aud agentregistry`) | Caller's token (agents: injected by `atenet-egress`) | Route CEL `agentregistry-user` / `sub` starts with `actor/kagent/`; backend `mcp.authorization` pins the read-only tool/prompt list; **NetworkPolicy** :31313 from `agentgateway` only | — |
| **Agent Registry** → Postgres | server → CNPG `agentregistry-db` | SCRAM-SHA-256 over TLS (`hostssl` only; server cert not verified — the chart can't mount the CA) | CNPG-generated `agentregistry-db-app` (`uri`) | DB owner `agentregistry`; **NetworkPolicy** `agentregistry-db` | — |
| **RustFS** console (kind) | Human → kgateway → RustFS console `:9001` (HTTPS re-encrypt, BackendTLSPolicy) | OIDC auth code **in RustFS** (PKCE, `client_secret_post`), STS session | `rustfs-oidc` via ESO (`rustfs-oidc-local-vault`) | `groups` claim values = RustFS IAM policy names (`rustfs-admin` / `rustfs-viewer`); **NetworkPolicy** :9001 only from `kgateway-system` | `rustfs` (STANDARD, `microprofile-jwt`) |
| **RustFS** S3 API (kind S3 stand-in) | CNPG Barman sidecars, Substrate, OpenSearch, Spark, History Server, Argo Workflows; Polaris (static) → `rustfs-svc.rustfs.svc:9000` (HTTPS, platform CA) | **STS web identity** (kind analog of IRSA): token + AWS SDK settings injected by a built-in MutatingAdmissionPolicy for opted-in ServiceAccounts (aud `rustfs-sts`) → `AssumeRoleWithWebIdentity`, verified against the cluster issuer → 1h SigV4 credentials. Polaris: least-privilege static IAM user (SigV4) | none for web identity; static users: per-user vault Secret → consumer ESO (`get` on that one Secret) | policy named after the token `sub` (`system:serviceaccount:<ns>:<sa>`) = own bucket / prefixes (`rustfs/manifests/iam.yaml`); Polaris vends table-scoped `AssumeRole` credentials; **NetworkPolicy** :9000 consumer-namespace allow-list | — |
| **Alertmanager** → SNS (dev/prod) | in-cluster Alertmanager → SNS `karchistrate-<env>-alerts` | SigV4, **EKS Pod Identity** (`monitoring/kube-prometheus-stack-alertmanager`) | Terraform `pod-identity-role` `karchistrate-<env>-alertmanager` | IAM: `sns:Publish` + KMS on that topic only | — |
| **Spark Connect** (gRPC) | User / notebook / agent → kgateway (`spark-connect.<host>:443`) → Spark Connect `:15002` | **Keycloak JWT** (`Authorization: Bearer`, gRPC metadata) validated **at kgateway** (`GatewayExtension` JWT provider, Strict, in-cluster JWKS, public `iss`, `aud=spark-connect`); users obtain it with the **device flow** | User's token (`scripts/spark/spark-connect-token.sh`) | `TrafficPolicy` CEL RBAC: `'spark-connect-user' in …jwt_authn.payload.groups`; **NetworkPolicy** :15002 only from `kgateway-system`. The server's own catalog/Kafka identity is `spark` (no end-user propagation) | `spark-connect` (public, DEVICE — enabled by `keycloak-realm-reconciler`) |
| **Spark jobs** → Polaris | Driver (Iceberg REST client / Polaris Spark client) → `polaris:8181/api/catalog` | **OAuth2 client credentials** against Keycloak (`oauth2-server-uri`, scope `microprofile-jwt`); Polaris validates the JWT (mixed auth, JWKS, `quarkus.oidc.token.audience: polaris`) | `spark-platform-credentials/polaris-credential` (`spark:<secret>`, ESO) injected as `-Dspark.sql.catalog.lakehouse.credential` via `SPARK_SUBMIT_OPTS` — never in the SparkApplication; redacted in the Spark UI | Polaris principal = `preferred_username` (`service-account-spark`, pre-created by the config Job); `groups` `polaris-lakehouse-writer` → `PRINCIPAL_ROLE:lakehouse-writer` → catalog role `content-writer` (`CATALOG_MANAGE_CONTENT`) | `spark` (SERVICE_ACCOUNT; realm role in `serviceAccountRoles`) |
| **Spark jobs** → Kafka | Drivers/executors → `internal` listener :9096 | **OAuth-over-PLAIN** (as Data Prepper) | `spark-platform-credentials/kafka-sasl-password` (same `spark` secret) + Strimzi CA copy `spark-kafka-ca` | KafkaUser `spark` ACLs (Read `app-events`; Read/Write `spark.*`; groups `spark*`); `networkPolicyPeers`: `spark` pods with `spark-role` driver/executor | `spark` |
| **Spark** → S3 (dev/prod) | Drivers + executors (SA `spark`), History Server (SA `spark-history-server`) → lakehouse bucket | **EKS Pod Identity** (AWS SDK v2 default chain, S3A) for Delta/event logs/checkpoints; **Polaris-vended**, table-scoped STS credentials for Iceberg | Terraform `pod-identity-role` | IAM: `spark` rw on the bucket; `spark-history` read/delete on `spark-events/` only | — |
| **Argo Workflows** → Spark | `spark-submit` step (SA `argo-workflows`) → K8s API in `spark` | ServiceAccount token | K8s | `Role argo-workflows-spark-submit` (`sparkapplications` create/get/list/watch/delete, `pods`, `pods/log` get) | — |
| **Spark operator** → K8s | `spark-system/spark-operator` → watched namespaces | ServiceAccount token | K8s | Chart ClusterRole (pods/services/configmaps/PVCs/HTTPRoutes/…); drivers use the `spark` SA + workload ClusterRole (patched: `deletecollection`) | — |
| **ClickHouse operator** → K8s | `clickhouse-system/clickhouse-operator-controller-manager` → watched namespaces (`clickhouse`) | ServiceAccount token | K8s | Namespaced Role, Secrets included, in each watched namespace only (chart patch; upstream's choice is a cluster-wide ClusterRole). Its metrics (:8080, HTTPS) need a token with ClusterRole `clickhouse-operator-metrics-reader` | — |
| **ClickHouse** SQL | Applications, platform Jobs, people → `clickhouse.clickhouse.svc:8443` (HTTPS) / `:9440` (native), platform CA | **SQL user + password** (SHA-256 stored). Open-source ClickHouse can't validate Keycloak tokens; people get SSO through Grafana (§3.8) | ESO Secrets in `clickhouse` (`clickhouse-local-vault` → AWS SM `karchistrate-<env>/clickhouse`); the access Job sets the passwords | Roles as SQL in Git (`clickhouse/manifests/access/files/`), applied by the `clickhouse-access` Job as `platform_admin`; `default` only inside the pod; **NetworkPolicy** `clickhouse-clients` | — |
| **ClickHouse** → Kafka | ClickHouse servers (Kafka engine) → `internal` listener :9096 | **SASL/OAUTHBEARER**; librdkafka gets the token by client credentials from the public Keycloak URL, through kgateway | `clickhouse-kafka-config` (client secret + Strimzi CA, as a server configuration file) and `clickhouse-oidc-client` in `keycloak`, both from the same vault key via ESO | KafkaUser `clickhouse` ACLs (one identity, the sum of all grants) **and** one named collection per grant, with fixed topics (§4.13); `networkPolicyPeers`: the server pods | `clickhouse` (SERVICE_ACCOUNT) |
| **ClickHouse** internal | servers ↔ servers, servers → Keeper, operator → servers | shared secrets: interserver password (HTTPS), Keeper identity (TLS), cluster secret and operator user (**plaintext** 9001/9002, §7) | `clickhouse-cluster-secrets` via ESO | **NetworkPolicies** `clickhouse-servers`, `clickhouse-keepers`: the servers, the Keepers and the operator's pods in `clickhouse-system` only | — |
| **ClickHouse** backups | servers → S3 (`BACKUP`/`RESTORE`); CronJob `clickhouse-backup` → S3 (list, manifest, expiry) and ClickHouse :8443 | kind: **static key** of IAM user `clickhouse-backup` (§4.12). dev/prod: EKS Pod Identity, ServiceAccounts `clickhouse` and `clickhouse-backup` | `clickhouse-backup-config` (a file in the servers' `conf.d`), `clickhouse-backup-job`, `clickhouse-backup-user` via ESO | The bucket only. In SQL: user `platform_backup` (can back up, can't read tables) and a named collection (§4.13) | — |
| **ClickHouse** → data lake | servers → Polaris :8181 (Iceberg catalog), S3 | Polaris: **Keycloak token** (client `clickhouse`, client credentials from the public URL); then S3 credentials that Polaris vends for one table. `s3()`: kind a **static key** of IAM user `clickhouse-lake` (§4.12), dev/prod a role that the servers assume | `clickhouse-lake-config` (a file in the servers' `conf.d`), `clickhouse-lake-job` via ESO | Read-only everywhere: Polaris role `lakehouse-reader`, IAM on `delta/` only. In SQL: grants per Iceberg namespace, and a named collection (§4.13) | — |
| Desktop SQL clients → **ClickHouse** | DBeaver → `https://clickhouse.<domain>`; `clickhouse-client` → `clickhouse-native.<domain>:443` (TLS passthrough) | personal **SQL user + password**, not SSO. Who has one is in the installation's settings | `clickhouse-person-<name>`, generated by ESO | kgateway routes only `/` and `/ping`. `default` is refused. Every other SQL user can sign in this way, so passwords are generated (192 bits or more) | — |
| **Grafana → ClickHouse** | Grafana's data source → `clickhouse.clickhouse.svc:9440`, platform CA | SQL user `grafana` + password, **shared** by everyone in the organization | `clickhouse-user-grafana` → `monitoring/clickhouse-grafana-user` via ESO; the Job `clickhouse-grafana` stores it in Grafana | Role `clickhouse_reader`; Grafana's organization `ClickHouse` decides who may use it (§3.8); **NetworkPolicy** `clickhouse-clients` admits only Grafana's pods from `monitoring` | — |
| **Polaris** admin | config Job / break-glass → management API | **Internal** Polaris token (mixed auth): root principal client credentials, `Polaris-Realm: POLARIS` | `polaris-root-credentials` via ESO (`polaris-local-vault` → AWS SM `karchistrate-<env>/polaris`); token-broker RSA pair `polaris-token-broker` | `service_admin` (root) | — |
| **Polaris** REST (users/engines) | Anyone with a realm token → `polaris.<host>/api/{catalog,management}` | Keycloak JWT (as Spark above); unauthenticated → 401 | Caller's token | Principal must exist in Polaris + realm roles `polaris-lakehouse-{admin,writer,reader}`; **NetworkPolicy** :8181 from `spark`, `polaris`, `kgateway-system` | (caller's client) |
| **Polaris** → S3 (dev/prod) | Polaris (SA `polaris`) → STS → catalog role | **EKS Pod Identity** → `sts:AssumeRole` of `<prefix>-polaris-lakehouse-catalog` (trusts only the Polaris role) | Terraform | Catalog role rw on the lakehouse bucket; Polaris vends down-scoped session creds per table | — |
| **Polaris** → Postgres | server + bootstrap Job → CNPG `polaris-db` | SCRAM-SHA-256 | CNPG-generated `polaris-db-app` | DB owner `polaris`; **NetworkPolicy** `polaris-db` | — |
| **cert-manager** (platform PKI) | Products → `ClusterIssuer platform-internal-ca`; clients trust via `platform-ca-bundle` | X.509 issuance (root CA in `cert-manager`), trust-manager CA distribution | Secret `platform-internal-ca` (root key, never leaves `cert-manager`) | Namespace label `platform.karchistrate.dev/trust-bundle: "true"` selects bundle targets | — |
| **External Secrets** | ESO → secret backend | kind: K8s ServiceAccount token (`kubernetes` provider). dev/prod: **EKS Pod Identity** | — | kind: `Role` granting `get` on the `*-local-vault` Secret only. dev/prod: IAM on `karchistrate-<env>/*` | — |
| **kgateway** (edge) | Browser/CLI → `*.kind.karchistrate.test` / `*.<env>.example.com` | TLS server auth only (local dev CA on kind; CA-signed in dev/prod); TLS **passthrough** for Kafka | `platform-tls` Secret (kind) | None at the edge — auth is per app behind it | — |
| **Image pulls** | kubelet → GHCR / ECR | Node-level registry auth | kind: kubelet `config.json`; EKS: node IAM role (ECR read-only) | Registry permissions | — |
| **CI** | GitHub Actions → AWS / GHCR | **GitHub OIDC** → `AWS_TERRAFORM_ROLE_ARN`; `GITHUB_TOKEN` → GHCR | GitHub | IAM role trust policy; `packages: write` | — |
| **AWS controllers** (dev/prod) | ESO, EBS CSI, LB controller, cluster-autoscaler, external-dns, Argo Workflows | EKS Pod Identity | Terraform `modules/platform/main.tf` | Least-privilege IAM per ServiceAccount | — |
| **Programs of a tenant** | tenant's pods and agents → the shared services | One identity for each service ([§4.14](#414-programs-of-a-tenant--one-identity-for-each-service)) | Generated in the cluster, or a token of the pod. None is in Git | The tenant's document: rights in the product, and policies for what the tenant writes itself | the tenant's own, within `keycloak.clients` |
| **mock-oauth** (kind only) | Test tokens → any JWT consumer | Static RS256 keypair, JWKS served by kgateway | `mock-oauth/signing.key` + `mint-token.sh` | Whatever the consumer checks | — (no IdP) |

---

## 2. The big picture

```mermaid
flowchart LR
  subgraph Humans
    B[Browser / CLI]
  end
  subgraph Machines
    APP[Kafka app]
    AG[Agents / MCP / A2A]
    EXT[Webhook caller]
  end

  B -- TLS --> GW[kgateway<br/>platform-gateway]
  APP -- TLS passthrough SNI --> GW
  EXT -- TLS + bearer --> GW

  GW --> ACD[Argo CD<br/>native OIDC]
  GW --> AWF[Argo Workflows<br/>native OIDC]
  GW --> GRF[Grafana<br/>native OIDC]
  GW --> KOP[oauth2-proxy] --> KUI[kagent UI]
  KOP -- /api + JWT --> EW
  EW --> KCTL[kagent controller]
  GW --> AOP[oauth2-proxy] --> AUI[agentgateway UI :15000]
  GW --> KC[Keycloak<br/>realm platform]
  GW --> KB[Kafka oauth listener]
  GW --> EV[Argo Events webhook]

  AG -- JWT --> EW[agentgateway East/West :8080]

  ACD -. OIDC .-> KC
  AWF -. OIDC .-> KC
  GRF -. OIDC .-> KC
  KOP -. OIDC .-> KC
  AOP -. OIDC .-> KC
  KB -. JWKS .-> KC
  EW -. JWKS .-> KC
  APP -. client credentials .-> KC
  AG -. client credentials .-> KC
```

Principles:

1. **One IdP** (Keycloak `platform` realm). Bootstrap identity (realm, `argocd`
   client, groups/roles, kind test users) is in the realm import; **each product
   owns its client** as a `KeycloakOIDCClient` in its own ApplicationSet.
2. **TLS terminates at kgateway** (except Kafka = passthrough). Behind the edge,
   traffic is mostly plain HTTP/TCP; **there is no mesh**, so in-cluster
   reachability is controlled with **NetworkPolicies** where it matters.
   Exception: **OpenSearch** is TLS end-to-end inside the cluster (node HTTP +
   transport) with certificates from the platform CA (**cert-manager**
   product), and accepts **mTLS client certificates** as an identity.
3. **Humans** authenticate either natively in the app (Argo CD, Argo Workflows,
   OpenSearch Dashboards, Grafana) or via an **oauth2-proxy** in front of apps
   that can't (kagent, agentgateway UI, Spark History Server).
4. **Machines** use **client credentials** tokens validated **locally via JWKS**
   (Kafka, agentgateway), or platform identities (K8s ServiceAccounts, EKS Pod
   Identity) — never static cloud keys.
5. **Break-glass** paths exist for anything that depends on Keycloak (Argo CD
   local admin, Argo Workflows `client` mode, Grafana local admin, Keycloak
   bootstrap admin).

---

## 3. Human SSO patterns

### 3.1 Native OIDC with a group mapper — Argo CD

Argo CD speaks OIDC itself. Its client is the only one in the realm import
because Argo CD manages Keycloak (bootstrap, chicken-and-egg).

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant GW as kgateway (TLS)
  participant A as argocd-server
  participant K as Keycloak (platform)
  U->>GW: https://cd.argo.kind.karchistrate.test
  GW->>A: HTTP
  A-->>U: 302 to Keycloak authorize (client argocd)
  U->>K: login (username/password)
  K-->>U: 302 back with code
  U->>A: /auth/callback?code=...
  A->>K: exchange code + client secret (in-cluster via CoreDNS rewrite)
  K-->>A: ID token with groups claim (group-membership mapper)
  A->>A: policy.csv - argocd-admins admin, argocd-viewers readonly, else nothing
  A-->>U: session
```

| | Setting | File |
| --- | --- | --- |
| AuthN | `oidc.config` issuer/clientID/`requestedIDTokenClaims.groups` | [kind/bootstrap/values.yaml](environments/kind/bootstrap/values.yaml) |
| AuthZ | `policy.default: ""`, `g, argocd-admins, role:admin`, `g, argocd-viewers, role:readonly`, `scopes: [groups]` | same |
| Client | `argocd` + `groups` mapper (group names, `full.path: false`) | [kind/keycloak/manifests/realm-import.yaml](environments/kind/keycloak/manifests/realm-import.yaml) |
| Break-glass | `admin.enabled: true` → `argocd-initial-admin-secret` | bootstrap values |

### 3.2 Native OIDC with realm roles — Argo Workflows

Product-owned client → no mapper possible → requests **`microprofile-jwt`**, whose
`groups` claim lists **realm roles**. argo-server maps the claim to a Kubernetes
ServiceAccount whose RBAC is then used for API calls.

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant GW as kgateway
  participant S as argo-server
  participant K as Keycloak
  participant API as Kubernetes API
  U->>GW: https://workflows.argo.kind.karchistrate.test/argo-workflows
  GW->>S: strip prefix, HTTP
  S-->>U: 302 authorize (client argo-workflows, scopes incl. microprofile-jwt)
  U->>K: login
  K-->>U: code
  U->>S: /oauth2/callback
  S->>K: code + client secret
  K-->>S: ID token, groups = realm roles
  S->>S: rbac-rule - admin role: sso-admin SA, viewer role: sso-readonly SA, else denied
  U->>S: list/submit workflows
  S->>API: act as the chosen ServiceAccount
```

| | Setting | File |
| --- | --- | --- |
| AuthN | `authModes: [client, sso]`, `sso.scopes` incl. `microprofile-jwt`, `customGroupClaimName: groups` | [kind/argo-workflows/argo-workflows-values.yaml](environments/kind/argo-workflows/argo-workflows-values.yaml) |
| AuthZ | `argo-workflows-sso-admin` (`'argo-workflows-admin' in groups`, precedence 1) / `argo-workflows-sso-readonly` (`'argo-workflows-viewer' in groups`, precedence 0); no match → denied. + RoleBindings | [kind/argo-workflows/manifests/sso.yaml](environments/kind/argo-workflows/manifests/sso.yaml) |
| Client | `argo-workflows` (STANDARD) | [kind/argo-workflows/manifests/keycloak-client.yaml](environments/kind/argo-workflows/manifests/keycloak-client.yaml) |
| Realm | role `argo-workflows-admin`, group `argo-workflows-admins`; the client's roles, and those of tenants for their gates | realm-import.yaml, [clients.yaml](products/keycloak/realm-reconciler/clients.yaml) |
| Approvers of the tenants' gates | `argo-workflows-sso-approver` (`'approval-gate-approver' in groups`, precedence 3) → read and update workflows in the gates only, by a Role `gate-approver` in each ([ADR 0011](../docs/adr/0011-approval-gates-for-application-workflows.md)). No client's service account can have this role: `check-tenants.py` | [kind/argo-workflows/manifests/sso.yaml](environments/kind/argo-workflows/manifests/sso.yaml), [platform-tenant](charts/platform-tenant/templates/base.yaml) |
| What may run and who may decide in a tenant's gate | Three `ValidatingAdmissionPolicy` per gate, `tenant-<tenant>-<namespace>-…`: `submit` (one template, its parameters, no status, no labels, and no answer is a rejection), `decide` (only the controller and the approver account may update) and `results` (a step reports only its own result). RBAC alone isn't enough: whoever may create a Workflow could create it already approved | [_policies-gate.tpl](charts/platform-tenant/templates/_policies-gate.tpl) |
| Approvers of example 08's gate (kind, until E.9) | Its own realm role, matched by `argo-workflows-sso-ex-08-approver` (precedence 2) → read and update workflows in the gate's own namespace only. The role: `ex-08-approval-gate-approver` ([ADR 0011](../docs/adr/0011-approval-gates-for-application-workflows.md)) | [kind/argo-workflows/manifests/approval-gates.yaml](environments/kind/argo-workflows/manifests/approval-gates.yaml) |
| What may run and who may resume in example 08's gate (kind) | `ValidatingAdmissionPolicy` `<gate>-submit` (one template, its parameters, no status, no labels) and `<gate>-decide` (only the controller and the approver account may update). RBAC alone isn't enough: whoever may create a Workflow could create it already approved | same file |
| Break-glass | `client` mode: paste a K8s bearer token. In a gate it opens nothing more: the policies apply to every caller | values |

The approver's name is argo-server's: on a resume it writes username, user id and action
from the verified login into the workflow's labels. A session lasts 10 hours with the
roles it started with, so taking a role away doesn't end an open one.

### 3.3 oauth2-proxy in front of the app — kagent and agentgateway UI

For apps without (usable) OIDC, an **oauth2-proxy** does the login and only
forwards authenticated requests. Same flow, different authorization:

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant GW as kgateway
  participant P as oauth2-proxy
  participant K as Keycloak
  participant APP as Upstream (kagent UI / agentgateway :15000)
  U->>GW: https://kagent.kind.karchistrate.test or https://agentgateway.kind.karchistrate.test
  GW->>P: allowed paths only (agentgateway)
  P-->>U: no cookie, 302 to Keycloak authorize
  U->>K: login
  K-->>U: code
  U->>P: /oauth2/callback
  P->>K: code + client secret (+ PKCE verifier for agentgateway)
  K-->>P: tokens
  P->>P: authorize - kagent requires role kagent-user, agentgateway requires agentgateway-ui-viewer
  P-->>U: encrypted session cookie
  U->>P: request with cookie
  P->>APP: proxied request (kagent /api goes via agentgateway, see 3.4)
```

| | **kagent** | **agentgateway UI** |
| --- | --- | --- |
| Proxy | kagent chart's bundled oauth2-proxy subchart, `kagent-system` | raw Deployment `agentgateway-ui-oauth2-proxy`, `agentgateway` ns |
| Client | `kagent` (STANDARD) | `agentgateway-ui` (STANDARD) — separate from the M2M `agentgateway` client |
| Scopes | `openid profile email microprofile-jwt` | `openid profile email microprofile-jwt` |
| Who may log in | realm role **`kagent-user`** (group `kagent-users`) via `allowed-group` | realm role **`agentgateway-ui-viewer`** (group `agentgateway-ui-users`) via `OAUTH2_PROXY_ALLOWED_GROUPS` |
| Upstream trust | UI: **NetworkPolicy** (only oauth2-proxy). Controller API: via agentgateway (§3.4) | upstream has no auth; protected by edge **path allow-list** + **NetworkPolicy** (only oauth2-proxy may reach :15000) |
| Token freshness | `cookie-refresh: 4m` (agentgateway rejects expired JWTs) | not needed (upstream doesn't validate) |
| Secrets | `kagent-oauth2-proxy` via ESO from `kagent-local-vault` (seeded by `deploy-kagent.sh`) | kind: inline `ui-secrets.yaml`; dev/prod: ESO |
| Files | [kind/kagent/values.yaml](environments/kind/kagent/values.yaml), [kind/kagent/manifests](environments/kind/kagent/manifests) | [kind/agentgateway/manifests/ui.yaml](environments/kind/agentgateway/manifests/ui.yaml), [ui-secrets.yaml](environments/kind/agentgateway/manifests/ui-secrets.yaml) |

### 3.4 kagent controller API behind agentgateway

kagent's controller only offers `trusted-proxy` mode: it **decodes the forwarded
JWT without checking its signature or expiry**. So the browser's API calls are
routed through agentgateway, which does verify them, and NetworkPolicies stop
anything else from reaching the controller around it.

```mermaid
sequenceDiagram
  autonumber
  participant B as Browser (session cookie)
  participant P as kagent oauth2-proxy
  participant G as agentgateway East/West :8080
  participant K as Keycloak JWKS
  participant C as kagent controller :8083
  B->>P: /api/... with cookie
  P->>P: refresh tokens if older than 4m
  P->>G: /api/... + X-Forwarded-Access-Token: access token (aud agentgateway)
  G->>K: JWKS (cached)
  G->>G: Strict JWT - signature, iss, exp, aud
  G->>G: route policy - 'kagent-user' in jwt.groups
  G->>G: strip X-Agent-Name and X-User-Id
  G->>C: forward, access token in Authorization
  C->>C: trusted-proxy - identity = token sub
```

| | Setting | File |
| --- | --- | --- |
| Routing | oauth2-proxy `UPSTREAM_URL`: `/` → UI, `/api/` → agentgateway, `/api/agentharnesses/` → UI (skip-auth path, no token) | [kind/kagent/values.yaml](environments/kind/kagent/values.yaml) |
| Route + authz | `HTTPRoute kagent-controller-api` on Gateway `agentgateway`; `AgentgatewayPolicy kagent-controller-api` (CEL) | [kind/kagent/manifests/controller-gateway.yaml](environments/kind/kagent/manifests/controller-gateway.yaml) |
| AuthN | The same policy: Strict, `aud=agentgateway`, and the token from `X-Forwarded-Access-Token`. It replaces the Gateway-level `keycloak-jwt`, which reads `Authorization` | same |
| Machine callers (kind) | One route per caller and Agent, `POST /agents/<ns>/<agent>` (kagent's A2A endpoint): CEL on the client (`jwt.azp`), no `kagent-user`, a rate limit. Same header stripping and token passthrough. The Gateway-level policy checks the token, so the caller's client needs the audience `agentgateway`. First one: `ex-07-ambient-agent-waker` | [kind/kagent/manifests/agent-callers.yaml](environments/kind/kagent/manifests/agent-callers.yaml) |
| Containment | `kagent-ui-ingress`, `kagent-controller-ingress` NetworkPolicies | [kind/kagent/manifests/networking.yaml](environments/kind/kagent/manifests/networking.yaml) |

**Two tokens come from one sign-in.** oauth2-proxy 7.15 always puts the ID token into `Authorization`
(`pass-authorization-header`), and the access token into `X-Forwarded-Access-Token` (`pass-access-token`).
No setting puts the access token into `Authorization`: `set-authorization-header` is only about the
answer to the browser. The API needs the access token, because Keycloak doesn't exchange ID tokens (§4.5).
The UI's own paths (`/a2a/`, `/mcp`) still get the ID token, which no gateway or service takes. A session
lasts while its tokens expire: the proxy renews both after 4 minutes, and `token-test.sh session` tests it.

> **Remaining trust boundary:** the UI's server-side calls still reach the
> controller directly with an unverified **user** token (NetworkPolicy limits who
> can). Agents also connect directly, but their actor JWTs **are** verified by
> the controller's runtime authenticator. Switch user tokens to controller-side
> validation when kagent ships it — see
> [platforms/kagent/README.md](../platforms/kagent/README.md).
>
> **The controller forwards the user's token onward.** On every user request it
> sets `Authorization: Bearer <user token>` and `X-User-Id` on the A2A call to
> the agent runtime (trusted-proxy `UpstreamAuth` → `ForwardCredential`). They
> travel as metadata through Substrate's router, which authenticates only the
> controller. The runtime uses that token only for `tokenPassthrough` servers
> (§4.5). kagent 1.0.0 authorizes users with `NoopAuthorizer`: every
> `kagent-user` can list and start every Agent; only Sessions are per user.

---

### 3.5 Native OIDC with realm roles — OpenSearch Dashboards

Dashboards speaks OIDC itself (security plugin), with a **product-owned**
`opensearch-dashboards` client (no mapper possible), so — like Argo Workflows —
it requests **`microprofile-jwt`** and the backend reads realm roles from the
`groups` claim (`roles_key: groups`). The Dashboards server then calls OpenSearch
**with the user's token**, so OpenSearch itself authorizes every request.

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant GW as kgateway (TLS)
  participant D as Dashboards :5601
  participant K as Keycloak (platform)
  participant O as OpenSearch :9200 (TLS)
  U->>GW: https://opensearch.kind.karchistrate.test
  GW->>D: HTTP (NetworkPolicy: kgateway-system only)
  D-->>U: 302 authorize (client opensearch-dashboards, scope microprofile-jwt)
  U->>K: login
  K-->>U: code
  U->>D: /auth/openid/login?code=...
  D->>K: code + client secret (in-cluster via CoreDNS rewrite)
  K-->>D: tokens (groups = realm roles)
  U->>D: search / visualise
  D->>O: request + Authorization Bearer (user token); verifies node cert with platform CA
  O->>O: openid_keycloak domain - JWKS (in-cluster) + required_issuer; groups -> backend roles -> roles_mapping
```

| | Setting | File |
| --- | --- | --- |
| AuthN (Dashboards) | `opensearch_security.auth.type: openid`, `openid.connect_url`/`client_id`/`scope`, cookie password; `opensearch.ssl.verificationMode: full` + platform CA | [kind/opensearch/cluster-values.yaml](environments/kind/opensearch/cluster-values.yaml) |
| AuthN (backend) | `openid_keycloak_auth_domain` (`jwks_uri` in-cluster, `required_issuer`, `required_audience: opensearch,opensearch-dashboards`, `roles_key: groups`) | [kind/opensearch/manifests/security/securityconfig.yaml](environments/kind/opensearch/manifests/security/securityconfig.yaml) |
| AuthZ | `roles_mapping.yml`: `opensearch-admin` → `all_access` + `security_manager`; `opensearch-user` → `readall`; all → `kibana_user` | same |
| Client | `opensearch-dashboards` (STANDARD); secret from ESO, same vault key as Dashboards | [kind/opensearch/manifests/keycloak-client.yaml](environments/kind/opensearch/manifests/keycloak-client.yaml) |
| Realm | roles `opensearch-admin`/`-user`/`-rag-reader`/`-rag-writer`, groups `opensearch-admins`/`-users`; the client's roles | realm-import.yaml, [clients.yaml](products/keycloak/realm-reconciler/clients.yaml) |
| Break-glass | internal `admin` (basic) — password in the ESO-fed `opensearch-admin-credentials` | [external-secrets.yaml](environments/kind/opensearch/manifests/external-secrets.yaml) |

---

### 3.6 oauth2-proxy in front of the app — Spark History Server

Same shape as §3.3: the Spark History Server has no OIDC, so
`spark-history-oauth2-proxy` (client `spark-history`, PKCE, scope
`microprofile-jwt`) admits only users whose `groups` contain
`spark-history-viewer` (groups `spark-users`, `lakehouse-admins`), and a
NetworkPolicy makes the proxy the only way to :18080. The History Server shows
**every** platform application (event logs on the lakehouse volume / S3);
running drivers' own UIs are deliberately not published (one route per ephemeral
driver would bypass SSO — use `kubectl port-forward` for live debugging).
Verified on kind with a scripted Keycloak login (seeded `platform-admin` →
`lakehouse-admins`). Files:
[kind/spark/manifests/history-server.yaml](environments/kind/spark/manifests/history-server.yaml),
[networking.yaml](environments/kind/spark/manifests/networking.yaml).

### 3.7 Gateway-enforced JWT for a protocol without auth — Spark Connect

Spark Connect (gRPC) has no authentication of its own, so **kgateway is the
enforcement point** and the NetworkPolicy makes it the only way in:

```mermaid
sequenceDiagram
  autonumber
  participant U as User CLI / notebook
  participant KC as Keycloak (iam host)
  participant GW as kgateway (TLS, JWT filter + RBAC)
  participant SC as Spark Connect :15002
  U->>KC: device authorization (client spark-connect, scope microprofile-jwt)
  KC-->>U: access token (groups: spark-connect-user ...)
  U->>GW: gRPC + authorization: Bearer token
  GW->>GW: verify signature (in-cluster JWKS) + iss + aud spark-connect
  GW->>GW: CEL: 'spark-connect-user' in payload.groups
  GW->>SC: h2c (NetworkPolicy: only kgateway-system)
  SC-->>U: results (catalog/Kafka access as the `spark` identity)
```

- `GatewayExtension keycloak-jwt` (JWT provider, Strict) + `TrafficPolicy
  spark-connect` (`jwtAuth` + `rbac`) attached to an **HTTPRoute** on
  `/spark.connect.SparkConnectService/` — kgateway TrafficPolicies cannot target
  `GRPCRoute` (verified), and gRPC is plain HTTP/2 to an `h2c` backend.
- `ReferenceGrant` in `keycloak` lets the GatewayExtension use the in-cluster
  `keycloak-service` for JWKS.
- The public `spark-connect` client uses the **device flow**
  (`scripts/spark/spark-connect-token.sh`); the operator ignores `DEVICE` in
  `loginFlows`, so `keycloak-realm-reconciler` enables the grant (§5.1).
- Verified on kind: no token → gRPC `UNAUTHENTICATED` (16), token without the
  role → `PERMISSION_DENIED` (7), with the role → reaches Spark Connect. A token with the role
  and another audience → 403 (`token-test.sh`).

**The same pattern for an application's own endpoint**: karchistrate-workloads
`examples/05-edge-exposure` (kind) puts an MCP server behind kgateway. It adds:

- **An audience.** The `GatewayExtension` sets `audiences`, and a mapper on the
  example's own client puts that audience into its access tokens. A token that
  the same user got for another application is refused (403).
- **The user, without the token.** `claimsToHeaders` passes `sub` and
  `preferred_username` on, and kgateway drops the token (`forwardToken: false`).
- **Policies before routes** (sync waves): a route without its `TrafficPolicy`
  is open.

kgateway admits a user to a route; it can't tell one MCP tool from another. For
rules per tool, put agentgateway behind it (§3.10).

### 3.8 Native OIDC with realm roles — Grafana

Grafana speaks OIDC itself (`auth.generic_oauth`), so — like Argo Workflows
(§3.2) and OpenSearch Dashboards (§3.5) — it needs no oauth2-proxy. Its
product-owned `grafana` client cannot declare a group mapper, so Grafana
requests **`microprofile-jwt`** and maps the realm roles in `groups` to its own
roles with a JMESPath `role_attribute_path`. Roles are re-synced on every login;
a user without a `grafana-*` role is refused (`role_attribute_strict`).

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant GW as kgateway (TLS)
  participant G as Grafana :3000
  participant K as Keycloak (platform)
  participant DB as grafana-db (CNPG, TLS)
  U->>GW: https://grafana.kind.karchistrate.test
  GW->>G: HTTP (NetworkPolicy: kgateway-system only)
  G-->>U: 302 authorize (client grafana, PKCE S256, scope microprofile-jwt) — auto_login
  U->>K: login
  K-->>U: code
  U->>G: /login/generic_oauth?code=...
  G->>K: code + client secret + PKCE verifier (in-cluster via CoreDNS rewrite)
  K-->>G: ID/access/refresh tokens, groups = realm roles
  G->>G: role_attribute_path - grafana-admin: GrafanaAdmin, grafana-editor: Editor, grafana-viewer: Viewer, else denied
  G->>G: org_mapping - grafana-*: Main Org., clickhouse-*: organization ClickHouse, a tenant's role: organization tenant-x
  G->>DB: upsert user + org role, session (verify-full)
  U->>G: /logout
  G-->>U: 302 Keycloak end-session (id_token_hint) - single sign-out
```

| | Setting | File |
| --- | --- | --- |
| AuthN | `auth.generic_oauth` (`auto_login`, `use_pkce`, `use_refresh_token`, scopes incl. `microprofile-jwt`), `signout_redirect_url` | [kind/monitoring/stack-values.yaml](environments/kind/monitoring/stack-values.yaml) |
| AuthZ | `role_attribute_path` on `groups`, `role_attribute_strict: true`, `allow_assign_grafana_admin: true` | same |
| Organization | `org_attribute_path: groups`, `org_mapping`: the `grafana-*` roles → Main Org., `clickhouse-admin`/`clickhouse-user` → organization `ClickHouse`, the roles in a tenant's `grafana.roles` → organization `tenant-<tenant>` | same; the root Application adds the tenants ([_tenants.tpl](environments/templates/_tenants.tpl)) |
| Client | `grafana` (STANDARD); secret from ESO, same vault key as Grafana | [kind/monitoring/manifests/keycloak-client.yaml](environments/kind/monitoring/manifests/keycloak-client.yaml) |
| Realm | roles `grafana-admin`/`-editor`/`-viewer`, groups `grafana-admins`/`-editors`/`-viewers`; the client's roles, and those of tenants for their dashboards | realm-import.yaml, [clients.yaml](products/keycloak/realm-reconciler/clients.yaml) |
| Break-glass | local `admin` (`grafana-admin-credentials`), `/login?disableAutoLogin=true` | [kind/monitoring/manifests/external-secrets.yaml](environments/kind/monitoring/manifests/external-secrets.yaml) |

Verified against Keycloak 26.7.3 + Grafana 13.3.1 (scripted browser login):
`grafana-admins` → Admin + server admin, `grafana-editors` → Editor,
`grafana-viewers` → Viewer, other/no roles → refused; a group change applies at
the next login. Prometheus and Alertmanager UIs are not published (no SSO of
their own) — see [platforms/monitoring](../platforms/monitoring/README.md).

**A data source for some people only: its own organization.** In Grafana OSS every
member of an organization can query all of its data sources, whatever their role.
ClickHouse data must not be open to every Grafana viewer, so its data source is in
an organization of its own, `ClickHouse`:

| Realm roles of the user | Main Org. | Organization `ClickHouse` |
| --- | --- | --- |
| `grafana-viewer` | Viewer | not a member, query refused |
| `clickhouse-user` | not a member | Editor (a Viewer can't use Explore) |
| both | Viewer | Editor |
| `platform-admin` (every admin group) | Admin | Admin |
| a role of a tenant's `grafana.roles` | not a member | not a member; Editor in `tenant-<tenant>` |
| none | login refused | login refused |

- As soon as one role matches `org_mapping`, the user gets **only** the mapped
  organizations. So the `grafana-*` roles are listed there too.
- Grafana resolves the organizations' names about once a minute. While **one** of
  them doesn't exist, Grafana ignores the whole mapping: `grafana-*` keep working,
  and nobody gets in with only `clickhouse-*` or a tenant's role. So the chart
  `products/monitoring/grafana-orgs` creates every organization before Grafana gets
  a mapping that names it. Only on a new cluster it is right after, for about half
  a minute.
- **One role is enough** for a tenant's people: it is in the token, and by
  `org_mapping` it gives the sign-in and the tenant's organization
  ([ADR 0017](../docs/adr/0017-data-grants-for-tenants.md)).
- **Losing a role** counts from the next sign-in. Grafana also keeps a right in its
  cache for some seconds.
- A Grafana **server** admin can join any organization, so `grafana-admin` includes
  access to ClickHouse.
- To ClickHouse everyone is the SQL user `grafana`, and in a tenant's organization
  `tenant_<tenant>_grafana`: read-only, with one shared quota for each.
  `query_log` doesn't show who asked.

### 3.9 oauth2-proxy in front of the app — Jaeger

Same shape as §3.6: the Jaeger UI has no authentication at all, so
`jaeger-oauth2-proxy` (client `jaeger`, PKCE, scope `microprofile-jwt`) admits
only users whose `groups` contain `jaeger-viewer` (group `jaeger-users`; kind:
`platform-admin` is a member), and NetworkPolicy makes the proxy the only way to
jaeger-query :16686. The proxy is its own Deployment, not the chart's
`oAuthSidecar`, so the Jaeger pods never face browsers.

**Entitlement model — one coarse role, by design.** Jaeger has no users, roles,
tenants-per-user or per-trace permissions: whoever reaches the UI can read
**every** trace from every service. Traces carry operational detail (URLs,
agent and tool names, `user.id`, error messages), so access is a dedicated,
opt-in role (`jaeger-viewer`) rather than "any signed-in user" or an existing
product role. GenAI **content** (prompts, completions, tool arguments/results)
is kept out of traces altogether (kagent `captureContent: false` + collector
scrub, [platforms/jaeger](../platforms/jaeger/README.md#6-access-control-and-entitlements)),
which is what makes a viewer role broader than "admins only" acceptable. If
per-team trace isolation is ever required, use Jaeger multi-tenancy (tenant
header set by the collector per producer namespace, one query per tenant) —
not more realm roles. Files:
[kind/jaeger/manifests/oauth2-proxy.yaml](environments/kind/jaeger/manifests/oauth2-proxy.yaml),
[keycloak-client.yaml](environments/kind/jaeger/manifests/keycloak-client.yaml),
[networking.yaml](environments/kind/jaeger/manifests/networking.yaml).

### 3.10 oauth2-proxy + agentgateway in front of an app with no auth — Agent Registry

The Agent Registry OSS server has **no authentication and no authorization**
(upstream leaves an `AuthnProvider`/authorizer hook for integrators), and its
REST API can publish, edit, delete and deploy catalog entries. So the platform
splits enforcement across two gateways and makes NetworkPolicy the guarantee
that nothing goes around them:

- **UI**: `agentregistry-oauth2-proxy` (client `agentregistry`, PKCE, scope
  `microprofile-jwt`) admits `agentregistry-user`. It serves UI pages from the
  server and sends **`/v0` to agentgateway** with the session's access token
  (`pass-access-token`, cookie refreshed before Keycloak's 5-minute
  expiry) and the edge `Host` — the §3.4 shape, but here because the app
  checks nothing at all.
- **API**: agentgateway authenticates (Strict, `aud=agentgateway`; for the edge the
  route policy `agentregistry-api-token`, which reads the proxy's header),
  and the route policy `agentregistry-api` authorizes **per HTTP method**:
  reads for `agentregistry-user`, everything else for
  `agentregistry-publisher` (group `agentregistry-admins`). The same policy
  covers the in-cluster route `/agentregistry/v0` for CI/automation.
- **CLI**: `arctl` sends `ARCTL_API_TOKEN` as a bearer. People get it from the
  public client `agentregistry-cli` with the device flow
  (`scripts/agentregistry/agentregistry-token.sh`). oauth2-proxy accepts it
  (`skip-jwt-bearer-tokens`, `oidc-audience-claim: azp`,
  `oidc-extra-audience: agentregistry-cli` — Keycloak puts the client in `azp`;
  `aud` names agentgateway) and forwards it; agentgateway verifies it again.
- **MCP**: the registry MCP server is read-only and reached only through
  agentgateway, per [IDENTITIES.md §7.5](IDENTITIES.md#75-recipe-expose-an-mcp-server-with-tool-level-access):
  `/mcp/agentregistry` for Keycloak principals (`agentregistry-user`) and
  `/mcp/actors/agentregistry` for kagent agents (Substrate actor JWT, audience
  `agentregistry`, atespace `kagent` or a listed agent namespace). A backend `mcp.authorization` allow-list
  pins today's read-only tools so an upstream write tool is never exposed
  silently.

Verified on a throwaway cluster with real Keycloak tokens: no token → 401;
`limited-user` → 403 (API and MCP); `agentregistry-user` → `GET` 200 but
`POST`/`DELETE` 403; `agentregistry-publisher` → `POST /v0/apply` 200 and
`DELETE` 204; MCP `tools/list` returns exactly the 18 allowed tools; direct
connections to the server's :12121/:31313 from another namespace time out.
Files:
[kind/agentregistry/manifests/oauth2-proxy.yaml](environments/kind/agentregistry/manifests/oauth2-proxy.yaml),
[agentgateway.yaml](environments/kind/agentregistry/manifests/agentgateway.yaml),
[keycloak-client.yaml](environments/kind/agentregistry/manifests/keycloak-client.yaml),
[networking.yaml](environments/kind/agentregistry/manifests/networking.yaml);
design in [platforms/agentregistry](../platforms/agentregistry/README.md).

**The same split for one kagent Agent**: karchistrate-workloads
`examples/05-edge-exposure` publishes an Agent's A2A endpoint. kgateway checks
audience and role and forwards the token (`forwardToken: true`). agentgateway
checks both again, because pods reach it without the edge, limits the rate and
passes the verified token to kagent's controller, which verifies nothing itself.
The platform owns that last route and the two ReferenceGrants
([kind/kagent/manifests/edge-agents.yaml](environments/kind/kagent/manifests/edge-agents.yaml)).

**The same check for a tenant's program:** `route.callers: jwt` in the chart [`platform-app`](charts/golden-path/README.md). The platform's
`ReferenceGrant tenant-<tenant>-jwks` in `keycloak` lets the gateway get Keycloak's keys for the tenant's `GatewayExtension`s. Without it every request
is answered with 500, and none reaches the program.

## 4. Machine-to-machine (M2M) patterns

### 4.1 Kafka — client credentials + SASL/OAUTHBEARER

The app is a Keycloak **client** (`kafka-app`), not a user. It fetches a token
with client credentials and presents it on the Kafka SASL handshake. The broker
validates locally (JWKS + `iss`); the token's **`azp`** (client_id) becomes the
Kafka principal, and a `KafkaUser` of the same name holds its ACLs.

```mermaid
sequenceDiagram
  autonumber
  participant C as Kafka client app
  participant K as Keycloak
  participant GW as kgateway (TLS passthrough, SNI)
  participant B as Broker oauth listener :9095
  C->>K: POST token - grant_type=client_credentials, client kafka-app
  K-->>C: access token (iss=https://iam.kind.karchistrate.test/realms/platform, azp=kafka-app)
  C->>GW: TLS ClientHello SNI kafka-oauth.kind.karchistrate.test
  GW->>B: raw TLS stream (not terminated)
  C->>B: SASL OAUTHBEARER token
  B->>K: GET JWKS (cached, in-cluster keycloak-service:8080)
  B->>B: verify RS256 + iss, principal = User:kafka-app (azp)
  B->>B: simple ACLs from KafkaUser kafka-app
  B-->>C: authenticated session, re-auth required at token expiry
```

| | Setting | File |
| --- | --- | --- |
| Listener | `oauth` :9095, `tls: true`, `authentication.type: custom`, `sasl.enabled.mechanisms: OAUTHBEARER`, `oauth.username.claim="azp"`, `oauth.check.audience="false"`, re-auth 1h | [kind/kafka/manifests/cluster/kafka-cluster.yaml](environments/kind/kafka/manifests/cluster/kafka-cluster.yaml) |
| AuthZ | `authorization.type: simple`; `KafkaUser kafka-app` ACL-only (no `authentication` block → no Strimzi credential) — Read/Write/Describe `app-events`, Read/Describe group prefix `app-` | [kafka-user.yaml](environments/kind/kafka/manifests/cluster/kafka-user.yaml) |
| Client | `kafka-app` (SERVICE_ACCOUNT, DIRECT_GRANT) | [kind/kafka/manifests/keycloak-client.yaml](environments/kind/kafka/manifests/keycloak-client.yaml) |
| Edge | `TLSRoute` per bootstrap/broker SNI, passthrough; listener `networkPolicyPeers` admit only `kgateway-system` | [kafka-kgateway.yaml](environments/kind/kafka/manifests/cluster/kafka-kgateway.yaml) |
| Internal listeners | `internal` :9096 (`type: internal`, TLS) for in-cluster clients: OAUTHBEARER + **OAuth-over-PLAIN** (`JaasServerOauthOverPlainValidatorCallbackHandler`) for PLAIN-only clients such as Data Prepper; `networkPolicyPeers` list each client's pods, and namespaces with the label `access.platform.karchistrate.dev/kafka`. The old unauthenticated `plain` :9092 / `tls` :9093 stay removed; brokers, controllers and Strimzi operators use Strimzi's mTLS listeners :9090/:9091 | kafka-cluster.yaml |
| Smoke test | Client credentials → produce/consume 3 messages through kgateway (`GATEWAY_IP=` for a remote kind host) | [kind/kafka/oauth-smoke-test.sh](environments/kind/kafka/oauth-smoke-test.sh) |

### 4.2 agentgateway East/West — JWT on every request

The East/West gateway is its own zero-trust boundary: every request must carry a
valid Keycloak JWT, whether propagated from a user session or minted by a
machine with client credentials.

```mermaid
sequenceDiagram
  autonumber
  participant A as Agent / MCP client / A2A peer
  participant K as Keycloak
  participant G as agentgateway proxy :8080
  participant U as Upstream (agent, MCP server, LLM)
  A->>K: client_credentials (or propagated user token)
  K-->>A: JWT (iss=https://iam.kind.karchistrate.test/realms/platform, aud=agentgateway)
  A->>G: request + Authorization Bearer JWT
  G->>K: GET JWKS (cached 5m, in-cluster HTTP)
  G->>G: AgentgatewayPolicy jwtAuthentication mode Strict - verify sig + iss + aud
  G->>G: optional CEL authorization on claims (prepared, commented)
  G->>U: forward
```

| | Setting | File |
| --- | --- | --- |
| AuthN | `AgentgatewayPolicy keycloak-jwt` → Gateway `agentgateway`; `mode: Strict`; `mcp.provider: Keycloak` (MCP OAuth discovery); `audiences: [agentgateway]`. A route's own policy replaces it, so it needs the audience too | [kind/agentgateway/manifests/keycloak-jwt-policy.yaml](environments/kind/agentgateway/manifests/keycloak-jwt-policy.yaml) |
| AuthZ | Any token for this gateway by default; per-route `AgentgatewayPolicy` CEL rules add role checks (e.g. `kagent-controller-api` requires `kagent-user`) or admit one client (`agent-caller-*`: `jwt.azp`) | same, [kagent controller-gateway.yaml](environments/kind/kagent/manifests/controller-gateway.yaml) |
| Own identity | `agentgateway` client (SERVICE_ACCOUNT, DIRECT_GRANT) for the token exchange (§4.5) | [keycloak-client.yaml](environments/kind/agentgateway/manifests/keycloak-client.yaml) |
| Admin plane | `:15000` bound on pod IP for the UI; **NetworkPolicy** `agentgateway-ui-admin` allows only oauth2-proxy | [ui.yaml](environments/kind/agentgateway/manifests/ui.yaml), [gateway.yaml](environments/kind/agentgateway/manifests/gateway.yaml) |

### 4.4 OpenSearch REST — one resource server, five identities

OpenSearch is a resource server with an **ordered authentication chain**; the
first domain that authenticates the request wins. Workloads never share a
password: they use a Keycloak token, their Kubernetes ServiceAccount token, a
Substrate Actor JWT (kagent agents), or a client certificate. The REST API is **in-cluster only** (no edge route).

```mermaid
flowchart LR
  KU[Dashboards / MCP via agentgateway, which exchanges the token] -- Keycloak JWT aud=opensearch --> OS
  AG[kagent agent actor / MCP via agentgateway] -- Substrate Actor JWT aud=opensearch --> OS
  POD[In-cluster pod] -- projected SA token aud=opensearch --> OS
  JOB[config Job / Data Prepper] -- mTLS client cert --> OS
  ADM[Break-glass admin / Dashboards server] -- basic --> OS
  OS[OpenSearch :9200 TLS<br/>authc chain] --> RM[roles_mapping.yml<br/>backend roles / users / CN]
  OS -. JWKS http .-> KC[Keycloak in-cluster]
  OS -. JWKS https + kube CA .-> KAPI[Kubernetes API SA issuer]
  OS -. JWKS http via agentgateway, TLS + substrate-ca-bundle .-> IDP[ate-idp-server]
```

| Order | Domain | Identity → username / backend roles | Use |
| --- | --- | --- | --- |
| 0 | `basic_internal_auth_domain` | `admin`, `kibanaserver` only | break-glass, operator API, Dashboards server |
| 1 | `clientcert_auth_domain` | cert CN (e.g. `opensearch-config`) | platform config Job, ingestion (Data Prepper, phase 2) |
| 2 | `openid_keycloak_auth_domain` | `preferred_username`; roles from `groups`; `required_audience: opensearch,opensearch-dashboards` (any one of them) | Dashboards users, and what agentgateway gets for a person or a client that calls `/mcp/opensearch{,-ml}` (Pattern A, kind example `opensearch-obo-agent`) |
| 3 | `openid_kubernetes_auth_domain` | `system:serviceaccount:<ns>:<sa>`; `required_audience: opensearch` | pods with a projected token (Dremio pattern) |
| 4 | `openid_substrate_actor_auth_domain` | `actor/<atespace>/<actor>` (`sub`); `required_audience: opensearch`; issuer `https://idp.ate-system.svc` | kagent agents, each as its own actor (§4.5); `platform_rag_read` maps users `actor/kagent/*` |

- **kind** needs `ClusterRoleBinding opensearch-service-account-issuer-discovery`
  (`system:service-account-issuer-discovery` → `system:unauthenticated`) so the
  plugin can fetch the API server JWKS anonymously — public keys only. EKS uses
  its public OIDC issuer instead.
- Verified on a throwaway kind cluster: admin → `all_access`, mTLS
  `opensearch-config` → `all_access`, SA token → authenticated, SA token with the
  wrong audience → 401, anonymous → 401.
- MCP servers reach OpenSearch as the **caller**: with the token that agentgateway
  exchanged for a Keycloak caller, or a kagent agent's Actor JWT (agentgateway
  `passthrough` → MCP server → OpenSearch, §4.5); Data Prepper writes with
  `CN=data-prepper` (§4.7); phase 4 adds DLS on `acl_groups`.

### 4.3 Static secrets (no IdP)

| Caller → target | Mechanism | Secret |
| --- | --- | --- |
| Webhook caller → Argo Events `/trigger` | `Authorization: Bearer <token>` checked by EventSource `authSecret` | `argo-events-webhook-auth` ([webhook-eventsource.yaml](environments/kind/argo-workflows/manifests/webhook-eventsource.yaml)) |
| kagent agents → Anthropic, OpenAI | API key on `ModelConfig.apiKeySecret` | `kagent-anthropic`, `kagent-openai` ([modelconfig.yaml](environments/kind/kagent/manifests/modelconfig.yaml)) |
| OpenSearch ML connectors → agentgateway `/llm/openai` | `x-api-key` gateway API key (§4.6); the OpenAI key is injected by agentgateway | `opensearch-config-secrets` → connector `credential` (config Job); `llm-egress-api-keys` (agentgateway) |

### 4.5 kagent → MCP tools — per-agent Actor JWT + token passthrough

Each kagent agent calls MCP tools as **itself**. Substrate assigns every actor
an identity and mints a short-lived **Actor JWT** for it
(`iss=https://idp.ate-system.svc`, `sub=actor/<atespace>/<actor>`, audience
chosen by the RemoteMCPServer). kagent compiles `RemoteMCPServer.spec.actorJwt`
into an egress-gateway binding. Substrate's egress gateway then injects and
refreshes `Authorization: Bearer <actor JWT>` on requests to that origin, and
the runtime only ever holds a placeholder. agentgateway validates the token on a
dedicated route, checks the atespace and **passes the same token through**. The
MCP server forwards it to OpenSearch, which authorizes the tools as that actor.
There is no shared service account and no secret.

```mermaid
sequenceDiagram
  autonumber
  participant A as kagent agent (actor, gVisor sandbox)
  participant E as substrate egress gateway (ate-system/atenet-egress)
  participant I as ate-idp-server (JWKS, TLS: substrate-ca-bundle)
  participant G as agentgateway :8080
  participant M as MCP server (py :9900 or /_plugins/_ml/mcp)
  participant O as OpenSearch :9200
  A->>E: POST /mcp/actors/opensearch (placeholder credential)
  E->>E: allow-list check, mint Actor JWT aud=opensearch, replace Authorization
  E->>G: request + Bearer <actor JWT>
  G->>I: (cached 5m) GET /openid/v1/jwks
  G->>G: route policy opensearch-mcp-actors: Strict, iss idp.ate-system.svc, aud opensearch, sub startsWith actor/kagent/
  G->>M: forward + same token (backend auth passthrough)
  M->>O: API call + same token (OPENSEARCH_HEADER_AUTH)
  O->>O: openid_substrate_actor -> user actor/kagent/<actor> -> platform_rag_read
```

| | Setting | File |
| --- | --- | --- |
| Identity | Actor JWT per actor (substrate). `actorJwt: {audiences: [opensearch], expirationSeconds: 900}` on each RemoteMCPServer; all actorJwt servers on one origin must use identical settings (one token per origin and header) | [kind/opensearch/manifests/kagent-rag.yaml](environments/kind/opensearch/manifests/kagent-rag.yaml) |
| Trust | `Bundle substrate-ca-bundle` (substrate tier) → namespaces labelled `platform.karchistrate.dev/substrate-trust-bundle=true` (`opensearch`, `agentregistry`, `ex-02-mcp-actor-jwt`, `ex-08-approval-gate-workflows`). The source ConfigMap is published by the substrate bootstrap Job | [kind/substrate/manifests/trust-bundle.yaml](environments/kind/substrate/manifests/trust-bundle.yaml) |
| Routes + authz | `HTTPRoute opensearch-mcp-actors` (`/mcp/actors/opensearch{,-ml}`), `AgentgatewayBackend substrate-idp` (TLS, SNI/SAN `idp.ate-system.svc`), `AgentgatewayPolicy opensearch-mcp-actors` (route-level JWT **replaces** the Gateway's Keycloak policy; CEL atespace check). Keycloak callers keep `/mcp/opensearch{,-ml}` | [kind/opensearch/manifests/agentgateway-mcp.yaml](environments/kind/opensearch/manifests/agentgateway-mcp.yaml) |
| OpenSearch | `openid_substrate_actor_auth_domain` (order 4); `platform_rag_read` users `actor/kagent/*`; keys from `http://agentgateway…:8080/substrate-idp/openid/v1/jwks` (route `substrate-idp-jwks`; agentgateway does the TLS), so no CA file and no startup ordering | [kind/opensearch/manifests/security/securityconfig.yaml](environments/kind/opensearch/manifests/security/securityconfig.yaml), [cluster-values.yaml](environments/kind/opensearch/cluster-values.yaml) |
| MCP server | no own credentials; `OPENSEARCH_DYNAMIC_CONNECTION=false` so callers can't redirect the forwarded token | [kind/opensearch/manifests/mcp-server.yaml](environments/kind/opensearch/manifests/mcp-server.yaml) |
| Other actor-JWT servers | `RemoteMCPServer agentregistry` (`/mcp/actors/agentregistry`, `actorJwt.audiences: [agentregistry]`, same route/policy shape; the identical-settings rule applies per Agent, so keep it and the `opensearch`-audience servers on separate Agents or give all of them both audiences) | [kind/agentregistry/manifests/kagent.yaml](environments/kind/agentregistry/manifests/kagent.yaml), [agentgateway.yaml](environments/kind/agentregistry/manifests/agentgateway.yaml) |
| Application-owned servers | the same shape in an application's own agent namespace, for its own atespace. The platform only labels the namespace for `substrate-ca-bundle` (kagent README §3). First one: karchistrate-workloads `examples/02-mcp-actor-jwt`, which also allows one tool per rule (layer 4) and passes the server only the verified `sub`, not the token. A tenant gets all of it from the chart [`platform-mcp`](charts/golden-path/README.md), and the platform labels each of its namespaces without agents. There the network also refuses a direct connection from `ate-system`, so no agent gets around the gateway and its list of tools | [kind/kagent/manifests/prereq/namespaces.yaml](environments/kind/kagent/manifests/prereq/namespaces.yaml) |

The trust boundary is the **atespace**: any actor in atespace `kagent` (the
Agents in namespace `kagent`) is authorized. Each request, though, carries a
distinct per-actor subject, which audit logs record. kagent's
`AgentIdentityService/ResolveAgentIdentity` maps a token to its Agent and
Session. Per-agent authorization is a follow-up
([platforms/substrate/TODO.md](../platforms/substrate/TODO.md)).

**Per-user access.** An actor-identity agent has the same access whichever
user calls it, so it must only do what every `kagent-user` may do. Two patterns
go further ([IDENTITIES.md §7.6](IDENTITIES.md#76-per-user-access-to-agents-and-tools-in-practice)):

- **Pattern A, user token passthrough.** `RemoteMCPServer.spec.tokenPassthrough: true` on the
  Keycloak route `/mcp/opensearch` (label `kagent.dev/discovery: disabled`).
  The Go runtime forwards the **calling user's** Keycloak token, so the
  route's role check, a `backend.mcp.authorization` tool policy on
  `jwt.groups`, and OpenSearch's role mapping all apply to the user. kagent
  supports it (mutually exclusive with `actorJwt` per server, and it can't
  share an origin with servers that don't opt in). Verified on kind with the
  example `kagent/opensearch-obo-agent`: a reader (`opensearch-rag-readers`)
  and an admin got cited answers; a `kagent-users`-only user got 403. The agent
  passes the user's access token on (`aud=agentgateway`), and **agentgateway exchanges it** at
  Keycloak (standard token exchange, RFC 8693) for one with `aud=opensearch` and only the user's
  OpenSearch roles. See below, and
  [IDENTITIES.md §7.6](IDENTITIES.md#user-token-passthrough-is-not-oauth-obo) for what that doesn't solve.
- **Pattern B, per-user Agent access.** Separate agents per audience, each in
  its own namespace (= atespace, authorized at agentgateway). Restricting
  **who may start** them needs a custom kagent `Authorizer` (it sees the
  user's `groups` claim, and kagent checks `get Agent` and `create Session`)
  in a custom controller build, or one kagent installation per audience.

**How agentgateway exchanges a token** (backends `opensearch-mcp` and `opensearch-ml-mcp`, `oauthTokenExchange`):

- The route needs its own `jwtAuthentication` with `preserveToken: true`. Otherwise agentgateway removes the token after
  the check, and there is nothing to exchange.
- Keycloak is called in the cluster, with `X-Forwarded-Proto: https` (backend `keycloak-token`), so that the issuer is the
  one in the token.
- `audiences` names a client of the realm, `opensearch`, which exists only for this and can't sign in.
- The subject must be an access token with the audience `agentgateway`. So a token of a tenant's program can't be
  exchanged, and only the client `agentgateway` may exchange at all.
- The gateway keeps the new token until it expires, 5 minutes at most. So a role that somebody loses can still work that
  long, and who was exchanged before can still work while Keycloak is down. Everybody else gets 502 then.

`scripts/staging/token-test.sh check` tests all of it on any cluster with the platform.

### 4.6 agentgateway LLM egress — API keys for static-header clients

OpenSearch ML Commons connectors can only send static headers, so the OpenAI
route `/llm/openai` authenticates **API keys** instead of JWTs. agentgateway
merges policies **per field**, the most specific attachment winning (Gateway <
Listener < Route < Route rule): the route-level `llm-openai-auth` sets
`traffic.jwtAuthentication` (`mode: Optional`) — replacing the Gateway's Strict
setting on this route only — and adds `traffic.apiKeyAuthentication` (Strict,
header `x-api-key`), a field the Gateway policy doesn't set, so both apply. A
Gateway policy could forbid such overrides with `strategy.inheritance: Override`.
The OpenAI key lives only in agentgateway (`AgentgatewayBackend openai`,
`policies.auth.secretRef`); OpenSearch additionally pins its connectors to this
URL (`trusted_connector_endpoints_regex` + `trusted_connector_private_endpoints_regex`).
Files: [kind/agentgateway/manifests/llm-egress.yaml](environments/kind/agentgateway/manifests/llm-egress.yaml),
and the credentials with the product that owns them: the OpenAI key in
[kagent's llm-egress-secrets.yaml](environments/kind/kagent/manifests/llm-egress-secrets.yaml), OpenSearch's client key in
[opensearch's](environments/kind/opensearch/manifests/llm-egress-secrets.yaml)
(dev/prod: the same files under `environments/{dev,prod}/`;
both keys come from AWS Secrets Manager — `karchistrate-<env>/kagent` `OPENAI_API_KEY`
and `karchistrate-<env>/opensearch` `llm-gateway-api-key` — via the shared
`aws-secrets-manager` ClusterSecretStore).

### 4.7 Data Prepper — Kafka OAuth-over-PLAIN in, mTLS out

Data Prepper's Kafka source supports only SASL/PLAIN or AWS MSK IAM (no
OAUTHBEARER, no client certificates). To keep Keycloak as the Kafka identity
source, the `internal` listener also enables **OAuth over PLAIN**: Data Prepper
sends the `data-prepper` client id/secret as PLAIN credentials and the broker
performs the client-credentials grant, validates the token (JWKS) and uses
`azp` as the principal (KafkaUser `data-prepper` ACLs). Brokers are verified
with the Strimzi cluster CA (copied from `kafka` via ESO; the kafka tier grants
read on `kafka-cluster-ca-cert` only). The OpenSearch sink authenticates with
the cert-manager client certificate `CN=data-prepper` (→ `platform_rag_write` +
`platform_ingest_sink`, the sink's startup checks).
Files: [kind/opensearch/manifests/data-prepper](environments/kind/opensearch/manifests/data-prepper),
[kafka-cluster.yaml](environments/kind/kafka/manifests/cluster/kafka-cluster.yaml),
[kafka-ca-readers.yaml](environments/kind/kafka/manifests/cluster/kafka-ca-readers.yaml)
(dev/prod: same layout; the PLAIN password comes from AWS SM
`karchistrate-<env>/opensearch`, while the Strimzi CA copy keeps its in-cluster
`kubernetes`-provider SecretStore).

### 4.8 Spark → Polaris (lakehouse catalog) — client credentials + principal mapping

```mermaid
sequenceDiagram
  autonumber
  participant D as Spark driver (SA spark)
  participant KC as Keycloak (token endpoint)
  participant P as Polaris (mixed auth)
  participant S3 as Lakehouse storage
  Note over D: SPARK_SUBMIT_OPTS -Dspark.sql.catalog.lakehouse.credential=spark:secret (from Secret)
  D->>KC: client_credentials (client spark, scope microprofile-jwt)
  KC-->>D: JWT preferred_username=service-account-spark, groups=[polaris-lakehouse-writer]
  D->>P: Iceberg REST / generic-table call + Bearer JWT
  P->>P: JWKS signature check, principal by name, polaris-* -> PRINCIPAL_ROLE:*
  P-->>D: table metadata (+ vended, table-scoped S3 creds on EKS)
  D->>S3: data files (Iceberg: vended creds; Delta/event logs: Pod Identity)
```

- **Double gate**: the principal (`service-account-spark`) and its principal-role
  grants must exist in Polaris (config Job payload, CENTRAL like Kafka users)
  **and** the realm role must be in the token. Roles absent from either side
  have no effect.
- **No secret in any manifest**: the driver pod template reads
  `spark-platform-credentials` into env, and Kubernetes `$(VAR)` expansion builds
  `SPARK_SUBMIT_OPTS`; SparkConf loads `spark.*` system properties. The Spark UI
  shows it as `*********(redacted)` (`spark.redaction.regex` adds `credential`).
- **Issuer**: kind tokens are minted in-cluster (`iss` http://iam.kind.karchistrate.test:8080/…),
  so Polaris skips the issuer check on kind (signature + expiry + principal
  existence still enforced); dev/prod engines use the CA-signed public token
  endpoint and Polaris pins `iss`.
- Root (internal Polaris tokens) is reserved for the config Job and break-glass.
- Verified on kind end to end (Argo `spark-platform-smoke`: Iceberg + Delta
  tables); the management API correctly returns 403 for `lakehouse-writer`.

### 4.9 Spark → Kafka and S3

Spark's Kafka source/sink uses **OAuth-over-PLAIN** on `internal` exactly like
Data Prepper (§4.7) with the same `spark` client secret
(`spark-platform-credentials/kafka-sasl-password`) and the Strimzi CA copy
`spark-kafka-ca` (mounted on drivers **and** executors — consumers run on
executors). On EKS, drivers and executors both run as SA `spark`
(`spark.kubernetes.authenticate.executor.serviceAccountName`) so S3A gets the
Pod Identity role; Iceberg uses Polaris-vended credentials instead
(`X-Iceberg-Access-Delegation: vended-credentials`). On kind the same S3A code
path uses web identity against RustFS (§4.12).

---

### 4.10 Agent Substrate — SPIFFE workload identity + Keycloak for operators

Agent Substrate (substrate tier, [platforms/substrate](../platforms/substrate/README.md))
brings its own workload PKI: a cluster-wide **pod certificate signer**
(Kubernetes 1.37 PodCertificateRequest / ClusterTrustBundle) issues SPIFFE
certificates to every substrate component **and to its clients**. The kagent
controller mounts one (`controller.substrateClientCertificate`) and is
authorised by SPIFFE ID — as a substrate **bootstrap owner** (it creates
atespaces) and as the only allowed actor-ingress client of the router. Each
actor additionally gets a substrate-minted **actor JWT** (issuer
`https://idp.ate-system.svc`), which kagent's runtime uses toward the controller
and, injected by substrate's egress gateway, as the **agent's own identity** at
downstream services (§4.5). Relying parties verify the key set over TLS with the
service-DNS CA that trust-manager distributes as `substrate-ca-bundle`.

People use `kubectl ate` with a **Keycloak ID token** from the product-owned
public client `substrate` (device flow, `scripts/substrate/substrate-token.sh`):
ate-api-server trusts the realm as JWT provider `keycloak` with audience
`substrate`. **Authorization stays in substrate**: OpenFGA access policies grant
roles to individual principals (`user:<sub>`); substrate has no group/claim
mapping, so Keycloak realm roles cannot grant substrate access. Break-glass is a
dedicated ServiceAccount bootstrap owner (`ate-system/substrate-admin`). The
shared `ate-client` is not an owner in any environment, including kind. All CA/JWT
key material is generated in-cluster by the `substrate-bootstrap` Job and never
stored in Git or a vault.

### 4.11 Telemetry — OTLP ingest and Jaeger → OpenSearch

- **OTLP ingest has no authentication.** OTLP exporters in kgateway (Envoy),
  agentgateway, substrate and kagent cannot present a platform identity, so
  the control is network-level: `jaeger-collector` admits :4317/:4318 only from
  the producer namespaces listed in its NetworkPolicy and those with the label
  `access.platform.karchistrate.dev/traces` (§5.5), and the collector is
  never published at the edge. A compromised pod in an allowed namespace could
  inject or flood spans (contained by the collector's `memory_limiter` and the
  `JaegerCollectorRefusingSpans` alert). kagent agents reach the collector
  through substrate's egress gateway on the per-agent grant kagent compiles
  from `runtimeDefaults.telemetry` — no extra `EgressPolicy`.
- **Jaeger → OpenSearch is mTLS with two identities** — `CN=jaeger-collector`
  can only install the `jaeger-*` templates and bulk-write `jaeger-*`;
  `CN=jaeger-query` can only search `jaeger-*`. Neither can read anything else
  (verified with OpenSearch 3.9 + Jaeger 2.23, including negative cases).
- **Trace content.** W3C `traceparent` carries only ids and a sampled flag;
  `baggage` is NOT propagated (kagent default `OTEL_PROPAGATORS=tracecontext`).
  Tokens never appear on spans (agentgateway/kgateway record no auth headers).

### 4.12 Workloads → object storage — static keys vs web identity

How a pod proves who it is to S3 (AWS S3 in dev/prod, the
[RustFS](../platforms/rustfs/README.md) stand-in on kind). **Prefer web
identity; a static key is the exception.**

| | Static key | Web identity |
| --- | --- | --- |
| What the pod holds | Access key + secret key (an IAM user) | A Kubernetes ServiceAccount token (audience `rustfs-sts` on kind) |
| Where it comes from | Generated once, stored in a vault, copied in by ESO | Written into the pod by the kubelet, no secret stored |
| Lifetime | Until someone rotates it by hand | Token about 1h, rotated automatically; S3 credentials 1h |
| If it leaks | Usable by anyone until rotated | Expires within the hour |
| Scope | The IAM user's policy | The ServiceAccount's grant (RustFS: policy named after the token `sub`, `system:serviceaccount:<ns>:<sa>`) |

**Web-identity flow.** The pod's AWS SDK reads `AWS_WEB_IDENTITY_TOKEN_FILE`
and `AWS_ROLE_ARN` and calls STS `AssumeRoleWithWebIdentity`. STS verifies the
token's signature, issuer and audience against the cluster's ServiceAccount
issuer, then returns 1h credentials. The application code is the same as for
static keys (the SDK default credential chain); only where the credentials
come from changes.
- **dev/prod:** EKS Pod Identity injects everything for ServiceAccounts that
  have an IAM role (Terraform `pod-identity-role`).
- **kind:** the built-in Kubernetes `MutatingAdmissionPolicy`
  [rustfs-web-identity](environments/kind/rustfs/manifests/prereq/web-identity.yaml)
  plays that webhook. It injects the token, the AWS SDK settings
  (`AWS_ENDPOINT_URL_STS` → RustFS) and the platform CA into pods whose
  ServiceAccount is opted in (`<ns>_<sa>` in ConfigMap `rustfs-web-identity`).
  RustFS grants the bucket via an `sa:` line in
  [iam.yaml](environments/kind/rustfs/manifests/iam.yaml). Product charts are
  never patched for this.

**Who uses which on kind**

| Consumer | Model | Why |
| --- | --- | --- |
| CNPG Barman backups (every app-owned DB), Agent Substrate, OpenSearch snapshots, Spark drivers/executors, Spark History Server, Argo Workflows (artifacts, archived logs) | Web identity | Default. (OpenSearch uses repository-s3's own IRSA settings instead of the policy: role in the keystore, token file in `opensearch.yml`.) Argo: workflow pods read/write, `argo-server` read-only, as in dev/prod; a template under another ServiceAccount needs its own opt-in. |
| ClickHouse backups | **Static key** (`user:clickhouse-backup`) | ClickHouse's S3 client asks for tokens only at AWS's own STS address (ADR 0009), so it can't use RustFS's. dev/prod: Pod Identity. |
| ClickHouse `s3()` on the lake | **Static key** (`user:clickhouse-lake`, read-only, `delta/` only) | The same reason. dev/prod: the servers' role assumes a read-only role, because ClickHouse refuses the servers' own identity in users' queries. |
| Polaris (lakehouse catalog) | **Static key** (`user:polaris`) | Polaris vends per-table credentials by calling STS `AssumeRole` with a narrowing session policy. AWS lets a Pod Identity role do that (role chaining); RustFS allows `AssumeRole` only for a **permanent** user (verified), so on kind Polaris needs one. dev/prod: Pod Identity. |

A static key on kind is still least-privilege: one IAM user per consumer, its
own bucket only. The key lives in its own vault Secret
(`rustfs-iam-<user>-local-vault`), and only that consumer's ESO identity may
read it ([consumer-access.yaml](environments/kind/rustfs/manifests/consumer-access.yaml)).

### 4.13 ClickHouse → Kafka — one identity, one named collection per grant

The ClickHouse **servers** read Kafka with one Keycloak client, `clickhouse`
([keycloak-client.yaml](environments/kind/clickhouse/manifests/keycloak-client.yaml)).
Applications have SQL users and never see its secret. The broker gets a 5-minute
token, not the secret (unlike OAuth-over-PLAIN, §4.7), and librdkafka renews it.

Because every Kafka table uses the same principal, the ACLs can't separate the
applications. The **named collections** in
[kafka-integration.yaml](environments/kind/clickhouse/manifests/kafka-integration.yaml) do:

- **Every key is locked** (`"@overridable": false`), nested ones too. Otherwise a
  user could read another topic, or send the token or secret to a host of their own.
- **The name is generated:** it ends in a hash that only the application's own
  Secret contains.

The same client is ClickHouse's identity at **Polaris** (principal
`service-account-clickhouse`, role `lakehouse-reader`). It may read every Iceberg
namespace, so ClickHouse's own grants decide who sees which
([10-platform.sql](environments/kind/clickhouse/manifests/access/files/10-platform.sql)).

### 4.14 Programs of a tenant — one identity for each service

What a tenant may use is in its document, and the platform makes the rights from it. How a program signs in depends on the service. The fields and examples are in
[TENANTS.md](TENANTS.md#data), and how to add a tenant in [ADDING-A-TENANT.md](ADDING-A-TENANT.md).

| Service | Signs in with | Is the token's audience checked? | Rights |
| --- | --- | --- | --- |
| Kafka | a token of the tenant's client in Keycloak (§4.1) | no (`oauth.check.audience="false"`) | a `KafkaUser` with the client's name, which the tenant writes. A policy checks it against the grant `kafka` |
| Polaris | a token of the tenant's client, with the realm role `polaris-<client>` | yes: `polaris`, which the client gets with this role | `polaris.catalogs` |
| OpenSearch | the token of the pod's ServiceAccount (§4.4, order 3) | yes: `opensearch` | `opensearch` |
| Buckets (kind) | the token of the pod's ServiceAccount (§4.12) | yes: `rustfs-sts` | `buckets` |
| ClickHouse | an SQL user with a generated password | – | `clickhouse.databases` |
| Its own PostgreSQL database | a user with a password, from the grant `secrets` | – | the tenant's own database |
| An MCP server of the tenant, called by its agents | the Actor JWT of the agent (§4.5) | yes: the server's `publicName` | `callers` of the chart `platform-mcp` |
| Jaeger, to send traces | nothing | – | the network: `access: [traces]` |

"No" means that the service also takes a token that Keycloak made for another client. Kafka then goes by the client's name, which a tenant can't choose freely.

The token that a person gets for a tenant's program has only the tenant's own roles, and no service of the platform takes it ([ADR 0020](../docs/adr/0020-tokens-only-for-their-service.md)).

---

## 5. Platform & infrastructure auth

### 5.1 Keycloak operator ↔ Keycloak

```mermaid
sequenceDiagram
  autonumber
  participant O as Keycloak operator
  participant K as Keycloak (master realm)
  participant P as Keycloak (platform realm)
  participant R as keycloak-realm-reconciler
  O->>K: client_credentials - keycloak-operator (spec.bootstrapAdmin.service)
  K-->>O: admin token
  O->>P: client-admin-api v2 - create/update KeycloakOIDCClient clients and their service-account roles
  Note over O,P: KeycloakRealmImport runs once - skips an existing realm
  R->>P: client_credentials - realm-reconciler
  R->>P: Admin API - add missing roles, groups, device grants, and each client's roles and audiences
  R->>P: Admin API - take every role out of the shared scope microprofile-jwt
```

- `spec.bootstrapAdmin.user.secret: keycloak-bootstrap-admin` (human break-glass)
  and `spec.bootstrapAdmin.service.secret: keycloak-admin` (operator service
  account), both ESO-materialised —
  [keycloak-instance.yaml](environments/kind/keycloak/manifests/keycloak-instance.yaml),
  [db-secrets.yaml](environments/kind/keycloak/manifests/db-secrets.yaml).
- Realm import is **bootstrap only**. What it gains later, the device grant, each client's roles and audiences
  ([clients.yaml](products/keycloak/realm-reconciler/clients.yaml)), and a client's own name as the audience of its
  tokens (annotation `platform.karchistrate.dev/token-audience: "true"`) come from
  `keycloak-realm-reconciler`, with an account of its own in the realm `platform`: client credentials, four roles
  of `realm-management`, nothing in `master`. See [ADR 0015](../docs/adr/0015-keycloak-realm-reconciler.md) and
  [platforms/keycloak/README.md "Updating an existing realm"](../platforms/keycloak/README.md#updating-an-existing-realm).
- The operator grants the realm roles of service accounts (`spec.client.serviceAccountRoles`): exactly these. When a client
  changes, every other role is taken away.

### 5.2 Databases (CloudNativePG)

| Database | Auth | Secret | Network |
| --- | --- | --- | --- |
| `keycloak-db` | SCRAM-SHA-256, `pg_hba host all all all scram-sha-256` (no TLS yet; `hostssl` + client certs planned) | `keycloak-db-app` (ESO); `keycloak-db-superuser` break-glass DBA | **NetworkPolicy** `allow-only-keycloak-to-postgres` |
| `kagent-db` | SCRAM-SHA-256 over TLS (`sslmode=require`); owner + read/write logins that `SET ROLE` (kagent 1.0) | `kagent-postgres-owner/-readwrite` (ESO); logins created by the `kagent-db-setup` Job with `kagent-db-superuser` | — |
| `substrate-db` | SCRAM-SHA-256 over TLS; owner + read/write logins that `SET ROLE` (substrate contract) | `substrate-postgres-owner/-readwrite` (ESO); logins created by the `substrate-db-setup` Job with `substrate-db-superuser` | **NetworkPolicy** `substrate-db` (ate-api-server, db-setup Job, CNPG peers, `cnpg-system`) inside substrate's default-deny `ate-system` |
| Argo Workflows DB | CNPG app owner `argo_workflows`, superuser disabled | CNPG-generated | — |
| `polaris-db` | SCRAM-SHA-256 | CNPG-generated `polaris-db-app` (JDBC URI) | **NetworkPolicy** `polaris-db` (server, bootstrap Job, CNPG peers, `cnpg-system`) |
| `agentregistry-db` | SCRAM-SHA-256 over TLS (`hostssl` only, plaintext rejected; the client does not verify the server cert) | CNPG-generated `agentregistry-db-app` (`uri`) | **NetworkPolicy** `agentregistry-db` (server, CNPG peers, `cnpg-system`) |

### 5.3 External Secrets — how secrets reach the cluster

```mermaid
flowchart LR
  subgraph kind [kind]
    V[("product-local-vault Secret<br/>seeded by scripts/bootstrap/deploy-*.sh")]
    SS[SecretStore kubernetes provider<br/>per namespace]
    SA[ServiceAccount + Role<br/>get on the vault Secret only]
    SS -- SA token --> V
    SA --- SS
  end
  subgraph devprod [dev / prod]
    CSS[ClusterSecretStore aws-secrets-manager]
    PI[EKS Pod Identity<br/>external-secrets SA]
    SM[(AWS Secrets Manager<br/>karchistrate-env/product)]
    CSS -- Pod Identity creds --> SM
    PI --- CSS
  end
  ES[ExternalSecret in product ns] --> SS
  ES --> CSS
  ES --> K8S[Kubernetes Secret consumed by app]
```

Some kind products skip ESO and use an inline **local-dev Secret pair** (Kafka,
agentgateway, Argo Workflows) when there is no shared vault entry to keep in sync.

### 5.4 Kubernetes & cloud identity

| Identity | Mechanism | Where |
| --- | --- | --- |
| Argo CD controller | Namespace-scoped install (`createClusterRoles: false`); per-product `Role` in each prereq bundle; narrow bootstrap `ClusterRole` for CRDs/webhooks/namespaces/PVs | `environments/<env>/<product>/manifests/prereq/argocd-rbac.yaml`, [bootstrap/templates/cluster-rbac.yaml](bootstrap/templates/cluster-rbac.yaml) |
| Argo CD sync identity | Sync impersonation, enforced: an Application syncs as the account that its AppProject names, and not at all if there is none. The platform's projects name Argo CD's own account. The project of a tenant names the account `deployer` in `tenant-<name>`, which has rights only in the tenant's namespaces ([ADR 0014](../docs/adr/0014-workload-tenancy-and-delivery-contract.md)) | [bootstrap/templates/](bootstrap/templates/), [charts/platform-tenant/](charts/platform-tenant/) |
| Argo CD projects | AppProject `<env>` (destination allow-list); `tenancy` (what the platform sets up for each tenant; of the platform's namespaces it permits only `argocd`, `kafka` and `keycloak`); scoped `keycloak-tenant` with empty `clusterResourceWhitelist`; kind-only `examples` (karchistrate-workloads as the only source, `ex-*` destinations, no cluster kinds, explicit namespaced whitelist; pre-tenancy, removed in Step E.9) | [environments/kind/bootstrap/values.yaml](environments/kind/bootstrap/values.yaml) |
| SA issuer discovery (kind) | `system:service-account-issuer-discovery` bound to `system:unauthenticated` so OpenSearch and RustFS STS can fetch the SA JWKS (public keys only); stable `service-account-jwks-uri` set in kind-config | [kind/opensearch/manifests/security/k8s-issuer-discovery.yaml](environments/kind/opensearch/manifests/security/k8s-issuer-discovery.yaml), [kind/rustfs/manifests/prereq/k8s-issuer-discovery.yaml](environments/kind/rustfs/manifests/prereq/k8s-issuer-discovery.yaml) |
| Object-storage workloads (kind) | Web identity to RustFS STS, injected by the `rustfs-web-identity` MutatingAdmissionPolicy for opted-in ServiceAccounts, the kind analog of the EKS Pod Identity row below (§4.12) | [kind/rustfs/manifests/prereq/web-identity.yaml](environments/kind/rustfs/manifests/prereq/web-identity.yaml) |
| AWS controllers & workloads | EKS Pod Identity, one IAM role per ServiceAccount (ESO, EBS CSI, LB controller, cluster-autoscaler, external-dns, `argo-workflows`, `argo-workflows-server`, `opensearch`, `spark`, `spark-history-server`, `polaris` → assumes `<prefix>-polaris-lakehouse-catalog`) | [terraform/modules/platform/main.tf](terraform/modules/platform/main.tf) |
| Image pulls | Node-level (kind kubelet `config.json` → GHCR; EKS node role → ECR). No `imagePullSecrets`. | `kind/scripts/deploy-kind.sh`, Terraform node groups |
| CI → AWS | GitHub Actions OIDC (`id-token: write`) → `vars.AWS_TERRAFORM_ROLE_ARN` | [.github/workflows/terraform-plan.yml](../.github/workflows/terraform-plan.yml) |
| CI → GHCR | `GHCR_TOKEN` (classic PAT, only `write:packages`), else `GITHUB_TOKEN`; PRs via `MIRROR_IMAGES_PR_TOKEN` | [.github/workflows/mirror-images.yml](../.github/workflows/mirror-images.yml) |

### 5.5 Network-level controls

There is **no service mesh / mTLS**; TLS ends at kgateway. Where an in-cluster
endpoint is sensitive, a NetworkPolicy limits who can connect:

| Policy | Protects | Allows |
| --- | --- | --- |
| `allow-only-keycloak-to-postgres` (`keycloak`) | Keycloak DB :5432/:8000 | Keycloak pods, CNPG replicas, `cnpg-system` |
| `agentgateway-ui-admin` (`agentgateway`) | agentgateway admin :15000 | oauth2-proxy only; all other ports open |
| `kagent-ui-ingress` (`kagent-system`) | kagent UI :8080 | kagent oauth2-proxy only |
| `kagent-controller-ingress` (`kagent-system`) | kagent controller :8083 | agentgateway proxy, kagent UI, kagent-managed agent pods |
| `default-deny-ingress` + `opensearch-nodes` (`opensearch`) | OpenSearch :9200 / :9300 | :9200 from `opensearch`, `opensearch-system`, `agentgateway`, `jaeger`; :9300 from OpenSearch pods only |
| `opensearch-dashboards` (`opensearch`) | Dashboards :5601 | `kgateway-system` only |
| `opensearch-mcp-server` (`opensearch`) | MCP server :9900 | `agentgateway` only |
| `kafka-network-policy-kafka` (Strimzi-generated, `kafka`) | Kafka brokers | :9090/:9091 Strimzi components only; :9095 `kgateway-system` only; :9096 Data Prepper pods in `opensearch`, Spark driver/executor pods in `spark`, the server pods in `clickhouse`, and namespaces with access `kafka` (`networkPolicyPeers`) |
| `default-deny-ingress` + `spark-workloads` (`spark`) | Spark drivers/executors | each other (any port); driver :4040 from `monitoring` (+ VPC CIDR on EKS for AMP) |
| `spark-history-server` / `spark-history-oauth2-proxy` (`spark`) | History Server :18080 / proxy :4180 | proxy only / `kgateway-system` only |
| `spark-connect` (`spark`) | Spark Connect :15002 | `kgateway-system` only (the JWT enforcement point) |
| `spark-kubernetes-operator` (chart, `spark-system`) | operator probes :19091 / metrics :19090 | kubelet / `monitoring` (+ VPC CIDR on EKS) |
| `default-deny-ingress` + `polaris-server` + `polaris-db` (`polaris`) | Polaris :8181 / :8182, DB :5432 | :8181 from `spark`, `clickhouse`, `polaris`, `kgateway-system`, and namespaces with access `polaris`; :8182 from `monitoring`; DB as §5.2 |
| `default-deny-ingress` + `clickhouse-clients` + `clickhouse-servers` + `clickhouse-keepers` (`clickhouse`) | ClickHouse :8443 / :9440, internal ports, Keeper | clients: namespaces with access `clickhouse`, `kgateway-system`, Grafana's pods, labelled platform Jobs; :9001/:9009 the servers; :9001/:9002 and Keeper :2281/:9123 the operator's pods in `clickhouse-system`; metrics from Prometheus pods. Replaces the operator's own policies, which admit its label from any namespace |
| `default-deny-ingress` + `monitoring-intra-namespace` + `grafana` + `grafana-db` (`monitoring`) | Prometheus, Alertmanager, Grafana :3000, DB :5432 | every non-DB pod from `monitoring`; Grafana :3000 also from `kgateway-system`; DB from Grafana, CNPG peers, `cnpg-system` |
| `prometheus-from-jaeger-query` (`monitoring`, shipped by the jaeger tier) | Prometheus :9090 | jaeger-query pods only (Monitor tab) |
| `default-deny-ingress` + `jaeger-collector` + `jaeger-query` + `jaeger-oauth2-proxy` (`jaeger`) | OTLP :4317/:4318, UI :16686, proxy :4180, metrics :8888/:8889 | OTLP from `kagent-system`, `kagent`, `ate-system`, `agentgateway`, `kgateway-system`, and namespaces with access `traces`; UI from the proxy only; proxy from `kgateway-system`; metrics from `monitoring` |
| `default-deny-ingress` + `agentregistry-server` + `agentregistry-oauth2-proxy` + `agentregistry-db` (`agentregistry`) | Server :8080 (UI, API, metrics) / :31313 (MCP), proxy :4180, DB :5432 | :8080 from the proxy, `agentgateway` and Prometheus pods in `monitoring`; :31313 from `agentgateway` only; proxy from `kgateway-system`; DB as §5.2. The server has no auth, so these policies are what make the gateways mandatory |

"Access" is the label `access.platform.karchistrate.dev/<service>: "true"` on a namespace. Only the platform sets it: for a tenant from `access` in its
document ([TENANTS.md](TENANTS.md#shared-services)), for an application where its namespace is created
([ADR 0010](../docs/adr/0010-data-plane-grants-for-application-namespaces.md)). On kind, `rustfs-ingress` has the same for the S3 API: `buckets`.

Enforcement: kind's kindnet enforces NetworkPolicy; on EKS the VPC CNI needs
`enableNetworkPolicy` ([terraform/modules/eks-addons/main.tf](terraform/modules/eks-addons/main.tf)).

---

### 5.6 Internal PKI — cert-manager product

| Piece | What | File |
| --- | --- | --- |
| Root CA | selfSigned `Issuer` → `Certificate platform-internal-ca` (ECDSA P-256, 10y) in `cert-manager` | [kind/cert-manager/manifests/pki/platform-pki.yaml](environments/kind/cert-manager/manifests/pki/platform-pki.yaml) |
| Issuer | `ClusterIssuer platform-internal-ca` | same |
| Trust | trust-manager `Bundle platform-ca-bundle` → ConfigMap `platform-ca-bundle` (`ca.crt`) in namespaces labelled `platform.karchistrate.dev/trust-bundle: "true"` | same |
| Consumers | OpenSearch node/admin/client certs (config Job, Data Prepper), the operator webhook; trust bundle used by the MCP server, Data Prepper and agentgateway (TLS to OpenSearch); Jaeger's OpenSearch client certs + trust bundle | [kind/opensearch/manifests/certificates.yaml](environments/kind/opensearch/manifests/certificates.yaml), [kind/jaeger/manifests/certificates.yaml](environments/kind/jaeger/manifests/certificates.yaml) |

See [platforms/cert-manager/README.md](../platforms/cert-manager/README.md) (CA rotation).

---

## 6. kind vs dev/prod

| Concern | kind | dev / prod |
| --- | --- | --- |
| Issuer | `https://iam.kind.karchistrate.test/realms/platform` | `https://iam.dev.example.com/...` / `https://iam.example.com/...` |
| Edge TLS | Default ([QUICKSTART.md](../QUICKSTART.md)): a per-machine local CA, name-constrained to the domain (`deploy-kgateway.sh`, `use-cluster.sh trust-ca`). Option for a domain of your own (`KIND_PUBLIC_TLS=1`): Let's Encrypt wildcard via DNS-01 ([deploy-cloudflare-dns-tls.sh](../kind/scripts/deploy-cloudflare-dns-tls.sh)), issued by the bootstrap (`scripts/bootstrap/deploy-cert-manager.sh`) and restored from a saved copy on rebuilds. OIDC clients verify the issuer (no skip-verify) against the system roots **plus** the local CA (trust-manager Bundle `kind-gateway-ca`) | CA-signed; no skip-verify |
| In-cluster issuer resolution | CoreDNS rewrite `iam.kind.karchistrate.test` → kgateway | real DNS |
| Client / proxy secrets | ESO over `*-local-vault`, generated per cluster by `scripts/bootstrap/deploy-<product>.sh` | ESO from AWS Secrets Manager `karchistrate-<env>/<product>` |
| Users | seeded `platform-admin` (admin group of every product), `limited-user` (agentgateway UI only); personal users from an untracked script ([IDENTITIES.md](IDENTITIES.md)) | none seeded — federate a corporate IdP into groups |
| JWKS fetch | in-cluster `keycloak-service:8080` (HTTP) | same (public JWKS optional once CA trusted) |
| Cloud identity | n/a | EKS Pod Identity |
| OpenSearch SA-JWT issuer | `https://kubernetes.default.svc.cluster.local`, JWKS via API server + issuer-discovery binding | EKS public OIDC issuer (no binding) |
| OpenSearch Dashboards OIDC TLS | verified (`NODE_TLS_REJECT_UNAUTHORIZED=1`, Node's bundled roots + the local CA via `NODE_EXTRA_CA_CERTS`) | verified |
| Grafana OIDC TLS | `tls_skip_verify_insecure: false` (system roots + the local CA via `SSL_CERT_DIR`) | `false` |
| Alert delivery | Alertmanager default (null) receiver | in-cluster Alertmanager → SNS via Pod Identity (AMP/AMG off) |
| Internal TLS | cert-manager `platform-internal-ca` | same (prod: consider an external KMS/Private CA issuer) |
| NetworkPolicy enforcement | kindnet | VPC CNI with `enableNetworkPolicy` |
| Polaris JWT issuer | `quarkus.oidc.token.issuer=any` (in-cluster tokens carry `http://iam.kind.karchistrate.test:8080/…`) | pinned to the public issuer; Spark fetches tokens from the CA-signed public endpoint |
| Lakehouse storage auth | shared RWX volume (UID 185 for Spark and Polaris) | S3: Pod Identity (Spark, History Server) + Polaris-vended STS credentials (Iceberg) |
| Spark Connect | element commented out (enable to test) | enabled; same gateway JWT/RBAC |

---

## 7. Known gaps / hardening backlog

- No mTLS in-cluster; Keycloak ↔ Postgres is SCRAM without TLS.
- kagent controller still decodes **user** JWTs without verifying them; the
  UI's server-side calls reach it directly (contained by NetworkPolicy). Adopt
  upstream controller-side validation when available. (Agents' actor JWTs are
  verified.)
- kagent has no per-user authorization (`NoopAuthorizer`): every `kagent-user`
  can see and start every Agent. Per-user tool and data access needs user
  token passthrough (or, hardened, token exchange), and
  per-user Agent access needs a custom `Authorizer` or a kagent installation
  per audience ([IDENTITIES.md §7.6](IDENTITIES.md#76-per-user-access-to-agents-and-tools-in-practice)).
- The user's token reaches every agent runtime on each request (A2A
  metadata), even for agents that never use it. A compromised runtime could
  replay it until it expires. kagent's "gateway token passthrough" keeps it out
  of runtimes, but only in an embedding program.
- The user's token in an agent's sandbox opens everything that the user may use **at agentgateway**, and
  nothing else ([ADR 0020](../docs/adr/0020-tokens-only-for-their-service.md)). OpenSearch sees the person,
  and not that an agent asked for them. Delegated exchange is step 6.5 of the plan.
- Kafka doesn't check the audience. It goes by the client's name (`azp`), which a tenant can't choose freely.
- agentgateway East/West has one audience for all its routes. Which of them somebody may use is decided by CEL
  rules, so far on the kagent controller and OpenSearch MCP routes. The LLM-egress route accepts
  API keys (static-header clients) — keys are per client and revocable.
- kagent agents authenticate to MCP tools with per-actor Substrate Actor JWTs
  (§4.5), but authorization is per **atespace** (`actor/kagent/*`), not per
  Agent. See platforms/substrate/TODO.md.
- `keycloak-realm-reconciler` can change every user, client and setting of the realm `platform`, so whoever takes over its pod
  can become anybody in the realm. Its pod is closed for that reason ([ADR 0015](../docs/adr/0015-keycloak-realm-reconciler.md)).
- The reconciler only adds. A role or group that leaves Git stays in the realm until somebody deletes it.
- kind secrets are generated per cluster and never committed (CI rejects a `change-me-*` value in every environment). The vaults are plain
  Kubernetes Secrets, so whoever reads Secrets in the cluster reads them.
- Spark Connect: end-user identity stops at the gateway — the server reaches
  Polaris/Kafka as the shared `spark` identity (no per-user catalog ACLs, no
  OBO). Per-team isolation = a team namespace + its own Keycloak client and
  Polaris principal (hybrid model). Spark Connect has no per-session isolation
  between authorized users.
- Polaris: human principals must be pre-created in the config payload
  (principals are not auto-provisioned from tokens); on kind
  the issuer check is off (see §4.8).
- Spark History Server: every `spark-history-viewer` sees every application
  (no `spark.acls.enable` / per-app view ACLs yet).
- Jaeger: every `jaeger-viewer` sees every trace (no per-trace/tenant RBAC);
  OTLP ingest is unauthenticated (NetworkPolicy allow-list only); OpenSearch
  `opensearch-user` (`readall`) can also read the `jaeger-*` indices through
  Dashboards — narrow `readall` to exclude `jaeger-*` if trace access must be
  limited to `jaeger-users`.
- Agent Registry: all access control is at oauth2-proxy and agentgateway (the
  OSS server has none) and is coarse — any `agentregistry-publisher` may change
  any catalog entry. Per-entry/namespace rules need upstream's authorizer hook
  (enterprise) or more CEL on the request path. Its database TLS is not
  verified (sslmode `prefer` over `hostssl`).
- ClickHouse: the operator's management traffic (:9001, :9002) and distributed
  queries between the replicas (:9001) are plaintext inside the pod network; the
  alpha operator can't use TLS there (NetworkPolicy-restricted). SQL users have
  static passwords, not Keycloak identities.
- ClickHouse: collections with credentials get generated names (§4.13), and
  `remote_url_allow_hosts` limits the hosts and
  buckets. On EKS the ARN of the role for the lake isn't secret, so an application
  that creates tables could assume it through ClickHouse and read `delta/`: give the
  role an external ID from the vault (Phase D). On EKS the servers' own identity may write the backup bucket;
  `s3_allow_server_credentials_in_user_queries = 0 CONST` keeps it out of queries.
- ClickHouse in Grafana: one shared SQL user, so no per-person audit or quota.
- OpenSearch: Keycloak-JWT domain and Dashboards SSO not yet verified on the full
  kind cluster; Dashboards in-cluster hop is HTTP (NetworkPolicy-restricted);
  operator uses basic `admin` (mTLS `operatorClientCert` possible); end-user
  identity works through agentgateway's token exchange (§4.5); DLS is phase 4; the platform root CA key lives in a Kubernetes Secret (prod: external
  issuer).

---

## 8. Mock OAuth (kind only)

[environments/kind/mock-oauth](environments/kind/mock-oauth/README.md) serves a
static JWKS from kgateway and mints RS256 test tokens with `mint-token.sh`, for
exercising JWT validation without Keycloak. Not used in dev/prod.

---

## 9. Adding a product — auth checklist

For a tenant, this list doesn't apply: [ADDING-A-TENANT.md](ADDING-A-TENANT.md).

1. **Classify** each caller: human (SSO) or machine (M2M), and whether the app
   can do OIDC natively.
2. **Client**: ship a product-owned `KeycloakOIDCClient` in
   `<product>/manifests/keycloak-client.yaml` (STANDARD for browsers,
   SERVICE_ACCOUNT for M2M). Never add product clients to the realm import.
   For SERVICE_ACCOUNT clients, list the service account's realm roles in
   `spec.client.serviceAccountRoles`. The operator grants exactly these, and takes
   away every other one when the client changes.
   Public CLI clients have `loginFlows: [DEVICE]` and no `auth` (e.g. `spark-connect`).
3. **Roles/groups**: if the app authorizes on roles, add a realm role + group to
   every env's realm import, and the role to the client in
   [clients.yaml](products/keycloak/realm-reconciler/clients.yaml), one file for all
   environments. Without it the role isn't in the token, and the sign-in fails.
   `keycloak-realm-reconciler` brings both into existing realms. On kind, add
   the admin group to the seeded `platform-admin` user and a row to the group
   map in [IDENTITIES.md §3](IDENTITIES.md#3-human-sso-which-group-grants-what).
4. **Secret**: shared between Keycloak and an in-cluster consumer → one source
   (ESO; inline pair on kind is acceptable). dev/prod always ESO/AWS SM.
5. **No native OIDC?** put an oauth2-proxy in front (§3.3), restrict with
   `allowed-groups`, and make sure the upstream isn't reachable around the proxy.
6. **Resource server?** validate JWTs via in-cluster JWKS, the public `iss` **and an
   audience of its own**: give the callers that audience in `clients.yaml`, and add the
   service to `scripts/staging/token-test/check.py`.
   **MCP server behind agentgateway?** restrict tools per caller with
   `backend.mcp.authorization` (CEL on `mcp.tool.name` and `jwt`), and prefer
   token passthrough so the data store authorizes the caller
   ([IDENTITIES.md §7.4](IDENTITIES.md#74-authorizing-agents-and-clients-at-the-mcp-tool-and-data-level), recipe in §7.5).
6a. **Protocol without auth (gRPC, raw TCP-ish APIs)?** enforce at kgateway:
   `GatewayExtension` JWT provider + `TrafficPolicy` `jwtAuth` + CEL `rbac` on an
   **HTTPRoute** (not GRPCRoute), and a NetworkPolicy so the gateway is the only
   way in (§3.7, Spark Connect).
6b. **Secrets for a JVM engine without env substitution?** inject `-D` system
   properties via `SPARK_SUBMIT_OPTS`/`JAVA_OPTS` built from Secret env vars with
   Kubernetes `$(VAR)` expansion; never put them in a CR (§4.8).
7. **Cloud access?** EKS Pod Identity role in Terraform — no static keys. On kind: an `sa:` grant + the `rustfs-web-identity` opt-in (§4.12).
7a. **Internal TLS?** issue from `ClusterIssuer platform-internal-ca`; clients trust
   ConfigMap `platform-ca-bundle` (namespace label `platform.karchistrate.dev/trust-bundle`).
   Prefer mTLS client certs or Kubernetes SA JWTs over shared passwords for
   workloads that can't use Keycloak.
8. **Document it here**: add a [summary table](#1-summary-table--every-component-that-does-auth)
   row, a pattern subsection or a "differences" row, and a mermaid diagram if
   the flow is new.
