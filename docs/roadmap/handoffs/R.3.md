# Step R.3 handoff: Archistrate becomes Karchistrate in Git (build 2026-12-29)

## What changed (branch `se3/R.3-karchistrate-rename`; #24, karchistrate/karchistrate-workloads#41, senglehardt/devenv#6)
* **All three PRs are drafts, and none may be merged before R.4 has deleted the cluster.** The live cluster syncs `main`.
* **Both repos:** a guarded search and replace, `platform-gateway` and `platform-tls`, renamed files. No aliases
  ([ADR 0012](../../adr/0012-rename-to-karchistrate.md)). Finished plan steps, tracker rows and handoffs keep the old name.
* **`deploy-kgateway.sh`** makes a new local CA if the old one is constrained to another domain, and ignores a saved Let's Encrypt certificate
  for another domain. R.4 moves both files with the state directory. **`lib-hosts.sh`** also replaces the block `# BEGIN archistrate`.
* **Workloads:** all 8 images rebuilt and pinned. **devenv:** the owner profile and its directory, the VS Code workspace, the READMEs.
* **Left alone** (owner): the trademark drafts #1 and karchistrate/karchistrate-workloads#29 with their branches, and #16 (image digests).

## How it was verified (no cluster)
* `validate-helm.sh kind dev prod`; `terraform fmt` and `validate` in all 3 roots; the hosts block and the TLS part of `deploy-kgateway.sh`
  with old and new files. Without the fix, a certificate for the new domain from the old CA fails: "permitted subtree violation".
* Workloads: lint, render for 3 environments, shell tests, Rust, and CI with the new image pins.
* **Suites of the changed paths: all 14, none ran.** The live cluster has the old names and was not touched (owner's instruction), and
  `live-verify.sh` refuses this branch. **Nothing here has run on any cluster yet:** R.4 step 1 is the first time.

## Open issues
* **The scripts of this branch can't work with the live cluster,** and those of `main` can't with the new one. For R.4's baseline and backup, use
  the old checkouts.
* The push rebuilt the platform's own 5 images under their existing tags, as every Monday. The merge does it again and updates #16.
* `archistrate-fresh-run.timer` and `archistrate-weekly-run.timer` are enabled on the workstation: Saturday and Sunday at 09:00.
* `deploy-kind-argocd.sh` deletes only a cluster called `karchistrate`. An old one that still runs keeps the ports.
## Next action
R.4, in a new session. Owner first: add the zone `karchistrate.dev` to `CLOUDFLARE_API_TOKEN`. Then R.4 step 1, before anything is deleted:
`FRESH_REF=se3/R.3-karchistrate-rename scripts/fresh-run.sh run se3/R.3-karchistrate-rename`, as described there.
