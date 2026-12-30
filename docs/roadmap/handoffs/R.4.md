# Step R.4 handoff: the kind cluster rebuilt as `karchistrate` (2026-12-29)

## What changed
* **The Mac runs the cluster `karchistrate`,** built from `main` after #24, karchistrate/karchistrate-workloads#41 and senglehardt/devenv#6 were
  merged. The old cluster is deleted; its Kafka topics, OpenSearch indexes and workflow archive are gone, as planned.
* **Directories:** clone, config and state directory renamed on the Mac; config and state on the workstation, where R.5 renames the clones
  (until then symlinks `~/repos/karchistrate-{platform,workloads}`). The tunnel route is `github-webhooks.karchistrate.dev`.
* **This PR:** ClickHouse added to the products seeded by `deploy-applicationsets.sh`. The plan was reviewed throughout, with a new step 1.0d
  (proof of concept on EKS, before 1.1); 0.8c3 and 0.8d are postponed.

## How it was verified
* **Before:** R.3's branches passed `fresh-run.sh` (core tiers, 15 minutes). Baseline on the old cluster: 14 of 14 suites, 569 checks.
* **After:** the same full run on the new cluster: 14 of 14 suites, 569 checks ok, 0 failed, 1 skipped, the same counts in every suite. No restarts, nothing left behind.
* 162/162 applications Synced/Healthy. The 6 databases restored from that evening's backups: the same 252 tables, and row counts that differ only by
  normal activity. All are archiving again. Sign-in as `platform-admin` works on 10 web UIs.
* **Old name:** none in 192 kinds of objects, 553 secret values and the 6 databases.
* **Not run on a cluster:** the ClickHouse line itself. The product selection was tested alone, and `deploy-clickhouse.sh kind`, which it
  calls, ran by hand in this rebuild. The next full rebuild proves it.

## Open issues
* **Before the next rebuild,** run `scripts/bootstrap/local-vaults.sh snapshot kind` on the kind host. `deploy-kind-argocd.sh` could do it itself.
* `kind-kafka-podmonitors` needed one manual sync (argo-cd#30556). It may again.
* **On the Mac:** `~/backups/karchistrate-r4-2026-12-29` holds the RustFS data and all passwords in plain text; R.5 deletes it. The owner should
  look at `~/.config/karchistrate/enY`, which looks like a mistyped copy of the token file.
* **Both weekly timers are off** until R.5. The workstation doesn't trust the new local CA yet; Let's Encrypt covers the UIs.
* #16 (image digests) may be merged again.

## Next action
R.5, in a new session, after this PR is merged. It no longer includes the stranger check, which stays with the postponed 0.8c3.
