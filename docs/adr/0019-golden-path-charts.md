# 0019. Golden-path charts for tenants

* **Status:** Accepted (owner, 2027-01-02)
* **Date:** 2027-01-02
* **Roadmap step:** 1.6
* **Builds on:** [ADR 0014](0014-workload-tenancy-and-delivery-contract.md), which says what a tenant may have, and decision D31 in the [plan](../roadmap/PLAN.md) (§1.16): our configuration files, like `tenant.yaml`, aren't CRDs

This ADR was written after the charts were built, and before they were merged or published. The plan had decided that there are charts. What is new here are the rules for them.

## Context
A tenant's `tenant.yaml`, a file in the installation's configuration repo, says what the tenant may have, and policies in the cluster refuse everything beyond that. **Using** what is allowed is still a lot of work. A program with a route that checks tokens, and a database, comes to 19 objects of 14 kinds, with the platform's addresses, its CA, accounts that are
separate, network rules and the right order. Until now a tenant copied that from an example. A copy has two problems: it doesn't get later corrections, and a mistake in it is often silent, for example a program that runs with the account of its database and
could delete the backups.

The examples of Phase E and of step 1.5b have proven the patterns, so they can become something that is used again.

## Options

| | For | Against |
|---|---|---|
| **1. Helm charts** ★ | nothing of ours runs in the cluster; Argo CD renders them already; the tenant's pull request chooses the version; what comes out are ordinary objects that the policies check | the interface is the chart's values, which Kubernetes doesn't know; an update needs a pull request in each unit |
| **2. CRDs of our own with a controller,** for example `kind: App` | one short object with a status; the platform can correct all programs at once | a program to build, run and upgrade, with the right to create everything for every tenant. Its API is hard to change later. A mistake in it reaches all tenants at once |
| **3. Only examples to copy,** as before | nothing to maintain | the two problems above |

Options 2 and 3 were only compared, not built.

## Decision
**Option 1: four charts, `platform-app`, `platform-db`, `platform-mcp` and `platform-agent`, and a library `platform-lib` for what they share.** The rules for them:

1. **A chart makes claims and never rights.** It asks for a hostname, a topic or a bucket. Whether the tenant may have it is decided by its `tenant.yaml` and the policies made from it, exactly as for manifests that are written by hand. So a chart needs no trust: a
   tenant that changes one gets no more than before.
2. **Nobody has to use them.** Plain manifests stay a supported way.
3. **All charts have one version,** and a published version never changes. A tenant names the version in its `Chart.yaml`. They are published to `oci://ghcr.io/karchistrate/charts`, only when the owner sets the tag `charts-<version>` on a commit of `main`.
   This version is not the one of the contract (`contract-v1alpha1.<N>`): the contract is what the platform accepts, and a chart is one way to write it.
4. **The platform tells the charts about the installation.** The tenant's ApplicationSet passes `environment`, `tenant`, `domain`, `registry` and `snapshots` as `global.platform`, and these win over the values of the unit. So no domain is in the tenant's repo.
   Nothing relies on them for security: the policies check the result.
5. **An unsafe choice is never a silent default.** Where there is no safe default, rendering fails with a text that says what to do:
   * `route.callers` has to say who checks the callers: the program (`app`) or the gateway (`jwt`)
   * a program never gets the account of its database
   * an MCP server has to name its `callers`: each namespace of agents, and the tools that they may use
6. **Agents reach a tenant's pods through agentgateway,** which checks the agent's token, and knows its namespace and the tools that it may use. So the platform's own network rule doesn't let in `ate-system` any more, from where the connections of all agents of all tenants come.
   **This changes what existing tenants have.** A tenant that needs direct connections writes a NetworkPolicy, and then lets in every agent of every tenant.
   * **Such a program has no gateway in front of it, so it has to check the agent's token itself.** That is a token of Substrate, not of Keycloak: the issuer `https://idp.ate-system.svc`, the program's own audience, and the namespace in `sub`
     (`actor/<namespace>/<actor>`).
   * **Nobody else goes around the gateway either.** The gateways replace what a caller sends as `x-caller-sub`, but a pod that connects directly could send any name. So an MCP server, and a program with `callers: jwt`, accept only their gateway, and Prometheus
     for the metrics. The platform's rule lets in the same namespace and the platform, and rules add up, so it leaves out pods with the label `platform.karchistrate.dev/own-ingress`. The chart sets the label and brings the rule. `allowFrom` opens more, and
     whoever is in it can send any name.
7. **Data stays when it is taken out of Git.** Databases, their backups and Kafka topics have `Prune=false` and `Delete=false`. Argo CD shows the unit as *OutOfSync*, and the owner confirms the deletion.

**When to look at CRDs again:** when something has to happen in the cluster that a chart can't do, for example to correct all tenants at once, or to react to a state. The values of the charts would then be a good start for the fields (D31).

## Consequences
* A tenant needs to know the values of a chart, and not the platform's addresses, certificates and order of deployment.
* **The values are an interface that we have to keep.** A change that breaks them needs a new version, and a text in [UPGRADING.md](../../infrastructure/UPGRADING.md).
* **A correction reaches a tenant only with a pull request** that raises the version. Until then the old one runs. That also holds for a security fix, so what must hold for everybody belongs into a policy and not into a chart.
* A chart can't know whether a grant is there. A missing one is refused when Argo CD applies the objects, with the text of the policy.
* **The charts don't cover everything.** They have no settings for ClickHouse, Polaris, Spark and Kafka Connect. `tenant.yaml` grants all four, and the tenant writes the rest itself: variables of the program, or plain manifests in the same unit. Step E.9, which makes
  the examples tenants, will show which settings are worth adding.
* **`platform-mcp` knows the agent, and not the person behind it.** An agent may do the same for everybody who talks to it. Where the person counts, the person's own token has to be passed on, and the chart doesn't do that yet
  ([IDENTITIES.md §7.6](../../infrastructure/IDENTITIES.md#76-per-user-access-to-agents-and-tools-in-practice)). One token that names both (RFC 8693) can come later: agentgateway has the fields for it, but in Keycloak delegation is off by default and not finished.
* Two things in the platform had to change, because no tenant could let the gateway check Keycloak's tokens before: the right to read Keycloak's keys, and the audience of a client ([ADR 0015](0015-keycloak-realm-reconciler.md)).
* New packages on GHCR are private. The owner makes each one public once, or Argo CD can't read it.

## Not proven
`platform-agent` with a real kagent and Substrate, topics on a real Kafka, all products together, EKS, and the workflow that publishes. What was tested is in the [handoff](../roadmap/handoffs/1.6.md).

## References
* The charts and how to use them: [`infrastructure/charts/golden-path`](../../infrastructure/charts/golden-path/README.md). For whoever writes a `tenant.yaml`: [TENANTS.md](../../infrastructure/TENANTS.md#the-charts)
* `global.platform`: `infrastructure/charts/platform-tenant/templates/delivery.yaml`. The network rule: `base.yaml` next to it
* The database in detail: [ADR 0016](0016-database-backups-and-restores-from-git.md#in-a-chart-16)
* Tests: `scripts/golden-path/test.py`, `scripts/golden-path/chainsaw.sh`. Publishing: `.github/workflows/publish-charts.yml`
