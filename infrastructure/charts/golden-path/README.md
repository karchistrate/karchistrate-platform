# Golden-path charts

Charts for what a tenant runs most often. A chart knows the platform's addresses, certificates, identities and order of deployment, so the tenant only writes what is special about its program.
They make claims, not rights: what a tenant may have is in its `tenant.yaml` ([TENANTS.md](../../TENANTS.md)), and policies in the cluster refuse everything beyond that, also when a chart made it.
Nobody has to use them. Plain manifests work as before. Why charts, and the rules for them: [ADR 0019](../../../docs/adr/0019-golden-path-charts.md).

| Chart | What it makes |
|---|---|
| [`platform-app`](platform-app/values.yaml) | a program with what it uses: a hostname, a client in Keycloak, a database, Kafka topics and rights, OpenSearch indices, metrics, traces |
| [`platform-db`](platform-db/values.yaml) | a PostgreSQL database with backups, a weekly restore drill, and restores by pull request ([ADR 0016](../../../docs/adr/0016-database-backups-and-restores-from-git.md)). Alone, or as `postgres` in `platform-app` |
| [`platform-mcp`](platform-mcp/values.yaml) | an MCP server behind agentgateway, with the agents that may call it and the tools of each |
| [`platform-agent`](platform-agent/values.yaml) | an agent of kagent, with its MCP servers and the addresses on the internet that it may call |
| `platform-lib` | what the others share. It makes nothing by itself |

Every value is explained in the chart's `values.yaml`. A value that doesn't exist, or that can't work, is an error when Argo CD renders the chart, with a text that says what to do.

## Use one
A unit of the tenant is a small chart of its own. `apps/shop/deploy/envs/kind/Chart.yaml`:

```yaml
apiVersion: v2
name: shop
version: 0.0.0
dependencies:
  - {name: platform-app, version: 0.1.1, repository: "oci://ghcr.io/karchistrate/charts"}
```

`values.yaml` next to it:

```yaml
platform-app:
  name: shop
  image: ghcr.io/acme/apps/shop:1.4.0
  route: {host: acme-shop, callers: jwt, audiences: [acme-shop], roles: [acme-reader]}
  postgres: {enabled: true, name: shop-db}
```

Argo CD gives every chart of a tenant the domain, the registry and the rest as `global.platform`, so none of that is in the tenant's repo. To render one by hand:

```bash
helm dependency update . && helm template shop . -n acme-shop --set-json \
  'global.platform={"environment":"kind","tenant":"acme","domain":"kind.example.test","registry":"registry.example.test/platform","snapshots":"gs://ate-snapshots/"}'
```

More objects of the unit go into its folder `templates/`. A chart that isn't published yet: `scripts/golden-path/package.sh <the unit's folder>/charts`.

**An MCP server and an agent that uses it** are two units, because a namespace with agents has only agents:

```yaml
# apps/notes/deploy/envs/kind/values.yaml, in the namespace acme-notes
platform-mcp:
  name: notes
  image: ghcr.io/acme/apps/notes-mcp:1.0.0
  callers: [{namespace: acme-bot, tools: [list_notes]}]
---
# apps/bot/deploy/envs/kind/values.yaml, in the namespace acme-bot (runs: [agents])
platform-agent:
  name: helper
  description: Answers questions about the notes
  systemPrompt: Use the notes. Say so if they don't have the answer.
  mcpServers: [{server: acme-notes, tools: [list_notes]}]
```

`callers` decides. `tools` of the agent only keeps the model's list short.

## What they take care of
* **A program never has the account of its database.** That one can delete the backups. `platform-app` and `platform-mcp` give each program an account with its own name, and refuse the same name for both. The program gets the password and the
  certificate of the CA, and not the key.
* **No route without a decision.** `route.callers` has no default. With `jwt`, the gateway checks the token, its audience and the role before the program sees a request. The route is made after its policy.
  An audience is the name of a client in Keycloak that may call: its tokens carry it when `client` of a `platform-app` made it. The role is in a token only when the caller asks for the scope `microprofile-jwt`. Tokens of a tenant's client have only roles of the tenant, and no service of the platform takes them
  ([ADR 0020](../../../docs/adr/0020-tokens-only-for-their-service.md)).
* **The agent's identity comes from Substrate,** a token for each request, and no agent has a secret for an MCP server. The server gets the name of the agent as `x-caller-sub`, and not the token.
* **Nobody goes around the gateway.** An MCP server, and a program with `callers: jwt`, believe what the gateway tells them about the caller. So only their gateway may connect to them, and Prometheus to the metrics. `allowFrom` opens more.
  If the metrics have no port of their own, Prometheus's namespace can also reach the program itself.
* **Data stays** when it is taken out of Git: databases, their backups and Kafka topics have `Prune=false` and `Delete=false`. Argo CD then shows the unit as *OutOfSync*. The owner deletes them with `clean-tenant.sh` ([TENANTS.md](../../TENANTS.md#deleting-a-database)).
* **Programs run** as an ordinary user, with a read-only file system, without a token for the Kubernetes API, and with limits.

## What they don't do
* **Secrets** aren't in the values. The tenant's `tenant.yaml` names them (grants `secrets` and `keycloak.clientSecrets`), and the charts use the names.
* **`allowFrom` only opens.** For most programs the platform's own rule lets in the same namespace and the platform anyway. Where only the gateway may connect (above), name also the same namespace if its pods have to.
* **OpenSearch:** indices and their fields. Not ISM (the deletion of old indices), templates or aliases: the grant has no right to them, because OpenSearch doesn't limit them to the tenant's names.
* **ClickHouse and Polaris** have no settings here. `tenant.yaml` grants them (`clickhouse`, `polaris`), and the program gets the address and its login through `env`.
* **Spark and Kafka Connect:** plain manifests in the unit's folder `templates/`. The namespace needs `runs: [spark]` or `runs: [kafkaConnect]` in `tenant.yaml`.
* **Sign-in for a program that can't do it itself** (oauth2-proxy) isn't there yet.
* **On EKS** nothing was tried. Buckets for tenants come there with step D.6, and the backups of `platform-db` need them.

## Change one
* All charts have one version, also in `dependencies`. A version that is published never changes, because tenants pin it: every change after that gets the next one.
* The version of PostgreSQL is `appVersion` of `platform-db`, and has to be that of [`images.yaml`](../../images/cloudnative-pg-cluster/images.yaml).
* The values of a program are the same in `platform-app` and `platform-mcp`.
* Never change the name of an object that has data: a database, its generation, its bucket, a topic, an index.

```bash
scripts/golden-path/test.py          # seconds: each chart's cases, the rules for all, and the policies of a tenant on the result
scripts/golden-path/chainsaw.sh run  # minutes, on a throwaway kind cluster (its help has the commands): gateways, tokens, a database
scripts/staging/database-test.sh run # platform-db with Argo CD: backup, drill, restore, switch
scripts/staging/tenancy-test.sh run  # with Argo CD: among others platform-app, with a token from the real Keycloak
```

CI runs the first two on every pull request that touches the charts. **To publish,** the owner tags a commit of `main` with `charts-<version>` ([publish-charts.yml](../../../.github/workflows/publish-charts.yml)).
