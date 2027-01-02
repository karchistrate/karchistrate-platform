# kagent platform

kagent delivered as a **vendored Helm chart** (`infrastructure/charts/kagent`,
**1.0.0**) + a **dedicated CloudNativePG database** + **Keycloak SSO via the
bundled oauth2-proxy**, wired into **Argo CD** as its own tier
([`kind-kagent` ApplicationSet](../../infrastructure/environments/kind/appsets/kind-kagent.yaml)).
kagent is the platform's **agent framework**: the controller compiles Agents
(an `AgentTemplate` + a platform `Harness`) into immutable revisions and runs
every Agent as an **[Agent Substrate](../substrate/README.md) actor** (gVisor
sandbox, snapshot/suspend/resume), fronted by a web UI.

> TL;DR of the decisions on this page:
> - kagent is delivered on the **app-of-applicationsets** path (a static
>   ApplicationSet), **not** the legacy app-of-apps.
> - **kagent 1.0 consumes Agent Substrate, which is a SEPARATE product** (the
>   `substrate` tier). kagent owns its substrate **WorkerPool** and the
>   platform **Harness**; substrate owns the shared control plane. See
>   [platforms/substrate](../substrate/README.md) §5 for the integration contract.
> - **Namespace split by control-plane vs. workload:** `kagent-system` holds the
>   control plane (controller, UI, kagent-tools, **database**, **oauth2-proxy**);
>   `kagent` holds the **workloads** (Agents, Harness, WorkerPool + worker pods,
>   ModelConfig, RemoteMCPServers, prompts).
> - kagent 1.0 ships **no database**; it connects as two logins (owner for
>   migrations, read/write at runtime) to a **dedicated 2-replica CNPG cluster**.
>   The logins/roles/schema are created by a Sync-hook Job running kagent's
>   upstream `setup.sql`; ESO renders the connection strings.
> - **SSO** runs through a Keycloak `kagent` OIDC client and the chart's bundled
>   **oauth2-proxy**; the controller runs in `trusted-proxy` mode.

---

## Why kagent is a standard chart product

Unlike Keycloak (a vendored operator manifest with no chart), kagent ships a
normal Helm chart, so it follows the mainstream archetype in
[ADDING-A-PRODUCT.md](../../infrastructure/ADDING-A-PRODUCT.md): chart pinned in
[registry.yaml](../../infrastructure/registry.yaml), vendored into
[charts/kagent](../../infrastructure/charts/kagent), images tracked/mirrored in
[images/kagent/images.yaml](../../infrastructure/images/kagent/images.yaml), and
a per-env values overlay
([environments/kind/kagent/values.yaml](../../infrastructure/environments/kind/kagent/values.yaml)).
CRDs ship as a separate chart
([charts/kagent-crds](../../infrastructure/charts/kagent-crds),
`api.kagent.dev/v1alpha3`) installed at sync-wave `0`, ahead of the controller.

The chart carries one local patch
([chart-patches/kagent/0001](../../infrastructure/chart-patches/kagent/0001-toolserver-release-namespace.patch)):
the two agent-facing RemoteMCPServers render into `kagent` (where Agents resolve
their tool references) instead of the controller namespace. All other
environment-specific
behaviour (namespaces, external DB, SSO) is expressed through the values overlay
and raw manifests under
[environments/kind/kagent/](../../infrastructure/environments/kind/kagent).

---

## Architecture: control plane vs. workloads

kagent is split across **two namespaces**, both managed by Argo CD under the
single per-env `kind` AppProject (kagent is not blast-radius-isolated the way
Keycloak is, so it uses no scoped tenant project).

```
                         Argo CD (app-of-applicationsets)
                 ┌───────────────────┴──────────────────────────┐
         kind-kagent ApplicationSet                    kind-substrate ApplicationSet
     CONTROL PLANE (kagent-system)               WORKLOADS (kagent)                  SUBSTRATE (ate-system)
     ┌──────────────────────────────┐    ┌─────────────────────────────────┐   ┌──────────────────────────┐
     │ kagent-controller ───────────┼─┐  │ Agent CRs → compiled revisions   │   │ ate-api-server (+ DB)     │
     │ kagent-ui / oauth2-proxy     │ │  │ Harness `kagent` (runtime policy)│   │ atenet router / egress    │
     │ kagent-tools (MCP server)    │ │  │ WorkerPool `kagent-default` ─────┼──▶│ ate-controller, atelet    │
     │ CNPG `kagent-db` (2 replicas)│ │  │   worker pods = actor sandboxes  │   │ pod-cert signer, IdP      │
     │  logins via db-setup Job     │ │  │ ModelConfig, RemoteMCPServers    │   └──────────────────────────┘
     │ HTTPRoute kagent.kind.karchistrate.test       │ └─▶│ builtin-prompts, model API keys  │          ▲ mTLS (SPIFFE)
     └──────────────────────────────┘    └─────────────────────────────────┘          │
              └───────────────── substrate API (actor templates, actors, ingress) ─────┘
```

### 1. Control plane — `kagent-system`

The chart's `namespaceOverride: kagent-system` places all control-plane resources
here:

- **kagent-controller** — watches `kagent`, `kagent-system` and the agent
  namespaces (`global.watchNamespaces`, see [§3](#3-agent-namespaces--application-owned-runtime-adr-0008)),
  compiles Agents and drives substrate through its
  API with a **pod certificate** (`controller.substrateClientCertificate`:
  SPIFFE `spiffe://cluster.local/ns/kagent-system/sa/kagent-controller`, a
  substrate bootstrap owner and the only allowed actor-ingress client). The
  namespace carries `ate.dev/api-access=true`. Runs in `trusted-proxy` auth mode.
- **kagent-ui** — the web console (`kagent-ui:8080`).
- **kagent-tools** — the bundled MCP tool server (subchart).
- **oauth2-proxy** — Keycloak SSO frontend (subchart,
  `oauth2-proxy.namespaceOverride: kagent-system`).
- **CNPG `kagent-db` Cluster**, the `kagent-db-setup` Sync-hook Job and the
  ESO-rendered `kagent-postgres-owner` / `kagent-postgres-readwrite` Secrets.
- **HTTPRoutes** (`kagent.kind.karchistrate.test`, HTTP→HTTPS redirect).

### 2. Workloads — `kagent`

The user-facing agent surface:

- **Harness `kagent`** ([runtime/harness.yaml](../../infrastructure/environments/kind/kagent/manifests/runtime/harness.yaml))
  — the platform-managed runtime policy: Go ADK runtime, the `kagent-default`
  WorkerPool and the snapshot prefix (`gs://<bucket>/kagent/`). Agents only
  reference it (`spec.harnessRef`).
- **WorkerPool `kagent-default`** ([runtime/worker-pool.yaml](../../infrastructure/environments/kind/kagent/manifests/runtime/worker-pool.yaml))
  — kagent's substrate capacity (gVisor workers). Product-owned because the
  chart would render it into `kagent-system` and a Harness may only reference a
  pool in its own namespace.
- **Agents** — none are built in any more (1.0 removed the bundled agent
  charts). Tiers ship their own, e.g. the opensearch tier's
  `opensearch-rag-agent` ([kagent-rag.yaml](../../infrastructure/environments/kind/opensearch/manifests/kagent-rag.yaml)).
- **ModelConfigs** ([models](#models)): `default-model-config` for Agents in `kagent`, and `shared-default`, `shared-anthropic` and
  `shared-openai` with `allowedNamespaces.from: All`, for Agents in agent namespaces (§3).
- **RemoteMCPServers** (`kagent-tool-server`, `kagent-api`, tier-owned ones), the **builtin-prompts** ConfigMap, and the ExternalSecrets
  `kagent-anthropic` and `kagent-openai`.

### 3. Agent namespaces — application-owned runtime ([ADR 0008](../../docs/adr/0008-kagent-agents-in-application-namespaces.md))

An application can run its Agents in its own namespace (= its own Substrate
atespace) instead of `kagent`. kagent has no wildcard or label-selector watch,
and an empty `global.watchNamespaces` means cluster-wide Secret writes, so the
**platform** lists each agent namespace explicitly. Adding one is three edits
in one PR (a missing namespace fails the controller sync):

1. the Namespace, labelled `platform.karchistrate.dev/agent-namespace=true`, in
   [prereq/namespaces.yaml](../../infrastructure/environments/kind/kagent/manifests/prereq/namespaces.yaml)
   (the chart renders kagent's Roles into it);
2. the name in `global.watchNamespaces` ([values.yaml](../../infrastructure/environments/kind/kagent/values.yaml));
3. a Substrate grant `{atespace: <ns>, allowedNamespaces: [kagent]}` in
   [substrate-values.yaml](../../infrastructure/environments/kind/substrate/substrate-values.yaml)
   `credentialProvider.namespacePolicies`, so the egress gateway injects the
   shared API key of the model.

If the application puts its own MCP server behind agentgateway for its agents
(actor JWTs, next sections), label the namespace
`platform.karchistrate.dev/substrate-trust-bundle=true` as well. trust-manager then
copies `substrate-ca-bundle` into it, and the application's `AgentgatewayBackend`
for `idp.ate-system.svc` verifies the key set's TLS with it. An agent that only
*calls* a platform MCP server doesn't need the label; the platform lists its
atespace on that server's route instead (Agent Registry: agentregistry README §7).

If its agents call an outside site with a credential, the application keeps the
Secret in its own namespace and references it from an `EgressPolicy`
(`authentication.secretKeyRef`). The platform then grants two more things, for
that one Secret:

- the namespace itself in the grant of edit 3:
  `{atespace: <ns>, allowedNamespaces: [kagent, <ns>]}`;
- a Role `k8s-credential-provider-secret-reader` with `resourceNames: [<secret>]`
  and its RoleBinding, in
  [credential-provider-rbac-kagent.yaml](../../infrastructure/environments/kind/substrate/manifests/credential-provider-rbac-kagent.yaml).

Without `resourceNames`, a policy in that namespace could send out any of its
Secrets. First one: karchistrate-workloads `examples/06-egress-and-secrets`, which
also tests both grants.

**A tenant's agent namespace** ([ADR 0014](../../docs/adr/0014-workload-tenancy-and-delivery-contract.md)) needs none of these
edits: `runs: [agents]` in the tenant document does all of it, and the platform creates the `WorkerPool`, named `agents`, because
whoever may write one can take over a node. What follows is for the examples, until they are a tenant too (Step E.9).

The **application** then owns everything inside the namespace and syncs it
with its own Argo CD Application: a `Harness` (snapshot location
`gs://ate-snapshots/<ns>/`), a `WorkerPool` with its worker ServiceAccount and
the `kagent.dev/worker-pool-name/-namespace` labels, and its Agents, which
reference `modelConfig: {name: shared-default, namespace: kagent}` ([models](#models)). Teardown
deletes the application's kagent sessions first (`SessionService.DeleteSession`
as their owner; for a Keycloak user,
[`scripts/kagent/sessions-as.sh`](../../scripts/kagent/sessions-as.sh)
`<user> delete [<ns>/<agent>]`), then its objects: the worker pod goes at once, and kagent's
runtime-revision GC deletes the actor templates and golden tags once no Agent
or session references them. A session left behind keeps its suspended actor,
template and tag until `config.sessions.idleTtl` (3 days on kind). The
namespace and its empty atespace stay. Today's agent namespaces:
`ex-01-hello-agent`, `ex-02-mcp-actor-jwt`, `ex-03-per-user-tools`,
`ex-04-registry`, `ex-05-edge-exposure`, `ex-06-egress-and-secrets`,
`ex-07-ambient-agent` and `ex-08-approval-gate`
(karchistrate-workloads examples, kind only; the `kind` AppProject lists `ex-*`
so the chart can render its Roles there). Step 1.4b
generates them from tenant grants.

Consequences to know:

- The chart also renders `kagent-tools-cluster-admin-role` (all verbs on all
  namespaced kinds) into every watched namespace, as it does for `kagent`.
  The bundled tools MCP server can act inside agent namespaces. So anything that must be
  safe from other agents, such as a workflow that waits for a person's approval, belongs
  in a namespace that kagent doesn't watch
  ([ADR 0011](../../docs/adr/0011-approval-gates-for-application-workflows.md)).
- kagent 1.0's user authorizer is the default `NoopAuthorizer`: any caller
  that passes SSO (`kagent-user`) may invoke any Agent in any watched
  namespace. Restricting that is Pattern B below. A machine that should start
  one Agent gets its own route instead of `kagent-user`
  ([below](#machine-callers-one-agent-one-client)).
- Every agent namespace shares the one key of each model provider; per-actor budgets come with
  agentgateway-routed models (Phase 3).

### The namespace-split refinement (a deliberate divergence)

[ADDING-A-PRODUCT.md](../../infrastructure/ADDING-A-PRODUCT.md) says control-plane
resources go in `<product>-system` and **workloads** (custom resources, agents,
MCP servers) go in the unsuffixed `<product>`. The **database** and **oauth2-proxy**
are control-plane infrastructure (they back the controller and front the UI), not
user workloads — so they belong in `kagent-system`. This also removes three
cross-namespace faults that arise if they sit in `kagent`:

1. the controller (in `kagent-system`) reading its DB connection Secrets;
2. oauth2-proxy mounting the parent-chart `kagent-oauth2-proxy-templates`
   ConfigMap (rendered into `kagent-system` via `namespaceOverride`);
3. oauth2-proxy's unqualified `UPSTREAM_URL=http://kagent-ui:8080`, which only
   resolves in the UI's namespace.

`kagent` stays reserved for the agents and MCP servers the controller manages.

---

## Database (dedicated CloudNativePG; kagent 1.0 identities)

kagent 1.0 neither deploys nor initialises PostgreSQL. It connects with **two
logins**, each assuming a NOLOGIN role after connecting, in schema `kagent`:

| Login | Role | Used for | Secret (kagent-system) |
| --- | --- | --- | --- |
| `kagent_owner_user` | `kagent_owner` | migrations at controller start | `kagent-postgres-owner` (`ownerConnectionString`) |
| `kagent_readwrite_user` | `kagent_readwrite` | every runtime query | `kagent-postgres-readwrite` (`readWriteConnectionString`) |

- **Cluster** — `kagent-db` (shared `cloudnative-pg-cluster` chart, 2 instances,
  [db-cluster-values.yaml](../../infrastructure/environments/kind/kagent/db-cluster-values.yaml)),
  reconciled by the shared CNPG operator (postgres tier), wave `1`.
- **Identities** — the `kagent-db-setup` **Sync-hook Job** (wave `2`,
  [products/kagent/db-setup](../../infrastructure/products/kagent/db-setup)) runs
  kagent's **vendored upstream** `setup.sql` with the CNPG superuser — exactly
  upstream's "Preparing your own database" procedure. Idempotent; it re-applies
  the passwords each sync, so rotating them in the vault converges.
- **Passwords** — kind: generated once into `kagent-local-vault`
  (`kagent-db-owner-password`, `kagent-db-readwrite-password`); dev/prod: AWS SM
  `karchistrate-<env>/kagent` (`KAGENT_DB_OWNER_PASSWORD`, `KAGENT_DB_READWRITE_PASSWORD`).
  ESO templates the connection strings (`sslmode=require`; no role in the URL).
- **Separate from substrate's database** on purpose (decoupled products) — the
  dev CLI (`kagent install`) shares one database between the two.

## SSO (Keycloak OIDC via bundled oauth2-proxy)

kagent authenticates users through the shared Keycloak `platform` realm (the same
issuer Argo CD uses), using the chart's bundled **oauth2-proxy** subchart.

- **oauth2-proxy** (`kagent-system`) validates the Keycloak login and forwards
  two tokens: the ID token on `Authorization`, and the access token on
  `X-Forwarded-Access-Token` (`pass-access-token`), which is the one that counts for
  the API; the **controller** runs in
  `controller.auth.mode: trusted-proxy`, which **decodes that JWT without
  verifying its signature or expiry**.
- **Who may sign in** — only users with realm role `kagent-user` (group
  `kagent-users`, in the realm import). oauth2-proxy requests
  `openid profile email microprofile-jwt` (realm roles arrive in `groups`) and
  sets `allowed-group: kagent-user`. `cookie-refresh: 4m` renews both tokens in
  time (they live 5 minutes), so a session goes on without a new sign-in.
- **Controller API behind agentgateway** — oauth2-proxy sends `/api/` to the
  agentgateway East/West Gateway instead of the UI nginx. agentgateway reads
  the access token from `X-Forwarded-Access-Token`, verifies it with the audience
  `agentgateway`, requires `kagent-user` (all in the route's `AgentgatewayPolicy`,
  which replaces the Gateway-level one), strips `X-Agent-Name`/`X-User-Id`, hands the
  verified token on in `Authorization` (backend auth `passthrough` — `jwtAuthentication`
  strips it, and without it every call fails as `invalid credentials`), then forwards
  to `kagent-controller:8083`
  ([controller-gateway.yaml](../../infrastructure/environments/kind/kagent/manifests/controller-gateway.yaml)).
- **NetworkPolicies** ([networking.yaml](../../infrastructure/environments/kind/kagent/manifests/networking.yaml)) —
  the UI accepts traffic only from oauth2-proxy; the controller only from
  agentgateway, the UI (server-side calls) and substrate's egress gateway
  (`ate-system/atenet-egress` — every actor connection, i.e. every agent, leaves
  through it). Agents (with substrate-injected actor JWTs) and the UI reach the
  controller directly; that is the remaining trust boundary until upstream
  support below.
- **Client** — kagent **owns its own** confidential `kagent` client as a
  [`KeycloakOIDCClient` CR](../../infrastructure/environments/kind/kagent/manifests/keycloak-client.yaml)
  delivered by the kagent tier (into the `keycloak` namespace, where the
  Keycloak CR + its secretRef must live), **not** embedded in the keycloak realm
  import. `metadata.name` is the clientId.
- **Secrets (ESO, one source of truth)** — the client secret and oauth2-proxy
  cookie secret are generated once into the kagent vault (`kagent-local-vault`,
  seeded by [deploy-kagent.sh](../../scripts/bootstrap/deploy-kagent.sh)) and
  fanned out by two ExternalSecrets: `kagent-oauth2-proxy` in `kagent-system`
  (oauth2-proxy `config.existingSecret`) and `kagent-oidc-client` in `keycloak`
  (the CRD's `auth.secretRef`). Both read the **same** vault entry, so client
  secrets always match. Swap the SecretStore to a real vault in dev/prod.
- **Issuer / DNS** — `https://iam.kind.karchistrate.test/realms/platform`, resolved in-cluster by
  the CoreDNS `iam.kind.karchistrate.test` rewrite (wired by
  [deploy-kgateway.sh](../../kind/scripts/deploy-kgateway.sh)); oauth2-proxy verifies the gateway's
  Let's Encrypt or local-CA certificate (no `ssl-insecure-skip-verify`; the local CA comes from the
  trust-manager Bundle `kind-gateway-ca` via `SSL_CERT_DIR`).
- **Exposure** — [networking.yaml](../../infrastructure/environments/kind/kagent/manifests/networking.yaml)
  publishes `https://kagent.kind.karchistrate.test` at the shared kgateway and 301-redirects HTTP
  to HTTPS; the route lives in `kagent-system` (same namespace as the oauth2-proxy
  Service, so no ReferenceGrant is needed).

> **LOCAL DEV ONLY:** the vault (`kagent-local-vault`) is a mock in-cluster
> Secret and the generated client/cookie secrets never leave the cluster. In
> dev/prod, point the ESO SecretStore at a real vault (Azure Key Vault / AWS SM)
> — the ExternalSecrets and consumers stay unchanged.

> **TODO — adopt upstream controller-side JWT validation.** kagent (1.0.0)
> offers only `insecure` and `trusted-proxy` auth modes for **users**, so the
> controller never verifies a user's token; agentgateway + NetworkPolicies
> compensate. (Agents' actor JWTs are verified, by the runtime authenticator
> against `actorJwtIssuer`.) When kagent
> ships a mode that validates JWTs against the issuer/JWKS (signature, expiry,
> audience), switch `config.server.auth.mode` to it, then reconsider the
> agentgateway hop (`controller-gateway.yaml`, the oauth2-proxy `/api/` upstream)
> and relax the controller NetworkPolicy. Track kagent's
> `docs/architecture/oidc-proxy-authentication.md` and release notes.

### Secret management: how prod-like is this?

The ESO wiring here is the **production pattern**, not a local-only shortcut —
moving to AKS (or EKS) is a **provider swap**, not a redesign.

**Portable as-is (the prod-like parts):**

- `ExternalSecret` → k8s `Secret` → consumer (`oauth2-proxy.config.existingSecret`,
  `KeycloakOIDCClient.auth.secretRef`).
- **One source of truth** fanned out to two namespaces so the values can't drift.
- **Pull + refresh** (`refreshInterval: 15m`); rotation is just updating the
  backing entry.

To run on AKS you change **only the `SecretStore.provider`** from `kubernetes` to
`azurekv`, and the `remoteRef.key`/`property` from mock-Secret keys to Key Vault
secret names. The `ExternalSecret`s, materialized Secrets, oauth2-proxy, and the
CRD are untouched — so it is equivalent to **Azure Key Vault surfaced into AKS
via ESO**.

**Still local-only (the honest gaps vs. prod):**

1. **Backing store is a mock.** Today it's the ESO Kubernetes provider reading
   the in-cluster `kagent-local-vault` Secret; in prod that becomes real Azure
   Key Vault. That Secret is the only non-prod object.
2. **Vault auth differs.** The mock authenticates with a k8s ServiceAccount +
   RBAC; AKV would use **Azure Workload Identity / managed identity** (federated)
   — a real trust boundary the mock doesn't have.
3. **Secret origin differs.** In kind, `deploy-kagent.sh` *generates* the secret
   and seeds the mock vault. In prod the value is provisioned **into AKV** by
   IaC/pipeline and ESO only reads it — the generate-and-seed step is the local
   convenience.

> Note on terminology: this is **ESO** (pull-based, materializes k8s Secrets).
> If "mirrored to AKS" means the **Azure Key Vault Provider for Secrets Store CSI
> Driver**, that's a different mechanism with the same AKV→Secret outcome; this
> repo standardizes on ESO, so the AKS path is "ESO + `azurekv` provider".

---

## Per-agent identity for MCP tools behind agentgateway (Actor JWTs)

MCP servers behind the agentgateway East/West Gateway require a JWT on every
request. kagent 1.0 agents send **their own identity**. Each executing agent is a
substrate actor, and substrate mints a short-lived **Actor JWT** for it
(`iss=https://idp.ate-system.svc`, `sub=actor/kagent/<actor>`). Opt in per
server:

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: RemoteMCPServer
spec:
  url: http://agentgateway.agentgateway.svc.cluster.local:8080/mcp/actors/<route>
  actorJwt:
    audiences: [<service audience>]   # e.g. opensearch
    expirationSeconds: 900            # 300-3600
```

- Substrate's egress gateway injects and refreshes `Authorization: Bearer`. The
  runtime holds only a placeholder, and no secret or shared service account
  exists.
- The relying route must trust substrate's issuer. The opensearch tier's
  `/mcp/actors/*` route (`opensearch-mcp-actors`) and the agentregistry tier's
  (`agentregistry-mcp-actors`, audience `agentregistry`,
  [platforms/agentregistry §7](../agentregistry/README.md#7-kagent-and-agent-substrate))
  accept only substrate tokens for the `kagent` atespace, plus the agent
  namespaces that agentregistry §7 lists. An application serves
  its own atespace the same way, from its own namespace: karchistrate-workloads
  `examples/02-mcp-actor-jwt` is the pattern to copy. See
  [platforms/substrate §4.1](../substrate/README.md#41-per-agent-identity-actor-jwts-for-downstream-services).
- `actorJwt` disables controller-side tool discovery: the runtime discovers
  tools with its own identity, so these servers show no catalog in the UI.
- All actorJwt RemoteMCPServers **one Agent uses** on the same origin
  (`agentgateway:8080`) must use **identical** `actorJwt` settings, because
  substrate injects one token per origin and header (kagent checks each
  Agent's egress grant). Servers with different audiences (`opensearch`,
  `agentregistry`) therefore belong to different Agents, or all get the same
  audience list.
- It replaces the 0.x-era `kagent-agentgateway-egress` proxy (a shared
  `service-account-kagent` Keycloak identity), which has been removed. The
  `kagent` Keycloak client is browser-SSO only (STANDARD).
- The alternative is `tokenPassthrough: true` (Pattern A in the next section):
  the tool then receives the **calling user's** token instead. The two are
  mutually exclusive per server.

## Users, agents and tools: who may do what

How identities flow, verified against the kagent 1.0.0 source:

- **The user's token stops being an *authentication* identity at the
  controller**, which records the user's `sub` as the Session owner. It still
  **travels to the runtime**. On every user request the controller sets
  `Authorization: Bearer <user token>` and `X-User-Id` on the A2A call to the
  agent (trusted-proxy `UpstreamAuth` → `ForwardCredential`), through
  Substrate's router, which authenticates only the controller.
- **Tools see the agent, not the user**, for `actorJwt` servers (all of the
  platform's today). They see the user only for `tokenPassthrough` servers.
- **No per-user authorization in kagent.** `cmd/controller` passes no
  `Authorizer`, so kagent uses `NoopAuthorizer`: every `kagent-user` can list
  and start every Agent. The only per-user rule is Session ownership (and
  explicit shares). agentgateway can't fill the gap, because
  `SessionService/CreateSession` names the Agent in the gRPC/Connect body,
  not the path.
- **Consequence:** an actor-identity agent's downstream access is available to
  every `kagent-user`. Keep such agents to what all of them may do.

**Pattern A — one agent, each user's own permissions.** kagent passes the user's token on to
agentgateway, which exchanges it. Point a `RemoteMCPServer` at the Keycloak route:

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: RemoteMCPServer
metadata:
  name: opensearch-obo
  namespace: kagent
  labels:
    kagent.dev/discovery: disabled   # the controller has no caller token
spec:
  description: OpenSearch MCP as the calling user
  url: http://agentgateway.agentgateway.svc.cluster.local:8080/mcp/opensearch
  protocol: STREAMABLE_HTTP
  tokenPassthrough: true
```

agentgateway's route policy, a `backend.mcp.authorization` tool policy on
`jwt.groups`, and OpenSearch's role mapping then authorize the **user**.

- Go runtime only: the `kagent` Harness (`golang-adk`). The Claude and Codex
  harnesses reject it.
- An agent can't mix it with servers on the same origin that don't opt in, so
  a passthrough agent can't also use the `actorJwt` routes on
  `agentgateway:8080`.
- **Only agentgateway takes the user's token** (`aud=agentgateway`). For OpenSearch, the gateway
  exchanges it at Keycloak for one with `aud=opensearch` and only the user's OpenSearch roles
  ([ADR 0020](../../docs/adr/0020-tokens-only-for-their-service.md)). kagent 1.0 itself can't exchange
  tokens. OpenSearch sees the user, and not that an agent asked for them
  ([IDENTITIES.md §7.6](../../infrastructure/IDENTITIES.md#user-token-passthrough-is-not-oauth-obo)).
- Requests without a user token fail, tools are discovered on first use, and
  a turn that outlives the 5-minute token gets 401s.
- The user's token is used inside the sandbox, so a prompt-injected agent can
  act as the user **at agentgateway** until the token expires, and nowhere else.
- **Verified on kind** with the example `kagent/opensearch-obo-agent`
  ([kagent-rag.yaml](../../infrastructure/environments/kind/opensearch/manifests/kagent-rag.yaml)):
  admins and `opensearch-rag-readers` members got cited answers, and a
  `kagent-users`-only user got 403 on the MCP routes. Test any agent as a
  given user with `scripts/kagent/invoke-agent-as.sh <ns>/<agent> <user> "<question>"`.

**Pattern B — different agents for different users.** Put each audience's
agents in their own namespace (= atespace) and authorize each namespace's
actors at agentgateway. Restricting **who may start** them needs either:

- a **custom kagent `Authorizer`** (design EP-1270): it receives the user's
  JWT claims (`groups`) and is consulted for `list`/`get Agent` and, on
  Session creation, `create Session` with the Agent's namespace. It requires a
  custom controller build, because `cmd/controller` passes only an
  `Authenticator` and its authenticator lives in an `internal` package. Then
  mirror the image and override the controller image in the kagent values; or
- **one kagent installation per audience** (its own oauth2-proxy
  `allowed-group`, Keycloak client and database).

Full walkthrough, caveats and an authorizer sketch:
[infrastructure/IDENTITIES.md §7.6](../../infrastructure/IDENTITIES.md#76-per-user-access-to-agents-and-tools-in-practice).

### Agents that people reach from outside

An application can publish one of its Agents on the edge gateway without giving
the callers `kagent-user`, the role that opens every Agent. The work is split
([edge-agents.yaml](../../infrastructure/environments/kind/kagent/manifests/edge-agents.yaml),
kind only, ApplicationSet element `kind-kagent-edge-agents`):

- **The platform owns the hop to the controller**: an agentgateway route for
  exactly `POST /agents/<namespace>/<agent>`, kagent's A2A endpoint. Its policy
  requires the application's audience and realm role, limits the rate and passes
  the verified token on. A ReferenceGrant to `kagent-controller` would let the
  application route to every Agent.
- **The platform grants two references**: the application's `GatewayExtension` to
  Keycloak's keys, and its edge route to the `agentgateway` Service.
- **The application owns the edge**: hostname, route, JWT and role policy in its
  own namespace (AUTH.md §3.7, §3.10).

The agent card (`.../.well-known/agent-card.json`) isn't published: it advertises
the controller's own address. Example: karchistrate-workloads
`examples/05-edge-exposure`.

### Machine callers: one Agent, one client

A service that starts an Agent (an event, a pipeline) must not get `kagent-user`:
that role opens every Agent. It gets a **platform-owned route to one Agent**
([agent-callers.yaml](../../infrastructure/environments/kind/kagent/manifests/agent-callers.yaml),
kind only, ApplicationSet element `kind-kagent-agent-callers`):

- **The path names the Agent.** kagent's A2A endpoint is
  `POST /agents/<namespace>/<agent>`. Unlike the gRPC/Connect API behind `/api`,
  it lets agentgateway see which Agent a call is for. kagent refuses a body that
  names another Agent, and a conversation that belongs to one.
- **The policy admits one Keycloak client** (`jwt.azp`), a client-credentials client
  without realm roles.
- **A rate limit bounds the cost.** It counts requests per gateway replica, in memory.
- **The caller sends a stable `messageId`.** kagent keys a new conversation by caller,
  Agent and message id: a repeated send returns the first run's task, also after a
  restart, until the session has expired. After that it is refused. So a retry never pays twice.
- **The platform owns the route,** not the application. A ReferenceGrant to
  `kagent-controller` would let the application route to every Agent.
- **A schedule uses the same route:** the application raises an event on a schedule
  (07-ambient-agent has an Argo Events calendar). kagent's own schedules
  (`ScheduledRunService`, "Schedules" in the UI) are for people. They run inside the
  controller, past this rate limit, and go on after their creator has lost
  `kagent-user`. Only the creator can see or delete them, and Argo CD can't.
- **Its sessions belong to the client's service account.** Delete them with a token of
  that client: `AGENT_USER_TOKEN=... scripts/kagent/sessions-as.sh <client id> delete`.

To add one: a route and a policy in that file, named `agent-caller-<namespace>`.
First user: karchistrate-workloads `examples/07-ambient-agent`.

The kagent vault's `OPENAI_API_KEY` is also read by the agentgateway tier for
its OpenAI LLM-egress route (RoleBinding `external-secrets-secret-reader-agentgateway`).

---

## Argo CD delivery: ApplicationSet + sync waves

kagent is a static ApplicationSet reconciled by the self-managed
`kind-applicationsets` root. Every element uses the privileged `kind` AppProject;
the `kagent` and `kagent-system` namespaces are whitelisted in
[environments/kind/bootstrap/values.yaml](../../infrastructure/environments/kind/bootstrap/values.yaml)
`project.destinationNamespaces`.

### Sync-wave ordering (RollingSync)

```
-2  prereq (namespaces kagent-system + kagent, Argo CD controller RBAC)   [kagent-system]
 0  CRDs (kagent-crds chart, api.kagent.dev/v1alpha3)                    [kagent-system]
 0  storage (kagent-db local PVs)                                         [kagent]
 0  secrets (model API keys, oauth2 SSO, DB logins — ESO)                 [kagent + kagent-system]
 0  modelconfig, builtin-prompts, keycloak-client                         [kagent / keycloak]
 1  database (CNPG Cluster kagent-db, 2 replicas)                         [kagent-system]
 2  db-setup (Sync-hook Job: owner/readwrite logins, roles, schema)       [kagent-system]
 3  controller/UI/tools/oauth2-proxy (kagent chart)                       [kagent-system + kagent]
 3  runtime (Harness + substrate WorkerPool)                              [kagent]
 3  networking, controller-gateway, edge-agents, agent-callers (kind)     [kagent-system / kagent]
```

RollingSync gates the controller (wave 3) behind the DB identities (wave 2) and
the wave-0 ExternalSecrets. **Cross-tier**: the controller needs the substrate
API and actor-JWT issuer at startup, and the WorkerPool needs substrate's CRDs —
RollingSync cannot order across ApplicationSets, so those elements retry with
backoff until the `substrate` tier is Healthy (kagent names it in its
`requires`). The opensearch tier's Agent likewise waits for the
Harness.

### Migrating an existing 0.9 install

kagent 1.0 moved to a **new API group** (`kagent.dev/v1alpha2` →
`api.kagent.dev/v1alpha3`) with no conversion and a new database schema, and
removed deployment-backed agents, kmcp, the built-in agent charts, querydoc and
grafana-mcp. Upstream ships no migration path, so the upgrade is a **re-install**:

1. Export anything worth keeping (`kubectl get agents.kagent.dev,modelconfigs.kagent.dev,remotemcpservers.kagent.dev -A -o yaml`).
2. Sync the new tier: the old `kagent.dev` CRDs are pruned with the 0.9
   kagent-crds release (which deletes their CRs) and the new ones installed.
3. Start from a **fresh `kagent-db`** (0.9's single-app-user schema is not
   migrated; on kind the recreate wipes it; on EKS drop/recreate the CNPG
   cluster or its database).
4. Re-express agents as v1alpha3 `Agent`s (template + `harnessRef: kagent`).

## Images

Tracked/mirrored in
[images/kagent/images.yaml](../../infrastructure/images/kagent/images.yaml)
(mirrored to `ghcr.io/karchistrate/images/<name>:<tag>`; the values files reference
the mirror). Image-pull auth is node-level (kubelet `config.json`), so no
`imagePullSecrets` are used.

| Image | Role | Tag / pin |
| --- | --- | --- |
| `kagent-controller` | controller | 1.0.0 |
| `kagent-ui` | web console | 1.0.0 |
| `kagent-tools` | MCP tool server | 0.3.0 |
| `oauth2-proxy` | SSO proxy (subchart appVersion) | v7.15.6 |
| `golang-adk` | **actor** image — Go ADK harness (`kagent`) | 1.0.0 @ digest |
| `kagent-claude-harness` | **actor** image — Claude harness | 1.0.0 @ digest |
| `kagent-codex-harness` | **actor** image — Codex harness | 1.0.0 @ digest |

Actor images are digest-pinned (`config.harnessImages`) and pulled by
substrate's **atelet**, not the kubelet: dev/prod use the ECR mirror (atelet's
ECR credential provider); kind keeps upstream's public digest-pinned refs
because kind nodes have no credential-provider plugin. The worker image
(`ateworker-gvisor`) is tracked by the substrate tier. The `kagent-db` CNPG
cluster and the db-setup Job reuse the mirrored `postgresql:18.4` image.

---

## Local access

Add a hosts entry:

```
127.0.0.1   kagent.kind.karchistrate.test
```

- kagent UI: `https://kagent.kind.karchistrate.test` — log in via Keycloak (`platform` realm).

### Models

Which provider and models the agents use is a setting ([ADR 0013](../../docs/adr/0013-installation-settings-and-product-dependencies.md), decision 11).
The defaults are in [`infrastructure/environments/values.yaml`](../../infrastructure/environments/values.yaml): Claude, with `claude-opus-5-6`.

- **`default-model-config` and `shared-default`** have the provider of `models.default`. An Agent in `kagent` uses the first, and one in another namespace
  the second. Use them unless the agent needs one particular provider.
- **`shared-anthropic` and `shared-openai`** always have theirs.

To change the provider, write it into your settings file and run `deploy-argo-cd.sh`. New conversations of the agents that follow the
default use the other model. A conversation that exists keeps the one that it began with:

```yaml
global: {settings: {models: {default: openai}}}
```

Claude has prompt caching and `maxTokens: 32000`, because its thinking counts too. kagent 1.0.0 has four limits with
Claude. The code of 1.1.1 has them too, so that upgrade doesn't solve them:

- It doesn't send Claude's thinking back after a tool call. The API accepts that with `claude-opus-5-6`, but the model loses its thoughts between the calls of
  a turn (kagent-dev/kagent#4111).
- It sends Claude's earlier text answers back as messages of the user. Only an answer with a tool call keeps its sender. So in a conversation of several
  turns, Claude can take its own words for the user's (kagent-dev/kagent#3026, closed without a fix).
- It reports an answer that was cut off at `maxTokens` as complete (kagent-dev/kagent#2895).
- Anthropic's safeguards can refuse a request, for example a command that searches for credentials (`stop_reason: refusal`). kagent doesn't know this
  reason: the turn is `COMPLETED`, with an empty answer and no error. Example 06 in karchistrate-workloads skips one check because of this, until it is solved.

The API keys are **out-of-band** secrets that Argo CD can't hold in Git. Export
them before bootstrap so the seeder script populates the local backing vault. Each is optional, and the script says what doesn't work without it:

```bash
export ANTHROPIC_API_KEY=sk-ant-...
export OPENAI_API_KEY=sk-...
scripts/bootstrap/deploy-kagent.sh kind   # seeds kagent-local-vault (optional; deploy-argo-cd.sh also does this)
```

The wave-0 ExternalSecrets `kagent-anthropic` and `kagent-openai` then materialise the Secrets for the
controller and Agent workloads. Without a key, kagent starts all the same: the Secret has a placeholder, and only the calls to that provider fail.

---

## Layout

```
infrastructure/
├── charts/kagent/                                        # vendored chart (1.0.0)
├── charts/kagent-crds/                                   # CRDs chart (wave 0)
├── images/kagent/images.yaml                             # image mirror inventory
├── environments/kind/kagent/
│   ├── values.yaml                                       # chart overlay: namespaces, external DB, SSO
│   ├── db-cluster-values.yaml                            # dedicated CNPG cluster (2 replicas)
│   ├── TODO.md                                           # status + follow-ups
│   └── manifests/
│       ├── prereq/namespaces.yaml                        # wave -3: kagent-system + kagent
│       ├── prereq/argocd-rbac.yaml                       # wave -2: controller RBAC per ns
│       ├── external-secrets.yaml                         # ESO SecretStore + the models' API keys
│       ├── modelconfig.yaml                              # ModelConfigs shared-anthropic, shared-openai
│       ├── modelconfig-default-<provider>.yaml           # default-model-config, shared-default: one file is deployed
│       ├── builtin-prompts.yaml                          # prompts ConfigMap
│       ├── db-setup/                                     # overlay: DB identities Sync-hook Job
│       ├── runtime/                                      # Harness + substrate WorkerPool
│       ├── keycloak-client.yaml                          # kagent-owned KeycloakOIDCClient (→ keycloak ns)
│       ├── agent-callers.yaml                            # routes for machine callers, one Agent each
│       ├── storage.yaml                                  # kagent-db local PVs
│       └── networking.yaml                               # HTTPRoute kagent.kind.karchistrate.test + HTTP→HTTPS
├── products/kagent/db-setup/                             # Job + vendored upstream setup.sql
├── environments/kind/appsets/kind-kagent.yaml    # the kagent tier
└── environments/kind/keycloak/manifests/realm-import.yaml # argocd OIDC client (kagent owns its own, see kagent manifests)
scripts/bootstrap/deploy-kagent.sh                        # standalone vault seeder (model API keys, OIDC, DB passwords)
```

## Deploy

kagent ships with the environment's normal bootstrap. For kagent and only what it
needs: `kind/scripts/quickstart.sh up kagent`.

```bash
export ANTHROPIC_API_KEY=sk-ant-... OPENAI_API_KEY=sk-...   # each is optional
scripts/bootstrap/deploy-argo-cd.sh kind    # one-time; then GitOps takes over
```

Then push + sync (or wait for auto-sync). Verify:

```bash
kubectl -n argocd get applications | grep kagent
kubectl -n kagent-system get deploy kagent-controller kagent-ui kagent-oauth2-proxy
kubectl -n kagent-system get cluster kagent-db
kubectl -n kagent get agents.api.kagent.dev,harnesses,workerpools,remotemcpservers.api.kagent.dev,modelconfigs.api.kagent.dev
```

## Operations / gotchas

- **Session and actor lifecycle:** every kagent session runs as one Substrate
  actor (`session-<id>` in the Agent's namespace = atespace). kagent suspends
  it (snapshot, worker released) as soon as each turn settles, and resumes it
  on the next message. Sessions idle longer than `config.sessions.idleTtl`
  are deleted together with their actor: **3 days** here (`259200s` in
  every env's `kagent/values.yaml`; chart default 7 days, `0s` disables),
  checked every minute. Deleting a session in the UI or API deletes its actor
  too; avoid `kubectl ate delete actor`, which leaves the session dangling.
- **Upgrades:** bump the chart pin in [registry.yaml](../../infrastructure/registry.yaml),
  re-vendor with `scripts/staging/mirror-charts.sh kagent`, and bump the image
  tags in [images/kagent/images.yaml](../../infrastructure/images/kagent/images.yaml)
  together (image ↔ values coupling), re-vendor `products/kagent/db-setup/setup.sql`
  from the new release — see
  [UPGRADING.md](../../infrastructure/UPGRADING.md). Keep the `kagent-crds` chart
  at wave `0` and review the CRD diff.
- **Namespace moves:** if the DB or oauth2-proxy previously synced into `kagent`,
  delete the stale objects there (`kubectl delete cluster kagent-db -n kagent`)
  so Argo CD doesn't leave orphaned PVCs/pods behind.
- **Secrets are generated** per kind cluster (`kagent-local-vault`). In dev/prod, source the OIDC client/cookie secrets and the models' API keys from a real
  vault / `ExternalSecret` rather than inline in Git.
- **Upgrade order:** upgrade the substrate tier first (its version-skew policy
  treats kagent as a client), then kagent; bump the harness digests in
  `images/kagent/images.yaml` and the dev/prod `config.harnessImages` together.
