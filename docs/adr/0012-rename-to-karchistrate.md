# 0012. Rename Archistrate to Karchistrate

* **Status:** Accepted (owner's decisions D60, D61 and D63, 2026-12-26)
* **Date:** 2026-12-29
* **Roadmap step:** R.3 (R.0 to R.2 renamed the organization, the images and the domains; R.4 rebuilds the cluster)

## Context
The owner wants less risk that someone else's trademark forces a rename later, when more depends on the name. The old name was in
repo URLs, hostnames, the OIDC issuer, label keys, API groups, event types, AWS names, paths, and the names of the kind cluster and
its nodes. A running cluster can't change these one by one: the issuer is in every token, and local volumes are pinned to node names.

## Decision
* **One name, three forms:** `karchistrate` for identifiers, **Karchistrate** in prose, `KARCHISTRATE_` for environment variables.
  Never `KArchistrate`.
* **Fixed prefixes:** labels and annotations `platform.karchistrate.dev/…` and `examples.platform.karchistrate.dev/…`, config documents
  `config.autonomous.karchistrate.dev`, event types `dev.karchistrate.…`. They don't change with an installation's own domain.
* **No brand where none is needed:** the Gateway is `platform-gateway`, and its TLS Secret and Certificate are `platform-tls`.
* **No aliases.** Nothing reads the old variables, paths or labels. The cluster is rebuilt instead (R.4).
* **History keeps the old name:** the handoffs, `move-manifest.md`, `identifier-inventory.md`, and in the plan the finished steps, past
  decisions and tracker rows. Accepted ADRs were changed only where they name a current identifier. Git history isn't rewritten, and
  `archistrate-platform-archive` isn't renamed.
* **Code keeps the old name in one place:** `kind/scripts/lib-hosts.sh` removes an old hosts block.

## Consequences
* A cluster from before the rename can't be updated. Back it up, delete it by its old name (`kind delete cluster --name archistrate`),
  and bootstrap again.
* `~/.config/archistrate` and `~/.local/state/archistrate` have to be moved by hand. `deploy-kgateway.sh` then replaces a local CA that
  is constrained to the old domain, so each machine must trust the new one, and it ignores a saved certificate for the old domain.
* The new name contains the old one, so a search needs a guard:

  ```bash
  git grep -InP '(?i)(?<!k)archistrate' -- . ':!docs/roadmap'
  ```

  It finds only this ADR and its line in the index, the withdrawn trademark policy in [ADR 0007](0007-licensing.md), and
  `lib-hosts.sh`. In karchistrate-workloads it finds only that policy, in ADR 0001.
* The drafts of the trademark policy (one in each repo) still have the old name. They are rebased if the owner takes them up again.

## References
Plan [Phase R](../roadmap/PLAN.md#phase-r-rename-to-karchistrate-detour-added-2026-12-26), decisions D60 to D63.
