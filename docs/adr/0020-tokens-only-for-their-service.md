# 0020. Tokens only for the service they are meant for

* **Status:** Proposed
* **Date:** 2027-01-02
* **Roadmap step:** 1.8
* **Builds on:** [ADR 0003](0003-actor-jwt-mcp-auth.md) (agents call tools with their own token), [ADR 0015](0015-keycloak-realm-reconciler.md) (the realm reconciler), [ADR 0019](0019-golden-path-charts.md) (the charts)

## Context
A token from Keycloak says who somebody is (`sub`), which roles they have (`groups`), and which service it is meant for (`aud`, the audience). A service has to refuse a token that is meant for another one ([RFC 9068](https://www.rfc-editor.org/rfc/rfc9068), section 4),
and MCP [forbids passing a token on](https://modelcontextprotocol.io/specification/latest/basic/security_best_practices). agentgateway, OpenSearch and Polaris don't check the audience today. Two things follow from that.

**1. A tenant's app can act as a platform admin. Tried on 2027-01-02, and it works.** The shared client scope `microprofile-jwt` carries all roles of the platform, and every client may ask for it. A platform admin signed in to a tenant's app, which asked for this
scope. The app got a token with 14 roles of the platform, and with it:

| Service | What the tenant's app got | What it needs to get there |
|---|---|---|
| OpenSearch | the API for users and roles, which is only for admins | network access to OpenSearch |
| Polaris | the lakehouse catalog, as its admin | nothing: `polaris.<domain>` is a public route |
| Spark Connect | the program behind the gateway | nothing: `spark-connect.<domain>` is a public route |

The plan assumed that a tenant needs network access for this. For two of the services it doesn't. There is no real tenant yet.

**2. Agents pass the person's token on.** `opensearch-obo-agent` sends the token that the person got for kagent through agentgateway to OpenSearch. Whoever gets hold of it can use it everywhere until it expires.

### Who calls which service with a token of Keycloak today

| Service | Caller | Token | `aud` today |
|---|---|---|---|
| agentgateway | kagent's sign-in proxy, `/api` | the person's ID token | `kagent` |
| | the sign-in proxy of Agent Registry, `/v0` | the person's ID token | `agentregistry` |
| | `agentregistry-cli`, people with a token of their own at `/mcp/*` | access token | none |
| | agents that work as the person: `opensearch-obo-agent`, `examples/03-per-user-tools` | what kagent got, passed on | `kagent` |
| | programs that start an agent (`examples/07-ambient-agent`) | access token of their client | none |
| OpenSearch | Dashboards | the person's ID token | `opensearch-dashboards` |
| | agentgateway, for the agents and people above | passed on | `kagent` or none |
| Polaris | `spark`, `clickhouse`, clients of tenants with a Polaris grant, clients of examples | access token of their client | none |
| | people, through the public route | access token | none |
| Spark Connect | people, with the client `spark-connect` | access token | none |

Not affected: agents with their own token from Substrate, ServiceAccounts, certificates and API keys. They have an audience already, or aren't tokens of Keycloak. `examples/05-edge-exposure` and a tenant's `platform-app` check the audience already. Kafka doesn't check it, but it
goes by the client's name, which a tenant can't choose freely.

## Options

| | For | Against |
|---|---|---|
| **1. Only take the platform's roles out of tenants' tokens** | small, and closes the first gap | a token still works everywhere, and agents still pass it on |
| **2. Also an audience for each service, and the person's token carries all of them** | no exchange | the token in the agent's sandbox is then meant for OpenSearch too. MCP forbids that, and each new service makes the token wider |
| **3. Roles, audiences, and agentgateway exchanges the person's token** ★ | every token works at one service, with the roles for it | Keycloak is asked during a call, and kagent's sign-in has to change a little |

## Decision
**Option 3.** In this order, so that nothing that works breaks:

1. **The shared scope carries no roles any more.** Each client gets the roles that it needs, and no others: Grafana those of Grafana, a tenant's client those of its tenant.
   * Git says which, in a ConfigMap next to the client, and `keycloak-realm-reconciler` brings it into the realm. It isn't an annotation at the client, because tenants write clients themselves and could give themselves roles.
   * **The reconciler only adds until now. This is the one exception:** it takes all roles out of `microprofile-jwt`, after the clients have theirs. Otherwise every existing installation stays open, and one click in Keycloak's console opens it again.
   * `kagent` also gets the roles of tenants, so that an agent of a tenant can still check what the person may do.
2. **Each service has a name as the audience:** `agentgateway`, `opensearch`, `polaris` and `spark-connect`. Each caller of the table above gets the one that it needs. A tenant's client gets `polaris` only with a Polaris grant.
3. **agentgateway exchanges the person's token for OpenSearch** (standard token exchange, [RFC 8693](https://www.rfc-editor.org/rfc/rfc8693), `oauthTokenExchange`), with its client `agentgateway`. The new token is only for OpenSearch, and has only the person's OpenSearch roles.
4. **kagent's sign-in proxy also sends the access token,** and agentgateway hands that one on to kagent. Keycloak exchanges only access tokens, and today the proxy sends the ID token. The same for Agent Registry.
5. **Last, the services refuse every other token:** agentgateway, OpenSearch (`opensearch` and `opensearch-dashboards`), Polaris, and also **Spark Connect**, which isn't in the plan, but has the same gap with a public address.

## What was tried
On a throwaway kind cluster with Keycloak 26.7.3 and its operator, the realm and the reconciler of the platform, agentgateway 1.7.0, OpenSearch 3.9.0 with the platform's security configuration, Polaris 1.8.0, kgateway 2.5.2 and oauth2-proxy 7.15.6:

* **With the roles at the clients,** the tenant's app gets no role of the platform, also when it asks. A tenant's own role still reaches its own app. What the reconciler adds stays when the operator changes a client.
* **With the audiences,** the three services and Spark Connect refuse the tenant's token even while the roles are still in it. Each takes only the token made for it. Dashboards, ServiceAccounts and the admin's password still work at OpenSearch.
* **The exchange through agentgateway:** an admin and a reader arrive at OpenSearch as themselves, each with their own roles. Somebody without a role gets nothing. A tenant's client can't exchange anything, and a tenant's token can't be exchanged.
* **Keycloak is down:** whoever was exchanged before keeps working until the gateway forgets the token, at most 5 minutes. Everybody else gets 502. If Keycloak hangs, that takes 10 seconds. Nobody gets in who shouldn't.
* **The person's token is old:** refused. Right after it has expired the answer was 400 and not 401.
* **The person loses a role or signs out:** no new exchange with it. The token that the gateway already has works for up to 5 more minutes. Today it is the same with the token itself.

Four things that the documentation doesn't say, or says differently:
* agentgateway removes the person's token after it has checked it, so there is nothing to exchange. The route needs `preserveToken: true`.
* Keycloak refuses the exchange over its address in the cluster ("Invalid token"), because the issuer then begins with `http`. The gateway has to send `X-Forwarded-Proto: https`.
* The exchanged token can live longer than the person's: 5 minutes from the exchange. The documentation of Keycloak, which is for a newer version, says that it can't.
* A client scope with roles is left out completely if the person has none of them. So "one scope per service" was tried and dropped, and roles and audiences are at the client.

## Consequences
* A new product has to say which roles and which audience its client needs. If it forgets, the sign-in fails, and nothing is open.
* **The examples need a change in `karchistrate-workloads`:** they put their roles into the shared scope, from where the reconciler would take them out. Both repos have to be deployed together.
* **During the change on a running installation,** requests can be refused for some minutes, until every caller has a new token. Argo CD doesn't wait between products.
* **The person's token in an agent's sandbox still works at agentgateway,** for everything that the person may do there. kagent 1.0.0 can only pass it on. But it no longer works anywhere else.
* OpenSearch knows the person, and not that an agent asked for them. That is step 6.5.
* Inside agentgateway there is one audience for all routes. Which MCP server somebody may use is still decided by roles.

## Not proven
kagent and Substrate themselves, Agent Registry and real Dashboards (their tokens were used, not the programs), Spark and ClickHouse with an audience, Spark Connect itself (a small web server stood in for it), Polaris through its public route, all products together, and EKS. RustFS also reads the
roles in tokens: whether it took a tenant's token was not tried. Without the roles in it, such a token gives nothing there either.

## References
* [IDENTITIES.md §7.6](../../infrastructure/IDENTITIES.md#76-per-user-access-to-agents-and-tools-in-practice), [AUTH.md](../../infrastructure/AUTH.md), [TENANTS.md](../../infrastructure/TENANTS.md#keycloak-for-a-tenant)
* [Keycloak: standard token exchange](https://www.keycloak.org/securing-apps/token-exchange)
