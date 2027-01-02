# Architecture decision records

Each ADR records one decision: its context, the choice, and the consequences. Files are `NNNN-<slug>.md`, numbered in
order. An ADR is never rewritten after it is accepted. To change a decision, add a new ADR that supersedes it and
set the old one's status to `Superseded by NNNN`.

ADRs 0001–0005 are **retroactive**: they record decisions the platform had already made and implemented before
this log existed (roadmap Step 0.5). New ADRs come from the design steps (🔒) in [the roadmap](../roadmap/PLAN.md), and
each one is drafted for approval before the build step that depends on it.

| ADR | Title | Status |
|---|---|---|
| [0001](0001-environment-first-layout.md) | Environment-first repository layout | Accepted (retroactive) |
| [0002](0002-static-applicationsets.md) | Deliver products with static ApplicationSets | Accepted (retroactive) |
| [0003](0003-actor-jwt-mcp-auth.md) | Agents call MCP tools with per-actor JWTs | Accepted (retroactive) |
| [0004](0004-product-owned-keycloak-clients.md) | Products own their Keycloak clients | Accepted (retroactive) |
| [0005](0005-vendored-charts-and-patch-policy.md) | Vendor Helm charts; local fixes only as patches | Accepted (retroactive) |
| [0006](0006-mac-container-vm.md) | Keep Docker Desktop as the Mac mini's container VM | Accepted |
| [0007](0007-licensing.md) | License the platform under Apache-2.0; keep the name and future product code under the owner's control | Accepted |
| [0008](0008-kagent-agents-in-application-namespaces.md) | Run kagent Agents in application namespaces | Accepted |
| [0009](0009-clickhouse-product-design.md) | ClickHouse product design | Accepted |
| [0010](0010-data-plane-grants-for-application-namespaces.md) | Data-plane grants for application namespaces | Accepted |
| [0011](0011-approval-gates-for-application-workflows.md) | Approval gates for application workflows | Accepted |
| [0012](0012-rename-to-karchistrate.md) | Rename Archistrate to Karchistrate | Accepted |
| [0013](0013-installation-settings-and-product-dependencies.md) | Installation settings and product dependencies | Accepted |
| [0014](0014-workload-tenancy-and-delivery-contract.md) | Workload tenancy and the delivery contract | Accepted |
| [0015](0015-keycloak-realm-reconciler.md) | A small reconciler brings into Keycloak's realm what its operator can't | Accepted |
| [0016](0016-database-backups-and-restores-from-git.md) | Database backups and restores from Git | Accepted |
| [0017](0017-data-grants-for-tenants.md) | Data grants for tenants | Accepted |
| [0018](0018-secrets-for-tenants.md) | Secrets for tenants, and people outside of the public repo | Accepted |
| [0019](0019-golden-path-charts.md) | Golden-path charts for tenants | Accepted |
| [0020](0020-tokens-only-for-their-service.md) | Tokens only for the service they are meant for | Proposed |

## Template

```markdown
# NNNN. <Title>

* **Status:** Proposed | Accepted | Superseded by NNNN
* **Date:** YYYY-MM-DD
* **Roadmap step:** X.Y (if any)

## Context
What forces the decision: constraints, the problem, the options considered.

## Decision
What we do, stated plainly.

## Consequences
What gets easier, what gets harder, and what we must now keep true.

## References
Where the decision is implemented and documented.
```
