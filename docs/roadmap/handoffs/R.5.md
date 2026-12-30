# Step R.5 handoff: clean-up after the rename (2026-12-30)

## What changed
* **Workstation:** the clones are `~/repos/karchistrate-{platform,workloads}`, without symlinks. 41 old worktrees are deleted; none had uncommitted
  work, and all local branches are kept. The old clones, units and tunnel kubeconfig are gone too.
* **Old local CA:** removed from the Linux, Windows and Homebrew trust stores; the new one is trusted. It was in no keychain on the Mac.
* **Mac:** R.4's safety copy, `enY` and `ca-previous.crt` are deleted.
* **Cloudflare (owner):** `archistrate.dev`, `.io` and `.ai` redirect with 301 to `karchistrate.dev`, path kept. The record
  `*.kind.archistrate.dev` is deleted, and the API token no longer covers `archistrate.dev`.
* **Units:** weekly, fresh and live-verify are installed under the new names. **Only the weekly timer is on** (Sundays 09:00, next on 2027-01-03).
* **This PR:** `use-cluster.sh trust-ca` installs the CA file as 0644 on Linux. It copied the 0600 mode, so only root could read the file.

## How it was verified
* **Full run** through `karchistrate-weekly-run.service` against `main` (platform 83c78d1, workloads de108c4), 85 minutes: 14 of 14 suites, 569
  checks ok, 0 failed, 1 skipped. Every suite has the same counts as in R.4's run. No restarts, nothing left behind.
* Afterwards 162/162 applications Synced/Healthy and the cluster lock free.
* The guarded search over the three repos finds only history and the old hosts-block markers that `lib-hosts.sh` needs to remove old blocks.
* Redirects, hosts files, trust stores and `deploy-cloudflare-dns-tls.sh --check` were checked after the owner's changes.
* **Not covered by the full run:** the `trust-ca` fix, because the run tested `main`. shellcheck passes, and `install -m 0644` was tried on a
  scratch file only. The next `trust-ca` on a new CA proves it.

## Open issues
* `karchistrate-fresh-run.timer` is off. To turn it on: `systemctl --user enable --now karchistrate-fresh-run.timer` (Saturdays 09:00).
* Before each renewal of `archistrate.dev`, `.io` and `.ai`, decide whether to let them lapse. Keep the empty `archistrate` organization.
* The trademark drafts (#1 and karchistrate/karchistrate-workloads#29) and their branches are untouched.

## Next action
1.0a (the ADR on central settings, product dependencies and per-product delivery), in a new session, after this PR is merged.
