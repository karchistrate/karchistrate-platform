# Karchistrate Platform — Master Plan

> Status: **in progress.** §8 has the state of every step; the order of the next ones is at the start of §4.
> Owner: @senglehardt. Drafted 2026-12-05, reviewed throughout on 2026-12-29.
> Inputs reviewed: `infrastructure/{ADDING-A-PRODUCT,AUTH,IDENTITIES,UPGRADING,FOLDERS}.md`,
> `environments/kind/bootstrap/values.yaml`, the kagent/substrate/argo-workflows platform READMEs,
> `scripts/bootstrap/cnpg-backups.sh`, kagent 1.0 API (`go/api/v1alpha3`), Microsoft Copilot SDK README.

Decisions already made (2026-12-05):

| # | Decision | Answer |
|---|---|---|
| D1 | Platform repo name (now D60) | **archistrate-platform** (rename of `devenv`, history preserved; brand-prefixed per §1.1, revised 2026-12-12 from `autonomous-platform`) |
| D2 | Workloads monorepo name (now D60) | **archistrate-workloads** (revised 2026-12-12 from `autonomous-workloads`) |
| D3 | GitHub owner | **New GitHub organization** (heat-map concern addressed in §1.2) |
| D4 | Embedded `devenv` identifiers | **Migrate everything now** (repo URLs, `platform.devenv/` labels, `devenv-<env>` AWS/Terraform prefixes, GHCR namespace) |
| D5 | Live environments | **kind only** for now. dev EKS comes up once as a short proof of concept (1.0d, D47) and again in Phase D after the kind MVP; prod stays design-only (§1.18). |
| D6 | LLM access | Copilot Pro/Pro+ and Business/Enterprise, OpenAI, Anthropic, Bedrock, Ollama |
| D7 | Carry the moved folders' history into the new `devenv` repo | **Yes** (`git filter-repo`) |
| D25 | kind host capacity | **Apple Silicon**: the **remote kind host (192.168.1.47) is already the max-spec Mac mini** (Docker Desktop, 4 arm64 nodes; 12 tiers when this was decided on 2026-12-12, all 18 since). A 128 GB MacBook Pro joins later (expected in January 2027); no step waits for it. The workstation you drive it from is x86_64 Linux/WSL. |
| D29 | Monthly LLM budget ceiling | **$1,000/month**, enforced at agentgateway, with provider-side caps as backstop |

Decisions made 2026-12-06:

| # | Decision | Answer |
|---|---|---|
| D9 | Workloads layout | **Type-first building blocks + `systems/` compositions** (§3.2), plus a top-level **`examples/`** portfolio folder |
| D13 | Coder runtime | **Custom Copilot SDK BYO harness (Rust)**, so **Copilot runs in the cluster**. kagent's built-in `claude`/`codex` harness is the baseline until it's ready (re-revised 2026-12-06, §1.11). |
| D14 | Chat interface | **Matrix**, not Open WebUI (its license is not OSI open source). Homeserver chosen in Step 8.1 (§1.12). |
| D20 | Where new apps go | **karchistrate-workloads by default** (it is your tenant). A separate repo only for an app with an independent lifecycle. |
| D30 | Copilot scope | **Copilot runs in-cluster on kind** through the BYO harness (Steps 3.3–3.4). dev/prod EKS use Anthropic/OpenAI (or Bedrock); see D34. |
| D39 | `helm/` | **Moves to devenv** (not deleted) |
| D40 | `deprecated/` | **Not deleted; split by owner.** Today every file in it is platform material, so it stays in the platform repo (§1.3). |
| D41 | Early experimentation | **New Phase E**: scripted, Argo CD–integrated agent examples with teardown, right after the repos exist (§4) |
| D42 | Keycloak MCP | **None.** Identity changes go through Git (§1.8). |
| D43 | SMS (10DLC) | **Deferred to the last step** (Step 12.1) |
| D35 | LLM providers | **OpenAI + Anthropic APIs** (via agentgateway) everywhere. **Ollama is an optional self-hosted LLM** on kind (native on the Mac, routed by agentgateway). **AWS Bedrock is an EKS option.** |
| D3a | GitHub org (now D60) | **`archistrate`** (created 2026-12-12, personal-account org; switch to Corporate Terms if a company is formed). USPTO screen clean: no marks for `archistrate`/`archestrate`, only two dead 1990s hardware marks for `archistrat`. |
| D4a | Domain (now D60) | **`archistrate.dev`** (registered 2026-12-12 at Cloudflare; Cloudflare DNS; WHOIS redacted). Labels `platform.archistrate.dev/…`, config documents `config.autonomous.archistrate.dev/v1alpha1`, CRD group reserved `autonomous.archistrate.dev`, kind hosts `*.kind.archistrate.dev`, EKS `dev.`/`prod.archistrate.dev` delegated to Route 53. **Defensive registrations (2026-12-12):** `archistrate.io` and `archistrate.ai` (Cloudflare). They redirect to `archistrate.dev` and are **never** used in labels, API groups, image paths or hostnames, so `.dev` stays the single identifier. Either could become the product's website later. |
| D45 | Matrix homeserver | **tuwunel preferred** (lighter, Rust); **Synapse stays in the 8.1 comparison** as the mature fallback |
| D46 | Element clients | **Add them explicitly** (Step 8.3): self-hosted Element Web in the cluster, plus Element X mobile/desktop pointed at your homeserver |
| D36 | Argo CD project for examples | **Explained in §4 Phase E**; a restricted `examples` AppProject, built in E.0. E.9 deletes it |
| D44 | Postgres corruption scenario | It's **an example** of a general "recovery-aware agents" capability (§1.15) |

Decisions made 2026-12-26:

| # | Decision | Answer |
|---|---|---|
| D60 | New name | **Karchistrate** replaces Archistrate everywhere (Phase R). Organization `karchistrate`, repos `karchistrate-platform` and `karchistrate-workloads`, domain `karchistrate.dev`; `karchistrate.com` and `.io` only redirect to it. Supersedes the names in D1, D2, D3a and D4a. Since R.3 the open parts of this plan use the new names; finished steps, the tracker and the handoffs keep the old ones ([ADR 0012](../adr/0012-rename-to-karchistrate.md)). |
| D61 | Capitalization | `karchistrate` for every identifier, **Karchistrate** in prose, `KARCHISTRATE_` for environment variables; never `KArchistrate` |
| D62 | What is sold | **Not the platform**: a solution that runs on top of it. The platform stays open source. The product gets **its own name**, chosen in 11.4 and not built on Karchistrate; its repo name (D59) is internal. |
| D63 | Settings per installation | **One place per installation**: domains, name prefix, AWS account and region, registry, repo URL. Argo CD passes them on through Helm and Kustomize; no script rewrites files. Designed in 1.0a, built in 1.0b, required before D.1. The *GitOps Bridge* pattern named here at first was evaluated and not chosen: the root Application renders the settings ([ADR 0013](../adr/0013-installation-settings-and-product-dependencies.md), proposed). Label and API prefixes stay fixed. |

Decision made 2026-12-29:

| # | Decision | Answer |
|---|---|---|
| D47 | When to deploy dev EKS first | **A proof of concept right after 1.0c** (step 1.0d): one deployment, then teardown, and no AWS upkeep between the stages. Phase D brings dev back after the kind MVP. It replaces the earlier default, "after the kind MVP (7.6)". |

Open decisions, and decided ones with the options that were considered, are in **§6 Decision log**. Defaults marked ★ are what this plan assumes unless you change them.

---

## 0. How to use this plan (token-efficient execution)

* **One step = one agent session** (exception: 1.0a–1.0c run as one combined step, see 1.0). Each step lists a **Context pack**: the only files the session needs to read. Start a
  session with: *"Execute Step X.Y of `docs/roadmap/PLAN.md`. Read only its context pack."*
* **Sizes:** S ≈ < 1 h / small context · M ≈ 1–3 h · L ≈ half day or more (consider splitting a/b).
* **Model tier:** **R** = strong-reasoning model (design, security, debugging across tiers); **E** = standard/cheaper
  model (mechanical edits, scaffolding, docs). Design steps produce an ADR you approve before the build steps that use it.
* **Human gates (🔒)** are explicit. Nothing touches `main` without your OK until Phase 7 automates merges, and even then
  only within the rules you approve.
* **Each step ends with:** acceptance checks run and an updated §8 row, in the same pull request as the change. Commits follow
  rule 1 of `AGENTS.md`; only the owner merges.
* This file lives at `docs/roadmap/PLAN.md` in the platform repo.

**Session protocol (keeps context and token cost small):**
1. **Start a fresh chat per step.** Prompt:
   > Execute Step `X.Y` of `docs/roadmap/PLAN.md`. Read only §0, the step itself, the sections it references, and its
   > context pack. Check the §8 status tracker and the previous step's handoff note first. Don't start other steps.
   > When waiting on long jobs with a 5-minute prompt cache, check every 3–4 minutes.
2. **Use the step's model tier:** R steps on a strong-reasoning model; E steps on a standard model. Set the effort
   level as described below.
3. **Design steps (🔒 ADR)** end with a draft for your approval. The matching build step starts only after you approve.
4. **End every session with a handoff.** Update the §8 row (status, date, branch or PR, one-line result). For M/L steps,
   also write `docs/roadmap/handoffs/<step>.md` (≤ 30 lines: what changed, how it was verified, open issues, the exact
   next action). "How it was verified" names the suites of the changed paths (`scripts/live-verify.sh suites
   platform|workloads` in karchistrate-workloads) and their result, or says why they didn't run. A product upgrade isn't done
   without them ([UPGRADING.md §F](../../infrastructure/UPGRADING.md#f-verify--promote)). The next session reads the handoff,
   not the old transcript.
5. **One branch per step** (`se3/<step>-<slug>`).
6. **If a step grows past its size**, stop, split it into `a`/`b` in this file, write the handoff, and continue in a new
   session.
7. **Plan changes** (new decisions, reordering) are made in a short planning session that edits only this file.
8. **Steps verified on the live cluster run as two sessions** (see "Effort and session cost" below):
   * **build:** code, local tests, commit and push. It ends with the handoff's next action set to "verify". What needs a
     cluster is tried on a throwaway kind cluster on the workstation, with only the components the step needs, installed
     directly. It gets its own `--name` and `--kubeconfig`, and is deleted at the end (as in C.0–C.4, E.2–E.8 and K.6b).
   * **verify:** deploy, verify and fix on the Mac, starting from that handoff. It updates the same handoff and the §8
     row.

   Prompts: *"Execute the **build** session of Step X.Y …"* and *"Execute the **verify** session of Step X.Y …"*, each
   followed by the rest of the item 1 prompt.

**Effort and session cost** (measured in the K.4a session, 2026-12-21, with a 5-minute prompt cache). K.4a ran at xhigh
for 2 h 57 min and cost ~5,545 credits. Reasoning output was only 13% of that:
* 48% was re-reading the context on every turn. It grew to 663k tokens over 304 turns, so a late turn cost
  ~13 credits just to re-read it.
* 33% was six prompt-cache rewrites. Each wait of 7–10 minutes outlived the 5-minute cache and re-wrote ~600k tokens,
  at ~300 credits each.

So:
* **Session length and context size drive cost, not effort level alone.** xhigh reasoning also stays in the context
  that every later turn re-reads.
* **Split build from verify** (item 8). A fresh verify session starts near 40k tokens instead of carrying the whole
  build.
* **Know how long the prompt cache lives.** With a 5-minute cache, check a long job every 3–4 minutes: a check at 600k tokens
  costs ~13 credits, a cache rewrite ~300. Where it lives for an hour, start the job in the background and wait for it.
* **Iterate before involving CI.** Every code fix costs a ~15-minute multi-arch CI build before the Mac can redeploy.
  A **dev-image loop** doesn't exist yet. It would build natively on the Mac, `kind load` the image, and pause the
  example Application's auto-sync while iterating. Add it to `scripts/images/` when a verify session expects more
  than one fix cycle. The final verify still runs the CI-built, digest-pinned image (workloads ADR 0002).
* **Use the default context tier.** It compacts; long-context lets a session grow without limit. With item 8 it's
  rarely needed.

**Effort level:** **high** for R steps, **medium** for E steps and **xhigh** for 🔒 design steps. A step that needs something else
says so. The levels chosen for the Kafka and ClickHouse steps, all finished, show how to judge similar ones:

| Finished steps (set on 2026-12-21) | Build session | Verify session | Why |
|---|---|---|---|
| K.4b | **xhigh** | high | the instrument behind every K.6 group and delivery experiment: commit strategies, protocols, static membership, dup/gap evidence |
| K.5a | high | high | follows the platform's `kafka_to_lakehouse.py` path |
| K.5b | **xhigh** | high | new `transformWithStateInPandas` as-of join; exact reconciliation explained by watermark drops |
| K.5c | medium (one session, no split) | — | a known one-line fix in six files; high if the failure doesn't reproduce as expected |
| K.6a | high | high | bounded scripts over levers that already exist; xhigh only if D3/D6 (transactions) misbehave |
| K.6b | **xhigh** | high | P9 and broker-stopping experiments on the shared cluster; the restore logic is written in the build |
| K.7a | high | high | `ch-sink` reuses lake-sink's proven framework |
| K.7b | **xhigh** | high | P10 platform PR, a new Connect image, the exactly-once comparison |
| C.0 🔒 | **xhigh** (one session, no verify) | — | operator choice, data-plane model, auth, sizing |
| C.1 | medium | medium | mechanical, per ADDING-A-PRODUCT.md; high if the pre-1.0 chart needs patches |
| C.2a | **xhigh** | high | security configuration (TLS, access control, NetworkPolicies) on an alpha operator |
| C.2b | high | high | backups and restore drill, Grafana SSO, dashboards |
| C.3 | **xhigh** | high | the OAuth-through-kgateway spike |
| C.4 | high | high | lake access (RustFS web identity, Polaris `DataLakeCatalog`) and SQL clients through kgateway; xhigh if a credential spike fails |

---

## 1. Answers to your questions (with pushback)

### 1.1 Naming
* **karchistrate-platform**: "platform engineering" is the keyword for the roles you're targeting, and it names what the
  repo is: the substrate everything else runs on.
* **karchistrate-workloads**: "workloads" is the Kubernetes term that covers apps, agents, MCP servers, workflows and
  dashboards. `io` reads as I/O, a `.io` domain or interfaces.
* **Brand prefix (revised 2026-12-12, Step 0.2):** the brand is now decided (D3a/D4a, renamed by D60), so repos are
  `karchistrate-<role>` rather than the earlier `autonomous-<role>`. The name identifies itself outside the org URL
  (local clones, forks, Argo CD repo lists), groups the core repos apart from agent-generated app repos, and follows the
  common brand-org pattern (`open-telemetry/opentelemetry-collector`, `hashicorp/terraform-provider-aws`). The same
  prefix names globally unique things: the cloud resource prefix `karchistrate-<env>` (S3 bucket names are global) and the
  GitHub App `karchistrate-builder`. "Autonomous" stays only in the API groups (`autonomous.karchistrate.dev`), where
  it names the API family, not the repo.

### 1.2 GitHub org vs. your contribution heat map (concern resolved)
Contributions to **organization** repos *do* appear on your personal graph when:
1. the commit's author email is verified on your account,
2. the commit is on the repo's default branch (or `gh-pages`),
3. the repo is not a fork, and
4. the repo is public, or you enable **Profile → "Include private contributions"**.

Issues, PRs and PR reviews you make in org repos also count. **Transferring** `devenv` to the org keeps every historical
commit on your graph. Caveat: commits **authored by the agent's GitHub App bot** do not count for you. You get credit for
the PRs you open, review and merge, and for pair-authored commits (`Co-authored-by:`). Keep the personal `devenv` repo
under `senglehardt`, pin the org repos on your profile, and add an org profile README as a showcase.

Why an org is still the right call:
* GitHub Apps can create repositories only in organizations. Repo creation is your SDLC requirement #1.
* Org rulesets, teams for CODEOWNERS, and Copilot Business seats.
* A product-ready namespace.

### 1.3 Repository split: what moves, what stays (confirmed with evidence)
| Path | Verdict | Evidence / reason |
|---|---|---|
| `docker/` | **→ devenv** | Dev-container Dockerfiles. No CI references (the `build-images.yml` path filter assumed earlier no longer exists; verified in 0.1). |
| `docs/README.md`, `docs/kagent.md`, `docs/omo.md` | **→ devenv** | `kagent.md` (old manual install notes) and `omo.md` (Oh-My-OpenCode notes) are personal notes. Platform docs live in `infrastructure/*.md` and `platforms/*/README.md`. `docs/roadmap/` and `docs/adr/` **stay** in the platform repo. |
| `dotfiles/` | **→ devenv** | VS Code and zsh config. |
| `helm/` | **→ devenv** (D39) | Legacy chart cache (old kagent/kmcp/argo tgz files), not referenced. The platform uses `infrastructure/charts/`. |
| `python/` | **→ devenv** | Only `requirements.txt`, used by the dev container. |
| `scripts/configure-{debian,mac}.sh` | **→ devenv** | Workstation bootstrap. |
| `scripts/local_installs/` | **Split** | Platform operator CLIs (kind, kubectl, helm, yq, argocd, kubectl-ate, psql, mcp-inspector, docker) **stay** as `scripts/prereqs/`, because `IDENTITIES.md` and `substrate/grant-access.sh` reference them. Workstation installs (homebrew, python venvs, rust, go, k9s, ohmyopenagent) → devenv. |
| `deprecated/` | **Split by owner; keep, don't delete** (D40) | Audit of its 45 files: `deprecated/infrastructure/{projects,releases/app_of_apps}` (legacy app-of-apps), `deprecated/kind/{argo-cd,keycloak*,scripts/*-DELETE.sh}` and `deprecated/scripts/argocd/argocd-app-of-apps-sync.sh` are **all platform material**, so all 45 stay in `karchistrate-platform/deprecated/`. Today nothing goes to devenv; devenv gets its own `deprecated/` only if a workstation file is retired later. Step 0.4 re-checks the split. |
| `local_mount/` | Stays (gitignored) | kind host-mounted PV data (DB data, later RustFS). On the kind host it also holds the RustFS data with every database backup, and the saved passwords (`local-vaults/`), so it is what a rebuild restores from. (Before 0.1b the RustFS tier had never been deployed there.) |
| `tls.crt`, `tls.key` (untracked) | **Deleted from the workstation** (2026-12-12; copies in the 0.1 backup) | Since 0.3a the key and certificate are kept outside the clone (`~/.local/state/karchistrate/tls/`); since 0.7 the certificate comes from Let's Encrypt. |
| `kind/` | **Stays** | Platform cluster bootstrap. Referenced by platform docs and scripts. |

### 1.4 Is a separate workloads repo right? **Yes.**
* **Different change cadence and blast radius.** Platform changes are rare, reviewed and cluster-wide. Workload changes
  are frequent, and many are agent-authored.
* **Different permissions.** The agentic developer gets *write and auto-merge* on workloads (within rules) and only
  *open PR* rights on the platform. It can never merge a change to its own guardrails.
* **Clean contract.** Workloads consume a **versioned platform contract** (schemas, golden-path charts, policies) instead
  of editing platform files.
* **Portfolio story.** The two-repo split shows you understand platform vs. product-team boundaries (Team Topologies).

**karchistrate-workloads is your tenant**, and it is the default home for everything you and the agents build
(D20). A third class of repos (**generated app repos**) exists only for the exception: an app that needs an
independent lifecycle, a different owner or different visibility. Agents add new units inside karchistrate-workloads
unless a human asks otherwise (Step 7.7).

karchistrate-workloads also holds a top-level **`examples/`** folder: a portfolio of small, self-contained,
script-deployable cases. They show identity and governance with agentgateway, Agent Registry, kgateway, Keycloak,
Agent Substrate and kagent. Phase E builds them first. They later serve as golden-path seeds, eval fixtures and
RAG material for the SDLC agents (§3.2, Phase E).

### 1.5 Bridging Argo CD to workloads without touching `bootstrap/values.yaml` (canonical pattern)
**Pattern: "platform owns tenancy, tenants own delivery."** This is Argo CD's documented multi-tenancy model plus
**sync impersonation** and **admission policies**.

**Corrected in 1.1** ([ADR 0014](../adr/0014-workload-tenancy-and-delivery-contract.md); it has the reasons and the trial). The first version had the tenants in this repo, one static
`<env>-tenants.yaml` in the include list, and namespaces by prefix only. This repo is public and other people install it, the include list is gone since 1.0c, and
kagent, Strimzi and Spark need the namespaces by name before they start.

> **Terminology.** Throughout this plan, *tenant* means a **workload tenant**: a team or repo (e.g.
> karchistrate-workloads) that delivers into **one** platform installation, within grants the platform owns. It is
> **not** a paying customer. Offering the platform to customers as a SaaS (**customer tenancy**) is Phase S. Phase S
> may *use* workload tenants as one way to isolate customers, but the two concepts are separate.

```mermaid
flowchart LR
  subgraph C[configuration repo of the installation, private]
    T[&lt;env&gt;/tenants/&lt;tenant&gt;/tenant.yaml<br/>grants: namespaces, kafka prefix, index pattern,<br/>keycloak roles, buckets, egress, autonomy ceiling]
  end
  subgraph P[karchistrate-platform repo, no tenant]
    ROOT[root chart<br/>infrastructure/environments]
    POL[policies/ VAP guardrails<br/>schemas/ contract]
  end
  subgraph W[karchistrate-workloads repo]
    U[apps/*, agents/*, mcp/*, services/*, systems/*<br/>each with deploy/envs/&lt;env&gt;/]
  end
  T -- deploy-argo-cd.sh: validated, into the values --> ROOT
  ROOT -- before all products --> BASE[base: namespaces, quotas, netpol baseline,<br/>account tenant-x/deployer + RBAC]
  ROOT -- after all products --> DEL[delivery: roles in product namespaces,<br/>AppProject tenant-x, ApplicationSet of the units]
  ROOT -- names of the namespaces --> PROD[kagent, Substrate, Strimzi, Spark]
  DEL -- git directories of the tenant repo --> APPS[one Application per unit per env<br/>project = tenant-x, syncs AS the tenant's account]
  APPS --> U
  POL -.enforced at admission.-> APPS
```

* **No tenant is in this repo, and none is the default.** An installation's tenants are in its configuration repo (since 1.0c, private), next to its
  settings. This repo has the schema, the charts, the policies and an example that nothing deploys.
* **A tenant or a grant is a change in the configuration repo and a run of `deploy-argo-cd.sh`,** like every setting. A workload is a folder in the tenant's repo;
  a new unit also needs a line for its namespace in the tenant document. `bootstrap/values.yaml` stays platform-only, as you wanted.
* The root chart renders the ApplicationSets of the tenants from a template. They hard-code `project: tenant-<name>`. The workloads repo
  can't choose its project, so it can't escalate.
* **A namespace with agents has only agents.** Substrate's worker pod has nearly the rights of the node, and its image is a field of the `WorkerPool`. So the
  platform creates the `WorkerPool`s, and MCP servers get a namespace of their own.
* **AppProject `tenant-x`:** `sourceRepos` limited to the tenant's repos, destinations limited to the tenant's namespaces
  (plus narrow shared namespaces, below), `clusterResourceWhitelist: []` (as in the existing `keycloak-tenant` project),
  and `destinationServiceAccounts` (**sync impersonation**). Argo CD applies a tenant's manifests *as the tenant's
  ServiceAccount*, not as the all-powerful controller.
* **Integrations that must land in platform namespaces** (`KeycloakOIDCClient` in `keycloak`, `KafkaTopic`/`KafkaUser`
  in `kafka`). The tenant SA gets a Role there for **only those kinds**, the same as the existing jaeger → `kgateway-system`
  pattern. A **ValidatingAdmissionPolicy** (VAP) enforces *names and contents* from the tenant's grants: topic prefix,
  ACLs only on its own topics, client-ID prefix, allowed redirect hosts, and service-account realm roles ⊆ granted roles.
* **A broken tenant can't stop the platform:** nothing in the platform's waves waits for anything of a tenant.
* **Alternative (D8):** "Applications/ApplicationSets in any namespace", where tenants ship their own ApplicationSets into
  `argocd-tenant-x`. That is more flexible but has more moving parts. Adopt it when a second human team exists.

### 1.6 Where do integrations live? **Grants in the platform, claims in workloads, enforcement in the cluster.**
| Concern | Lives in | Example |
|---|---|---|
| **Capability** (how Kafka/Keycloak/CNPG/OpenSearch are offered) | platform | the products themselves, plus golden-path charts published as OCI |
| **Grant** (what a tenant *may* use) | the installation's configuration repo, `<env>/tenants/<t>/tenant.yaml`, one per environment (🔒 human-reviewed); the schema is in the platform | `kafka.prefixes: [wl.]`, `opensearch.indexPatterns: [wl-*]`, `keycloak.realmRoles: [...]`, `autonomy: A3` |
| **Claim** (what a workload *does* use) | workloads unit `deploy/` | a `KafkaTopic wl.sdlc.requests.v1`, a CNPG `Cluster`, a `KeycloakOIDCClient wl-ledger-ui` |
| **Guardrail** (claim ⊆ grant; safe defaults) | platform `policies/` → VAP in cluster, and the same policies in workloads CI | deny a topic outside the prefix; deny deleting a CNPG Cluster without an approval annotation |

This gives a human-in-the-loop point you can *see*: **raising a grant is a PR in the configuration repo** (an agent may open it but never
merge it) and a run of `deploy-argo-cd.sh`. Everything inside a grant is self-service.

**Platform refactors this requires (Phase 1).** Several platform integrations are currently imperative or keyed by
namespace lists. They block tenant self-service:
* Keycloak service-account roles and the device grant run through `sync-keycloak-realm.sh`. **Done in 1.4a,** with a small reconciler
  instead of keycloak-config-cli ([ADR 0015](../adr/0015-keycloak-realm-reconciler.md)).
* The Jaeger OTLP allow-list, gateway `allowedRoutes`, and the RustFS web-identity ConfigMap and `iam.yaml` are
  per-namespace lists. Fix: label/selector-driven, generated from tenant grants.
* OpenSearch roles live in the central securityconfig. Fix: generate one role per tenant index pattern.
* **CNPG backups (important):** `cnpg-backups.sh` has a **hardcoded database list** and detects backups from **host
  storage**. Tenant databases get no generation/restore logic. This must become GitOps-native before the
  database-restore agent (Phase 9) can work.

### 1.7 Agent vs. tool vs. workflow: the core design rule
> **Deterministic process → Argo Workflow. Judgment → agent. Side effect → tool (MCP). Permission → gateway and data layer.
> Destructive action → approval-gated workflow, never a bare tool.**

Pushback: don't build the SDLC as one autonomous agent looping on its own. Build a **workflow state machine with agent
steps**. You get retries, idempotency, audit, budgets, HITL `suspend` gates, and a clean place to stop a run. Agents
fit open-ended work (planning, coding, reviewing, diagnosing). Use fully autonomous agents where the process isn't
known in advance, such as SRE triage.

| Responsibility | Type | Notes |
|---|---|---|
| Intake → structured spec, clarifying questions | **Agent** (Planner, R-model) | output: `AppSpec` (validated JSON) |
| Scaffold repo/unit from spec | **Tool** (deterministic scaffolder) | no LLM; renders the golden path |
| Create repo | **Tool** (official GitHub MCP `create_repository`, allow-listed to one agent) | GitHub App installation token |
| Implement / fix code | **Agent** (Coder, harness in Substrate sandbox) | runs tests inside the sandbox |
| Open PR, comment, merge | **Tools** (GitHub MCP, restricted toolset) | merge is rule-bound (Phase 7) |
| CI (build, test, scan, sign, policy) | **GitHub Actions** (not an agent) | agents can't edit `.github/workflows` (App lacks `workflows` permission) |
| Review | **Agent** (Reviewer, different model family from the Coder) | structured verdict |
| Deploy | **Argo CD** (GitOps, not a tool call) | |
| Verify deploy / e2e | **Agent** (Verifier) + **tools** (argocd MCP read, workflows MCP submit e2e template) | |
| Revert on failure | **Workflow** step (deterministic revert PR) | then loop to the Coder with a bounded attempt count |
| Notify / ask approval | **Service** (HITL hub) + **tool** (`hitl-mcp`) | |
| DB restore | **Approval-gated WorkflowTemplate** | the agent *requests*; you approve; the workflow executes |

### 1.8 What kagent (and the platform) already gives you vs. what to build
**Already available:**
* **kagent 1.0 core:**
  * declarative Agents and AgentTemplates
  * **Harness** types `kagent | claude | codex | byo` on Agent Substrate (gVisor sandbox, per-actor JWT, egress allow-list)
  * long-term **memory** and **compaction** per Harness
  * agents-as-tools (A2A)
  * `ModelConfig`/`ModelProviderConfig` (OpenAI, Anthropic, Bedrock, Gemini, Azure, Ollama, …)
  * `EgressPolicy` with credential injection
  * prompt library
  * scheduled runs
  * `RemoteMCPServer` with `actorJwt` or `tokenPassthrough`
* **kagent-tools** (deployed, 0.3.0): Kubernetes get/describe/events/logs, Helm, Istio, Argo Rollouts, Cilium,
  Prometheus, utils. *Verify the exact list in Step 6.0.*
* **kagent contrib:** `github-mcp-server` (official GitHub server, includes `create_repository`, PR and review tools),
  `mcp-grafana`, `k8sgpt-mcp-server`, `context7`.
* **Platform:** the OpenSearch MCP and ML MCP (RAG), the Agent Registry MCP (read-only), agentgateway (MCP tool
  authorization, LLM egress, JWT/CEL), Argo Workflows and Argo Events (Kafka, webhook, JetStream), Alertmanager.

**Build (Rust unless noted):**
| MCP server / service | Why it doesn't exist / why build |
|---|---|
| `platform-mcp` | Validate claims against grants, list capabilities, render golden path, **explain policy denials**. Agents shift-left instead of failing CI. |
| `cnpg-mcp` | CNPG status, Barman backup/WAL health, **recoverability window**, preflight "would this action break restore?". |
| `kafka-mcp` | Topics, consumer lag, redacted sampling, produce only to the tenant prefix. |
| `workflows-mcp` | Submit allow-listed WorkflowTemplates, get status and logs. Evaluate community servers first. |
| `hitl-mcp` + HITL hub service | notify, request approval, ask a question. Channel-agnostic. |
| `matrix-bridge` service | Matrix rooms ↔ HITL hub ↔ agents (`matrix-rust-sdk`): multiplayer conversations, ambient listening, reactions as approvals (§1.12). |
| `agent-waker` service | Kafka (CloudEvents) → filter → A2A agent invocation or Workflow submit. Idempotent, rate-limited, DLQ. |
| `copilot` BYO harness | A thin Rust **adapter** wrapping the Copilot SDK behind kagent's BYO harness contract, so Copilot runs in the cluster. Not a harness from scratch (§1.11a). |
| `charter` compiler CLI | Agent/MCP governance config documents → kagent and agentgateway objects (§1.13, §1.16). |

**Adopt, don't build:** the GitHub MCP (toolset-restricted), an Argo CD MCP (evaluate `argoproj-labs/mcp-for-argocd`; read
plus sync of tenant apps only), mcp-grafana, kagent-tools (read-mostly).
**Pushback on a Keycloak MCP:** don't give agents identity-admin tools. Identity changes go through Git claims
(`KeycloakOIDCClient`) under VAP guardrails. The only Keycloak tool worth building is a *test-token minting* tool for e2e
tests in non-prod.

### 1.9 MCP language recommendation: **Rust primary, Go when extending Go ecosystems, Python only to adopt.**
* **Rust** (`rmcp`, the official MCP Rust SDK, with streamable HTTP; `kube-rs`; `rdkafka`; `axum`; `opentelemetry`)
  * Strong for long-running servers and Kafka consumers: low memory (many pods on kind), no GC pauses, and a type
    system that keeps tool schemas honest.
  * The Copilot SDK ships a **Rust SDK**, so Rust covers the custom harness too.
  * Differentiating on a résumé, and it's the language you'll stay motivated in. That counts over a month-long project.
* **Go** (official MCP Go SDK): the right choice when contributing **upstream** (kagent, kagent-tools, agentgateway
  controllers are Go) or writing controllers with controller-runtime. Use it for upstream PRs, not for your own servers.
* **Python FastMCP:** fastest to prototype, but adds a third runtime and supply chain. Use it only when wrapping a
  Python-only library.
* **Shared crates** (built in Phase 4) remove Rust's boilerplate tax: `ae-mcp` (rmcp server scaffold, auth middleware,
  tool side-effect metadata), `ae-events` (CloudEvents, Kafka, schema validation, OTel), `ae-auth` (Keycloak client
  credentials, token cache).

### 1.10 Model routing per task, and the memory problem
Your concern is right: provider-side state is not portable. This includes OpenAI `previous_response_id`, Copilot
sessions, and any vendor "threads". The fix is architectural:
1. **One agent = one model profile.** "Different LLMs for different tasks" means different agents or sub-agents (or
   workflow steps), not switching models mid-conversation.
2. **Hand off through artifacts, not transcripts.** Steps exchange *structured, model-neutral artifacts*: `AppSpec`
   JSON, plan markdown, PR diff, test report, verdict JSON. Each is stored in Git or Kafka. Any model can pick up from
   an artifact.
3. **Long-term memory is text plus embeddings** in a store you own. kagent's Harness memory uses an embedding
   `ModelConfig`. Memory is portable across *chat* models. Only the **embedding model is pinned per memory store**, and
   changing it means re-embedding.
4. **Config file: `models/model-policy.yaml`** in workloads, compiled into kagent `ModelConfig` references per agent.
   All API providers route through **agentgateway** for keys, budgets, rate limits, cost metrics and traces.
   Profiles can be **overridden per environment**. That is how "Copilot in the cluster on kind" (D30), the optional
   Ollama models (kind) and the AWS Bedrock option (EKS) are expressed. The file
   is a compile-time config document, **not a Kubernetes CRD** (§1.16).

```yaml
apiVersion: config.autonomous.karchistrate.dev/v1alpha1   # compile-time config document, not a CRD (§1.16); karchistrate.dev per D60
kind: ModelPolicy
metadata: { name: workloads }
spec:
  profiles:
    reasoning-high: { primary: anthropic/claude-opus, fallback: [openai/gpt-5], maxContextTokens: 200000, usdPerRunCap: 5 }
    coding:         { harness: copilot-sdk, auth: byok, primary: anthropic/claude-sonnet, usdPerRunCap: 10 }   # custom BYO harness
    review:         { primary: openai/gpt-5, mustDifferFrom: coding }        # model-family diversity
    fast-cheap:     { primary: openai/gpt-5-mini, fallback: [anthropic/claude-haiku] }
    embedding:      { primary: openai/text-embedding-3-large, pinned: true }
  environments:                     # per-env overrides; base profiles = Anthropic/OpenAI APIs via agentgateway
    kind:
      coding:     { harness: copilot-sdk, auth: copilot-subscription, model: auto }   # Copilot runs in the cluster (D30)
      fast-cheap: { primary: ollama/qwen3-coder, fallback: [openai/gpt-5-mini] }      # optional self-hosted LLM (D35)
    dev:  {}                        # optional: reasoning-high: { primary: bedrock/anthropic.claude-opus }  (AWS-hosted, D35)
    prod: {}
  tasks:
    sdlc.plan: reasoning-high
    sdlc.code: coding
    sdlc.review: review
    sre.triage: { profile: fast-cheap, escalateTo: reasoning-high, when: "confidence < 0.7" }
  memory:
    stores:
      - { name: sdlc, scope: system, embedding: embedding, ttlDays: 90 }
```
*(Model names are placeholders. Pin real IDs in Step 3.2.)*

### 1.11 GitHub Copilot inside Kubernetes: options and recommendation
| Option | Where it runs | Pros | Cons |
|---|---|---|---|
| **A. Copilot SDK BYO harness** (Rust) on Substrate | your cluster, gVisor sandbox | Copilot's agent loop (planning, edits, tools) under your egress and identity controls; a portfolio centerpiece; can be upstreamed | kagent's BYO contract is "private" (may change); Copilot seats are per *user*, so the token is yours, injected at egress so the sandbox never sees it |
| **B. Copilot SDK + BYOK through agentgateway** | your cluster | same loop, but every LLM call goes through your gateway (cost, policy, traces) | doesn't use your Copilot subscription |
| **C. Copilot coding agent** (assign an issue to @copilot) | GitHub-hosted | zero infra; good fallback | not in your cluster; less control |
| **D. kagent `claude`/`codex` harness** | your cluster | **no code to write**; available today | not Copilot |

**Decision (D13, re-revised 2026-12-06): build option A, so Copilot runs in the cluster.**

> **Terminology:** "custom harness", "BYO harness" and "custom runtime" all mean the same artifact. It is our own
> container image, registered with kagent through a `Harness` with `spec.byo: {}`, and it implements kagent's BYO
> harness contract. The agent *loop* inside it (planning, file edits, built-in tools) is Copilot's, from the Copilot
> SDK. The *adapter* around it is ours. Full anatomy in §1.11a.
1. **Baseline (immediately):** option D. kagent's built-in `claude`/`codex` harness gets the SDLC loop working while
   the custom runtime is built.
2. **Target (Steps 3.3 → 3.4):** option A, a **custom Rust harness** on the Copilot SDK that implements kagent's BYO
   harness contract. It runs as a kagent Agent on Agent Substrate (gVisor sandbox, per-actor identity, egress
   allow-list). Your Copilot token is injected at Substrate's egress gateway, so the sandbox holds only a placeholder
   (D30a).
3. **Same harness elsewhere:** in BYOK mode (option B), the same harness calls Anthropic/OpenAI through agentgateway.
   That serves dev/prod EKS, where Copilot is not used (D30, D34). AWS Bedrock is an EKS option (D35).
4. **Option C** (the GitHub-hosted Copilot coding agent) stays an optional outsourced-Coder experiment.

**Risk:** kagent's BYO contract is "private" and may change. Step 3.3 is a 🔒 spike with a go/no-go. The workflow
keeps the Coder pluggable, so the built-in harness remains a fallback.

**Licensing:** for a sold product, customers bring their own Copilot Business seat or BYOK. Never resell your seat.

**Other agents.** Declarative kagent agents (Planner, Reviewer, guardians) use API models: OpenAI and Anthropic, plus
the **optional Ollama** models on kind (self-hosted on the Mac, D35). In EKS they can use AWS Bedrock.

### 1.11a Anatomy of the Copilot BYO harness: an adapter, not a harness built from scratch
**Bottom line:** we are **not** writing an agent harness. There's no planning loop, prompt engineering for tool use,
file-editing engine or model client of our own. Two mature pieces already exist:
* **kagent + Agent Substrate:** the control plane, sessions, sandbox, identity and egress.
* **The Copilot SDK:** Copilot's production agent runtime, the same engine as the Copilot CLI, available as the
  `copilot-sdk` Rust crate with the runtime bundled.

We **bring our own image** (kagent calls this "BYO") that **wraps the Copilot SDK in a thin adapter** speaking kagent's
runtime contract.

#### Who provides what
| Layer | Provided by | What it does | Our effort |
|---|---|---|---|
| Control plane: Agents, Sessions, revisions, A2A gateway, UI, task history | **kagent** (existing) | compiles `Agent` + `AgentTemplate` + `Harness` into a revision; routes A2A to the actor; persists tasks | none, just configuration |
| Sandbox and runtime host | **Agent Substrate** (existing) | gVisor sandbox, per-actor JWT, egress allow-list with credential injection, `/data` durable directory, suspend/resume snapshots | none, just configuration |
| Agent loop: planning, file edits, built-in tools (shell, edit, search), model calls | **Copilot SDK / Copilot runtime** (GitHub/Microsoft) | the "brain" and hands of the coding agent | none; we pin a version |
| **Adapter** (the BYO image) | **us**, in Rust | translates between kagent's contract and Copilot SDK sessions | **this is the work** |

#### How it's registered (no code needed for this part)
```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: Harness
metadata: { name: copilot, namespace: <agent-namespace> }
spec:
  byo: {}                                   # "bring your own" image instead of kagent/claude/codex
  workload:
    image: ghcr.io/karchistrate/copilot-harness@sha256:<digest>   # BYO requires a digest-pinned image…
    command: ["/copilot-harness"]                           # …and an explicit command
  substrate:
    workerPoolRef: { name: <pool> }
---
apiVersion: api.kagent.dev/v1alpha3
kind: Agent
metadata: { name: sdlc-coder, namespace: <agent-namespace> }
spec:
  harnessRef: { name: copilot }             # same namespace as the Agent
  template: { ref: { name: sdlc-coder } }   # AgentTemplate: prompt, MCP tool bindings, skills
```
Platform owners manage the `Harness` (runtime policy). Agent authors manage the `AgentTemplate` (behaviour). kagent's
docs describe exactly this split. For BYO images the template may omit model configuration, because the Copilot
runtime chooses the model.

#### What the adapter must implement (from kagent's architecture docs, verified in Step 3.3)
| Contract point | Requirement | Source in `kagent-dev/kagent` |
|---|---|---|
| Startup / configuration | Read the `KAGENT_BOOTSTRAP_JSON` descriptor. Fetch and verify the revision's **bootstrap bundle** from the control plane (`kagent-bootstrap` JWT audience). Save it at `/data/kagent/bootstrap/bundle.pb` **before** becoming ready. Reuse it after restarts and restores. The bundle holds the compiled config (an `ADKConfig` ProtoJSON: prompt, MCP tools, skills) and the Agent Card. | `docs/architecture/configuration-and-compilation.md` (Configuration delivery), `process-configuration.md`, `proto/kagent/config/v1/adk.proto` |
| A2A endpoint | Serve the actor's **A2A gRPC on port 80** (private; reached only through Substrate's router from the kagent controller). Map A2A tasks and messages onto Copilot SDK sessions and turns, and stream progress and the final answer back. | `runtime-and-lifecycle.md` (Runtime boundaries), `a2a-transports.md` |
| Readiness | HTTP **`/readyz` on port 8081**, ready only after the bundle is materialized and the Copilot runtime has started. | `runtime-and-lifecycle.md` |
| State | Keep the workspace (cloned repos), Copilot session state and caches under the **`/data` DurableDir**, so suspend/resume snapshots and forks preserve them. | `runtime-and-lifecycle.md` |
| Tools (MCP) | Turn the bundle's MCP tool bindings (the Agent's `RemoteMCPServer`s, behind agentgateway with actor JWTs) into Copilot SDK tool definitions. Restrict Copilot's built-in tools to what the charter allows. | `mcp.md`; Copilot SDK tool configuration |
| Credentials | Send a **placeholder** credential header on egress requests; Substrate's gateway swaps in the real secret (your Copilot token on kind, D30a), so the sandbox never sees it. Custom BYO clients must supply their own placeholder. | `credential-injection.md` |
| TLS trust | Honour the egress trust bundle at `/run/kagent/egress/trust-bundle.pem`. kagent sets the standard CA environment variables. The Copilot runtime's HTTP clients must use them; verify in 3.3. Overriding those variables in the Harness is rejected. | `credential-injection.md` |
| Network | Use full DNS names (`*.svc.cluster.local`) for every endpoint. Substrate permits DNS only for hostnames in the egress policy. | `runtime-and-lifecycle.md` |
| Human-in-the-loop | Custom BYO runtimes **manage their own tools**, so kagent's built-in ask-user tool isn't inherited. Map Copilot SDK **permission requests** (e.g. "run this shell command?") to kagent/A2A approvals or questions, and from there to the HITL hub. | `human-in-the-loop.md` |
| Telemetry | Emit OTLP traces and metrics with `kagent.runtime=byo` and the GenAI semantic-convention attributes, so Copilot turns look like every other agent's in Jaeger and Grafana. | `telemetry-contract.md` |
| Not supported for BYO (today) | Structured output (JSON-schema answers) is not supported for BYO harnesses. The SDLC artifacts (AppSpec, verdicts) are validated by the workflow, not the harness. | `structured-output.md` |

```mermaid
sequenceDiagram
  autonumber
  participant C as kagent controller
  participant S as Substrate (router, egress gateway)
  participant H as copilot-harness (our adapter, in the sandbox)
  participant R as Copilot runtime (copilot-sdk, in-process)
  participant G as GitHub Copilot API
  participant M as MCP servers via agentgateway
  H->>C: startup: fetch bootstrap bundle (kagent-bootstrap JWT)
  H->>H: save /data/kagent/bootstrap/bundle.pb, start runtime, /readyz OK
  C->>S: A2A task for session (mTLS, SPIFFE)
  S->>H: A2A gRPC :80
  H->>R: create/resume Copilot session (workspace under /data), send prompt
  R->>S: model call with placeholder token
  S->>G: real Copilot token injected (kind) / BYOK via agentgateway (EKS)
  R->>H: tool call request (MCP tool or built-in tool permission)
  H->>M: MCP call (actor JWT injected by Substrate)
  M-->>H: result
  H-->>R: tool result / approval decision
  R-->>H: streamed progress + final answer
  H-->>S: A2A task updates
  S-->>C: task complete (kagent persists history)
```

#### What we explicitly do **not** build
* an agent loop, planner, or code-editing engine (the Copilot runtime has them)
* a model client or prompt format per provider (the Copilot runtime; BYOK covers Anthropic/OpenAI/Bedrock in EKS)
* sandboxing, identity, credential storage or egress control (Substrate)
* session storage, the A2A gateway, UI or task history (kagent)

#### Size, location, versioning
* **Expected size:** a small Rust service, very roughly 1.5–3k lines plus tests. The bulk is the A2A↔SDK mapping,
  tool bridging and the approval mapping. Step 3.3 replaces this estimate with a measured one.
* **Location:** `karchistrate-workloads/harnesses/copilot/` (see §3.2), built by workloads CI for linux/amd64 and
  linux/arm64, digest-pinned in the `Harness`.
* **Pinned versions:** `copilot-sdk` crate (and its bundled runtime), kagent release, A2A/proto definitions. kagent
  doesn't support mixed controller/runtime versions for ADK-based images, and the BYO contract is described as
  private. So **every kagent upgrade re-runs the harness conformance tests** (UPGRADING.md gets a "BYO harness" row),
  and the image is rebuilt when they fail.
* **Two auth modes, one image:** `copilot-subscription` (kind, D30) and `byok` (Anthropic/OpenAI through agentgateway,
  or Bedrock; dev/prod, D34).

#### Fallback
If the 3.3 spike finds the contract unstable, or the Copilot runtime incompatible with the sandbox (arm64, TLS trust,
egress), the Coder keeps using kagent's built-in `claude`/`codex` harness. The workflow treats the Coder as a pluggable
step, so nothing else changes.

### 1.12 Chat interface: Matrix for conversation, small web pages for approvals; no Open WebUI (D14)
**Open WebUI is dropped.** Its license (BSD-3 plus a branding-protection clause) is not OSI open source. Nothing in
this plan needs a capability that only Open WebUI has.

**Does Matrix solve the chat problem? Mostly yes.**

**Matrix in plain terms.** Matrix is an open chat *protocol*, like email:
* A **homeserver** is the server that holds accounts, rooms and message history and syncs them to apps, like an email
  server. We'd run one inside kind.
* **Synapse** is the original, most widely used homeserver (Python, by Element). **tuwunel** is a lighter alternative
  written in Rust.
* **Element** is the chat app you actually look at (web, iPhone/Android, desktop), like Gmail or Outlook to an email
  server.

**How multiplayer works.**
1. A **room** is a shared conversation. You, invited collaborators (Keycloak users), and agents (bot accounts such as
   `@sre-agent:karchistrate.dev`, driven by the `matrix-bridge`) are members.
2. Every member sees the **same timeline** in Element: everyone's messages, the agent's replies, threads, and
   reactions. That is where the messages shared across players appear. The room *is* the shared view.
3. Mention an agent (`@sre-agent restore to 13:55?`), or let a recovery-aware agent listen ambiently and interject.
4. Agents post alerts or approval requests into the room. Your phone gets a push notification, and an approval is a
   reaction or a link to the HITL hub page.
5. Room history stays on the homeserver. The bridge also writes an audit copy to Kafka/OpenSearch.
6. Anything that isn't conversation (run timelines, diffs, costs, traces) is linked from the messages: the HITL hub
   page, Argo Workflows, GitHub, Grafana and Jaeger.

Here's what Matrix covers and what it doesn't:

| Need | Matrix | Gap filler |
|---|---|---|
| Multiplayer, async human ↔ human ↔ agent conversation (the Rogo-style room, §1.15) | ✅ rooms, threads, mentions, read receipts; a bot is a room member | — |
| Proactive, agent-initiated alerts that reach your phone | ✅ Element X (iOS/Android/desktop); push works with self-hosted homeservers through Element's push gateway | ntfy and email stay as simple fallback channels |
| SSO with Keycloak | ✅ Synapse OIDC, or Matrix Authentication Service (MAS) for Element X's native OIDC login; verify in 8.1 | — |
| Agents as participants | ✅ `matrix-rust-sdk` (Apache-2.0, Rust, E2EE supported) for a bridge service | — |
| Streaming answers | ⚠ partially: bots stream by editing a message | acceptable |
| One-click approvals with forms | ⚠ no standard interactive buttons; use reactions (✅/❌) or reply commands | a link to the HITL hub's **approval page** (Keycloak SSO, step-up) |
| Rich run detail: tool calls, diffs, cost, timeline | ❌ | links to the HITL hub run page, Argo Workflows UI, GitHub PR, Grafana, Jaeger |
| 1:1 "chat with this agent" with session history | ⚠ possible via DM rooms | the existing **kagent UI** already does this |
| Slack, SMS and other channels later | ✅ bridges (mautrix-slack etc.), or HITL hub adapters | — |

**Do we need a custom React chat app? Not now (D33 ★).** Use:
* **Matrix (Element clients)** for conversation and notifications
* **kagent UI** for 1:1 agent sessions
* **a few server-rendered pages** in the HITL hub (Rust axum + htmx; no SPA) for approvals and run details

Revisit a custom "agent console" (React, or an Element widget embedded in a room) only for the product (Phase 11).

**Element clients** are deployed and configured in Step 8.3 (nothing Matrix-related exists on the platform yet).

**Homeserver (decided in Step 8.1):**
* **Synapse** (AGPL-3.0, the most mature, native sliding sync for Element X, OIDC/MAS)
* **tuwunel** (Rust, Apache-2.0, light footprint, active; SSO and Element X support must be verified)

Both are OSI open source. For selling the product, AGPL obligations apply to modifications of Synapse itself.

**Architecture stays channel-agnostic.** The **HITL hub** (Phase 5) owns notifications, approvals, threads and audit,
and talks to Kafka. Channels are adapters:
* **v1:** ntfy (phone push) and email (Mailpit on kind, SES on AWS)
* **v2:** Matrix via a Rust `matrix-bridge` service (Phase 8)
* **later:** Slack, voice (Amazon Connect)
* **last step of the plan:** SMS, which needs 10DLC registration (Step 12.1)

### 1.13 Governance, policy, identity, registry: "Agent Charter" pattern
Every agent and MCP server gets a **charter** (agents) or **manifest** (MCP): a small YAML file, reviewed by a human and
compiled into the enforcement points that already exist.

```yaml
# agents/sdlc-coder/charter.yaml: compile-time config document, not a CRD (§1.16)
apiVersion: config.autonomous.karchistrate.dev/v1alpha1
kind: AgentCharter
metadata: { name: sdlc-coder, owner: senglehardt }
spec:
  purpose: "Implement features from an approved AppSpec in a sandbox and open PRs"
  autonomy: A2                      # A0 observe · A1 recommend · A2 act w/ approval · A3 act+notify (reversible only) · A4 autonomous within budget
  triggers: [ { workflowStep: feature-delivery/implement } ]
  model: { task: sdlc.code }        # -> models/model-policy.yaml
  tools:
    - { server: github, tools: [get_file_contents, create_branch, push_files, create_pull_request], sideEffect: write-reversible }
    - { server: platform, tools: [validate_claims, render_golden_path, explain_denial], sideEffect: read }
  egress: [ "https://api.github.com", "https://api.githubcopilot.com" ]   # compiled to Substrate EgressPolicy; Copilot token injected at egress (kind)
  data: { opensearch: [ "platform-docs-*:read" ] }
  environments: { kind: allow, dev: allow, prod: deny }
  budgets: { usdPerRun: 10, usdPerDay: 30, maxIterations: 4, wallClockMinutes: 60 }
  hitl: { approvalsRequiredFor: [ destructive, prod, grant-escalation ] }
  risk: { untrustedInputs: [issue-text, pr-comments], privateData: false, exfilPaths: [github] }  # "lethal trifecta" check
```
* **Compiler** (Rust CLI, Phase 5) generates the kagent `Agent`, `RemoteMCPServer`, Substrate `EgressPolicy`,
  agentgateway route/tool authorization **and LLM token budgets**, and an Agent Registry entry. It fails CI if the
  charter exceeds the tenant's grants or platform policy. It flags agents that combine all three of private data,
  untrusted input and an exfiltration path.
* **Enforcement layers:** existing AUTH.md layers 1–5, plus **admission** (VAP) and **approval-gated workflows**.
* **Human-in-the-loop process:**
  * CODEOWNERS on `agents/*/charter.yaml`, `mcp/*/mcp.yaml`, `.github/`, `policies/`, and `tenants/` in the
    configuration repo.
    Rulesets make those paths **never auto-mergeable**.
  * Agents may *propose* charter or grant changes. Only you approve them.
  * Autonomy above A2 in any env, and anything in prod, requires your approval.
* **Kill switches:** per agent (charter `enabled: false` → no egress, Agent scaled to 0); global (an agentgateway policy
  denying `actor/*`); identity (suspend the GitHub App).
* **Known platform gap to plan around:** authorization is per **atespace/namespace**, not per Agent (substrate TODO).
  Until upstream fixes it, **put agents that need different privileges in different namespaces**. Contributing per-agent
  authorization (or an OpenFGA-backed authorizer for kagent's scoped-authorization design, EP-1270) upstream is a
  strong portfolio item.

### 1.14 Event-driven backbone
* **CloudEvents 1.0 on Kafka**, with W3C `traceparent` propagated so a single trace runs from event to agent to tool.
* Topic naming: `<tenant>.karchistrate.dev.<event>.v<N>`. Examples: `wl.sdlc.requests.v1`, `wl.sdlc.run-events.v1`,
  `wl.hitl.approvals.v1`, `platform.alerts.v1`, `platform.audit.agent-actions.v1`.
* **Two wake paths:**
  * **Argo Events** (Kafka EventSource → Sensor → Workflow) for workflow-shaped reactions. This is already on the
    platform and needs no code.
  * **`agent-waker`** (Rust) for invoking agents directly, with idempotency (CloudEvent `id`), concurrency limits, budget
    checks, DLQ and per-binding identity.
* **Platform → Kafka bridges with no code:**
  * Alertmanager → Argo Events webhook → Sensor Kafka trigger (`platform.alerts.v1`)
  * Kubernetes events exporter → Kafka
  * Argo CD notifications → webhook → Kafka
* **Ambient agents:** kagent scheduled runs (cron), Kafka subscriptions (waker), alert subscriptions. Agents and MCP
  servers are reused by *binding* the same agent to several triggers in config, not by copying them.

### 1.15 Recovery-aware agents: the general capability (Postgres is only the first example)
**The goal (from the Rogo demo).** Humans and an agent work together in a multiplayer chat during an incident. A
client has apparently lost its entire cloud state. The humans tell the agent to do something, but the agent sees that
a **recovery opportunity** still exists and speaks up before anyone acts in a way that would destroy it. The plan
treats this as a **platform capability**, not a database feature: *any* agent that acts on, or listens to
conversations about, stateful systems must know what is recoverable, to when, and which actions would foreclose
recovery.

**Four building blocks:**
1. **Recovery inventory (continuously computed).** For every tenant and app, which state exists, where its recovery
   source is, and the **recoverability window**:
   * **Declarative state is in Git.** GitOps is itself a recovery mechanism: the whole cluster configuration can be
     rebuilt from the platform and workloads repos (Step 0.3b proves it).
   * **Data stores:**
     * CNPG/Barman: base backups plus WAL, giving PITR
     * object storage (RustFS/S3): versioning and replication
     * Kafka: retention, so events can be replayed
     * OpenSearch: snapshots (the `repository-s3` plugin is already baked in)
     * Keycloak: its CNPG DB
     * Agent Substrate: snapshots
   * **Identity and secrets:** the vault/AWS SM, and in-cluster generated keys (substrate). The latter are
     *not* recoverable; rebootstrap is required.
2. **Pre-action risk evaluation.** Classify every proposed action by reversibility, and flag **recovery-foreclosing**
   actions:
   * deleting backups or buckets, shortening retention, or pruning base backups needed for a target time
   * deleting a namespace, Cluster or PVC whose reclaim policy is `Delete` before a verified backup
   * reusing or changing a Barman `serverName`/destination, disabling archiving, `pg_resetwal`
   * rotating or deleting keys that backups depend on
   * Git force-pushes or history rewrites
   * `terraform destroy`
3. **Conversation awareness (ambient).** In multiplayer Matrix rooms (§1.12), the `matrix-bridge` hands relevant human
   messages to a recovery-aware agent. That agent interjects when it spots a foreclosing action *or* a recovery
   opportunity, for example: *"Before you recreate the namespace: its PVs use `Delete`; the last base backup is 3 h old
   and WAL archiving is healthy to 14:02. I can restore to 13:55 into a new cluster. Approve?"*
4. **Approval-gated recovery workflows.** The agent proposes; you approve (HITL hub, Matrix reaction or approval page);
   a deterministic WorkflowTemplate executes, verifies and reports.

**Guardrails beat advice:**
* golden-path stateful resources carry Argo `Prune=false`/`Delete=false`
* VAPs deny deleting protected state (CNPG `Cluster`/`ObjectStore`/`Backup`/`ScheduledBackup`, PVCs, buckets) without
  a valid approval annotation
* scheduled **restore drills** prove recovery works, so the agent can say *"restore last verified 2 days ago"*

**Postgres is the first concrete instance** because CNPG backups already exist. The DB guardian:
* watches CNPG conditions (`ContinuousArchiving`), Barman metrics, checksum errors (enable `data_checksums` in the
  golden path) and PVC events
* computes the PITR window
* on approval, runs `cnpg-pitr-restore`: restore into a new cluster and generation, verify, switch the Service, keep the
  old cluster for forensics

Phase 9 then generalizes the same inventory, risk evaluation and conversation awareness to the other stores. Step 9.0
first audits **recovery gaps**: Kafka has no backup; RustFS data lives only on the host's `local_mount/`; OpenSearch
snapshot status is unverified; there is no namespace/PV backup tool such as Velero (D37).

### 1.16 What `apiVersion: config.autonomous.karchistrate.dev/v1alpha1` means: config documents, not CRDs (D31)
`apiVersion` conventionally names an **API group/version** and `kind` names the type. If such a YAML file were sent to
Kubernetes (`kubectl apply`), the cluster would need a **CustomResourceDefinition (CRD)** registering the type, plus a
controller to act on it. **This plan does not do that.** `ModelPolicy`, `AgentCharter`, `McpManifest`, `AppSpec` and
`Tenant` are **compile-time configuration documents**:

| | Config document (this plan, ★ D31) | CRD (possible later) |
|---|---|---|
| Where it lives | Git only (the workloads repo; `Tenant`: the configuration repo) | the Kubernetes API (etcd) |
| Who reads it | CI and the Rust `charter` compiler; `deploy-argo-cd.sh` and the platform's root chart (`Tenant`) | a controller watching the cluster |
| Validated by | JSON Schema in `karchistrate-platform/infrastructure/schemas/` plus policy tests in CI | the CRD's `openAPIV3Schema` + admission |
| What reaches the cluster | the **compiler's output**: ordinary kagent (`Agent`, `ModelConfig`, `RemoteMCPServer`, `EgressPolicy`), agentgateway (`AgentgatewayPolicy`, routes) and Kubernetes objects | the custom object itself |
| Precedent | KRM-style tool config such as `kustomization.yaml` (`kustomize.config.k8s.io/v1beta1`) | Crossplane, kagent itself |

* **Group naming (fixes the earlier mismatch with D4a):**
  * compile-time documents use `config.autonomous.karchistrate.dev/v1alpha1`
  * the name `autonomous.karchistrate.dev` (no `config.`) is **reserved** for real CRDs, if any are ever created
  * labels and annotations use `platform.karchistrate.dev/…`
  * the JSON Schema `$id`s are `https://schemas.karchistrate.dev/config/v1alpha1/<kind>.json` (published with the docs site)
* **Where the types come from:** one Rust crate (`ae-contract`) defines each type once. `schemars` generates the JSON
  Schemas from it. If a type is promoted to a CRD later, `kube-derive` generates the CRD from the same structs, so
  there is no second schema to keep in sync.
* **How the compiler output reaches Argo CD (D32 ★):** CI runs the compiler and **commits the rendered manifests**
  (`deploy/generated/`, in the same PR, with a check that they're up to date). Reviewers see exactly what will be
  applied, and Argo CD's repo-server needs no custom plugin. Alternatives:
  * an Argo CD Config Management Plugin (runs the compiler at sync time; a larger repo-server attack surface)
  * Argo CD's Source Hydrator
* **When to promote to a CRD:** only if the platform needs in-cluster behaviour that Git plus the compiler can't
  give. Examples: a controller that enforces budgets dynamically, detects drift between charter and runtime, or exposes
  charters to the Agent Registry as live objects. That's a product differentiator for Phase 11, not an MVP need.
* **Admission guardrails don't need CRDs either.** (Corrected in 1.1: the chart should write the grants into the policy itself, because a missing ConfigMap also stops
  the platform; 1.3 decides.) VAP `paramKind` reads tenant grants from a ConfigMap rendered by
  the tenant chart.

### 1.17 Where agents run: every LLM-driven agent is a kagent Agent on Agent Substrate (confirmed)
**Yes, with one deliberate boundary.** In kagent 1.0 every `Agent` runs on Agent Substrate. The `Harness` type
requires a `substrate` policy (`HarnessSpec.Substrate` is required in `go/api/v1alpha3/harness_types.go`), whatever
the harness kind:
* `kagent` (declarative)
* `claude` / `codex`
* `byo` (the custom Copilot SDK harness)

So all of the following are kagent Agents on Substrate, each with a gVisor sandbox, a per-actor JWT, an egress
allow-list and scale-to-zero snapshots:
* the Planner, Coder, Reviewer, Verifier, DB guardian, SRE and recovery-aware agents
* **ambient** agents, whether woken by kagent scheduled runs, `agent-waker` (Kafka), alerts or the `matrix-bridge`

| Component | Runs as | Why it is *not* an agent on Substrate |
|---|---|---|
| MCP servers (`platform-mcp`, `cnpg-mcp`, …) | ordinary Deployments behind agentgateway | Tools, not agents. They need a stable endpoint shared by many agents, their own data credentials, and gateway authorization. A Substrate actor is a per-session sandbox. |
| `agent-waker`, HITL hub, `matrix-bridge` | ordinary Deployments | Deterministic plumbing that *invokes* agents. No LLM reasoning inside. |
| Argo Workflow steps (CI-like, revert, restore) | Workflow pods | Deterministic; they call agents over A2A when judgment is needed. |
| Copilot **coding agent** (option C, not the primary path) | GitHub-hosted | Optional outsourced Coder; not used unless chosen. |
| Agents outside the cluster (a laptop agent, an external A2A peer) | outside | Treated as M2M clients (IDENTITIES.md §7.2). None are planned. |

This is an **architectural invariant** that the charter compiler enforces: anything that calls an LLM to decide what to
do must be a kagent Agent with a charter. Risks to track:
* Substrate on **arm64**: ✅ retired in Step 0.6a (gVisor actors run and checkpoint on the arm64 kind nodes)
* the **private BYO contract** (Step 3.3). If the Copilot BYO harness proves infeasible, the fallback is the
  claude/codex harness. **Never** an LLM loop running outside Substrate.

### 1.18 How dev and prod (EKS) fit: does kind work port over?
**Short answer:** the platform was *designed* to port, and the dev/prod trees already exist. But dev has **never
been deployed**, so portability is **unproven**. The plan makes it likely by following portability rules from day
one and rendering dev in CI continuously. A short **proof of concept (1.0d)** then tests it on AWS before Phase 1 builds on it, and
**Phase D** brings dev back once the kind MVP works.
**Since 1.0d4 (2026-12-30):** the core, what `products: [kagent]` deploys, ran on EKS once. The other tiers are still unproven there.

**What already exists (verified in the repo):**
* `infrastructure/environments/{dev,prod}/` contain the **same tiers as kind**, 16 of 18 (S3 replaces RustFS, and
  `integrations` is kind only), on the **same ApplicationSet pipeline** and bootstrap chart. `environments/dev/README.md` is a full
  runbook and a kind-vs-dev difference table.
* Terraform modules exist (`vpc`, `eks`, `eks-addons`, `ecr`, `pod-identity-role`, `observability`, `platform`), with
  thin `environments/{dev,prod}` roots.
* `ADDING-A-PRODUCT.md` has an "Adding a product to dev/prod (EKS): environment transforms" section and a dev/prod
  checklist delta.
* Several kind mechanisms were built as **deliberate stand-ins** for AWS ones (RustFS web identity ↔ EKS Pod
  Identity, local vault ↔ AWS Secrets Manager), so workloads are configured the same way in both.

**Known gaps before dev can run (from `environments/dev/README.md` "Still placeholder"):**
* The dev values pull from ECR, but `mirror-images.sh` has no ECR target yet (GHCR or ECR: D64). Substrate's gVisor assets must be
  mirrored to S3 either way. **Done in 1.0d3:** GHCR, and the assets by script.
* The Argo CD client secret is still a `change-me-*` value in the dev and prod bootstrap values (left over from 0.8c2). **Done in 1.0d3.**
* kgateway, the Gateway API CRDs, the AWS Load Balancer Controller and ExternalDNS are out-of-band and not scripted. **Done in 1.0d3.**
* Placeholders: `*.dev.example.com`, account ID `111122223333`, bucket names.
* The AWS SM secrets are a manual table (no seeding script). **Done in 1.0d3** for `products: [kagent]`.
* **dev/prod CNPG databases have no backups configured yet.** This matters for §1.15.
* `sync-keycloak-realm.sh` must be run by hand. **Done in 1.4a,** not yet tried on EKS.
* Kubernetes ≥ 1.37 is required on EKS (Substrate's floor).

**How each thing this plan adds maps to EKS:**

| Plan component | kind | dev/prod EKS | Ports cleanly? |
|---|---|---|---|
| Tenancy (Phase 1): tenant ApplicationSet, AppProjects, impersonation, VAPs | same | same (Kubernetes/Argo CD-native) | ✅ expected; tried on kind only (1.1). One tenant document per environment |
| Golden-path charts, charter compiler output | env overlay `kind` | env overlay `dev`/`prod` | ✅ if every chart ships all overlays (rule below) |
| Object storage for workloads | RustFS + web-identity MAP | S3 + **EKS Pod Identity** (Terraform role per SA) | ✅ same SDK settings; the grant moves from `iam.yaml` to Terraform |
| Secrets | in-cluster mock vault | AWS SM via `ClusterSecretStore` | ✅ ExternalSecret names stay the same; tenant prefix `karchistrate-<env>/tenants/<t>/*`. ⚠ The platform's store needs `conditions` first: today any namespace can read every secret through it (1.1) |
| Images | GHCR (multi-arch) | GHCR ★ or an ECR mirror (D64) | ✅ with GHCR; ⚠ ECR needs a mirror target (D.3) |
| Hostnames / TLS / ingress | `*.kind.karchistrate.dev`, Let's Encrypt DNS-01, Cloudflare Tunnel | `*.dev.karchistrate.dev` delegated to Route 53, ACM or cert-manager, ALB/NLB, ExternalDNS | ✅ by design; Step 0.7 already plans the `aws.`/`dev.` delegation |
| CNPG backups/restore | Barman → RustFS, `cnpg-backups.sh` generations | Barman → S3 (Pod Identity) | ⚠ one design for both is decided in [ADR 0016](../adr/0016-database-backups-and-restores-from-git.md) (1.5a). Built for tenants on kind in 1.5b; D.6 brings it to dev/prod, which have none today |
| Agents on Substrate | gVisor on kind nodes | gVisor on EKS nodes; assets mirrored to S3; with ECR, pulls via the credential provider | ✅ an agent answered from a sandbox on EKS (1.0d4); ⚠ not tested with ECR |
| Coder harness | Copilot subscription | same harness in **BYOK** mode (Anthropic/OpenAI or **Bedrock**) | ✅ by design (D30, D34) |
| Optional Ollama | native on the Mac | not used (Bedrock instead) | ✅ profile override per env |
| HITL hub email / push | Mailpit, ntfy | **SES** (domain verified), ntfy or SNS | ✅ adapter config per env |
| Matrix + Element | phone access via LAN or Tunnel | public LB + WAF, or private + VPN | ✅ easier on EKS |
| Examples (Phase E) | script-driven, `examples` project | **after E.9 only** (tenant-based); never prod | ✅ post-E.9 |
| Node architecture | **arm64** (Apple Silicon) | **Graviton arm64** ★ (parity + cost) or x86 | ✅ multi-arch images required anyway (Step 0.6) |

**Portability rules (apply in every step, starting with Phase E):**
1. **Every component ships `kind`, `dev` and `prod` overlays from its first PR**, even though only kind is deployed.
   CI renders all three (`validate-helm.sh` across envs plus kubeconform), so dev drift is caught at PR time, not at
   first deploy.
2. **No kind-only mechanism without a named EKS analog** in its README (the existing "kind ↔ dev" table pattern).
3. **Use the same API on both sides**: STS web identity ↔ Pod Identity, ESO ↔ ESO, Gateway API ↔ Gateway API. Never
   hard-code `rustfs`, `*.local` or `ghcr.io` outside env overlays.
4. **Multi-arch images only** (amd64 + arm64).
5. **Cloud resources (buckets, IAM, Pod Identity roles) live in Terraform** next to the env. Tenants request them through
   grants; the platform PR adds the Terraform.

**Cost reality (pushback):**
* An always-on dev EKS with this product set is likely **several hundred to well over $1,000/month**: the control
  plane, a 6-node OpenSearch group, Kafka, CNPG, NAT gateways, load balancers. That's comparable to your LLM budget.
* 1.0d and Phase D therefore treat dev as **on-demand**: `terraform apply`, test, `terraform destroy`, with a slim
  `applicationSets.include` subset and Spot where safe.
* Set **AWS Budgets** before the first apply (D49).

---

## 2. Target architecture

```mermaid
flowchart TB
  subgraph Humans
    you[You: chat / phone push / email]
  end
  subgraph HI[Human interface]
    hub[HITL hub - Rust<br/>notifications, approvals, threads, audit]
    owui[matrix-bridge + Element clients]:::later
    ntfy[ntfy + email adapters]
  end
  subgraph EV[Event backbone]
    kafka[(Kafka - CloudEvents)]
    ae[Argo Events]
    waker[agent-waker - Rust]
  end
  subgraph ORCH[Orchestration]
    wf[Argo Workflows<br/>feature-delivery, cnpg-pitr-restore, e2e]
  end
  subgraph AG[Agents on Agent Substrate - gVisor]
    planner[Planner]; coder[Coder - Copilot BYO harness / Claude-Codex baseline]; reviewer[Reviewer]; verifier[Verifier]; guardian[DB guardian / SRE]
  end
  subgraph GW[agentgateway]
    llm[LLM egress: OpenAI, Anthropic, optional Ollama on kind, optional Bedrock in EKS<br/>budgets, rate limits, cost metrics]
    mcpgw[MCP routes: actor JWT, tool allow-lists]
  end
  subgraph MCP[MCP servers]
    gh[github]; plat[platform]; cnpg[cnpg]; kmcp[kafka]; wmcp[workflows]; acd[argocd]; os[opensearch RAG]; reg[agent registry]; hitl[hitl]
  end
  subgraph GOV[Governance]
    charter[Charters + grants + VAP policies]; registry[Agent Registry]
  end
  you <--> hub
  hub --- ntfy & owui
  hub <--> kafka
  kafka --> ae --> wf
  kafka --> waker --> AG
  wf --> AG
  AG --> llm
  AG --> mcpgw --> MCP
  charter -. compiles to .-> GW & AG & registry
  classDef later stroke-dasharray: 5 5
```

---

## 3. Repository designs

### 3.1 karchistrate-platform (changes only; existing layout stays)
```
infrastructure/
  charts/platform-tenant/       # NEW: tenant chart (namespaces, quotas, netpol baseline, AppProject, impersonation SA/RBAC, VAP params)
  charts/golden-path/           # NEW: platform-app, platform-agent, platform-mcp, platform-db (published to GHCR OCI, semver)
  policies/                     # NEW: VAP/MAP guardrails + tests (kyverno CLI in CI)
  schemas/v1alpha1/             # NEW: JSON Schemas for the config documents (Tenant, AgentCharter, McpManifest, ModelPolicy, AppSpec); generated from the ae-contract crate; NOT CRDs (§1.16). Tenant is there since 1.1, with examples
  environments/templates/       # 1.2: also renders the ApplicationSets of the tenants (no file in appsets/, which is for products)
  environments/<env>/<product>/…                          # existing
  ADDING-A-TENANT.md            # NEW: counterpart of ADDING-A-PRODUCT.md
docs/roadmap/PLAN.md            # this plan
docs/adr/NNNN-*.md              # architecture decision records
scripts/prereqs/                # platform CLIs (moved from scripts/local_installs)
```
The tenants themselves are not here but in the installation's configuration repo, `<env>/tenants/<tenant>/tenant.yaml` ([ADR 0014](../adr/0014-workload-tenancy-and-delivery-contract.md)).

The **platform contract** is versioned with git tags `contract-v1alpha1.N`. Workloads pin one in
`platform-contract.lock`. `N` counts additions; a change that breaks something needs a new `apiVersion`. The first tag comes with 1.3.

### 3.2 karchistrate-workloads (recommended layout: type-first building blocks + system compositions, D9 ★)
```
karchistrate-workloads/
  README.md  AGENTS.md  CODEOWNERS  SECURITY.md  platform-contract.lock
  .github/  workflows/ (path-filtered CI per unit) · copilot-instructions.md · skills/
  apps/<app>/                  # business apps, web UIs, dashboards, APIs
    app.yaml                   #   AppManifest: owner, components, claims (db, topics, indices, identity, routes)
    src/ tests/ Dockerfile
    deploy/{chart/ | base/} deploy/envs/{kind,dev,prod}/
  agents/<agent>/
    charter.yaml               #   governance (🔒 CODEOWNERS)
    agent.yaml | prompts/ | skills/ | evals/
    deploy/envs/<env>/
  mcp/<server>/                # Rust (default) / Go / Python MCP servers
    mcp.yaml                   #   tool inventory, side-effect class, identity mode (actorJwt | tokenPassthrough)
    src/ tests/ Dockerfile deploy/
  harnesses/<name>/            # BYO kagent harness images (adapters), e.g. copilot/ wrapping the Copilot SDK (§1.11a)
  services/<svc>/              # non-agent runtime services: agent-waker, hitl-hub, matrix-bridge
  workflows/karchistrate.dev/{templates,sensors,eventsources}/   # Argo Workflows/Events
  events/
    schemas/karchistrate.dev/<type>.v1.json                      # CloudEvents data schemas
    topics/karchistrate.dev.yaml                                 # KafkaTopic/KafkaUser claims
  systems/<system>/            # compositions: e.g. agentic-sdlc = which agents, mcp, workflows, topics, bindings
    system.yaml  bindings.yaml (trigger -> agent/workflow)  runbooks/
  models/model-policy.yaml     # LLM routing + memory policy
  libs/rust/{ae-mcp,ae-events,ae-auth,ae-testkit}  libs/go/  libs/python/
  tools/{charter,scaffold}/    # charter compiler, deterministic scaffolder (Rust CLIs)
  templates/                   # unit templates used by the scaffolder (app, agent, mcp, service); harvested from examples/
  examples/                    # PORTFOLIO: script-deployable identity & governance cases (Phase E); never auto-discovered by Argo
    README.md                  #   catalog: what each example proves, which AUTH.md layer, how to run
    _lib/                      #   shared bash: kind-context guard, argocd app create/wait/delete, keycloak + registry helpers, leftover check
    <NN-name>/
      README.md  deploy.sh  verify.sh  teardown.sh
      prereq/                  #   admin-applied: namespace, Argo CD RBAC, objects in platform namespaces (until Phase 1)
      manifests/               #   Argo CD–synced: Agent, RemoteMCPServer, MCP server, policies, routes
      src/                     #   optional: tiny Rust MCP server or client used by the example
  docs/  docs/adr/
  Cargo.toml (workspace)  go.work  pyproject.toml (uv workspace)  justfile
```
Why this layout:
* **Units are self-contained** (code, deploy, governance, tests), so each deploys and is reviewed on its own, and path
  filters keep CI cheap.
* **Type-first** matches governance differences: agents and MCP servers have charters, apps don't.
* **`systems/`** composes reusable agents and MCP servers into solutions without copying them. This is your
  reusability requirement.

Alternative: domain-first (`domains/sdlc/{agents,mcp,…}`). It scales better with many teams but hides reuse.

**Argo discovery:** the tenant's ApplicationSet generates one Application per `*/*/deploy/envs/<env>`
(plus `systems/*/deploy/envs/<env>`). `examples/` is **excluded**. Examples are deployed on demand by their scripts,
which create their own Argo CD Applications (Phase E).

### 3.3 devenv (personal, under `senglehardt`)
`docker/ docs/{README,kagent,omo}.md dotfiles/ helm/ python/ scripts/{configure-*.sh, workstation installs}` plus a
README. Its history is carried over with `git filter-repo`.

### 3.4 Generated app repos (the exception, D20)
* The default is a new unit inside karchistrate-workloads. A separate repo is created only when a human asks for one,
  or when an app needs an independent lifecycle, owner or visibility.
* A `karchistrate-app-template` template repo in the org has the same unit layout and CI.
* Discovery: either a tenant file per repo (explicit), or an Argo CD **SCM-provider generator** filtered by a GitHub
  topic, still bound to a tenant project (★ explicit first).

### 3.5 The product repo: `karchistrate-autonomous` (private, D59)
The owner decided on it on 2026-12-24. It is created at 7.0; until then there is nothing to put into it.

| Repo | Test | Examples from this plan |
|---|---|---|
| `karchistrate-platform` (public) | Does the cluster have to enforce or provide it? | tenancy (Phase 1), model routing at the gateway (3), event backbone (4), guardrail policies and contract schemas (5) |
| `karchistrate-workloads` (public) | Would a stranger copy it to build their own workload? | `examples/`, the `ledger` app (2.3), golden-path templates (2.5), general MCP servers (6), the Copilot harness (3.4) |
| `karchistrate-autonomous` (private) | Does it encode how *our* agents work, or would a customer pay for it? | the SDLC state machine, prompts, loop control and evals (7), the recovery agents (9), the SaaS control plane (S.2) |

* **Dependencies point down only:** autonomous → workloads → platform. The product uses *released* artifacts of the other two
  (contract tag, charts, images, crates), never their source paths, and neither public repo depends on it.
* A capability that the product lacks is built in the platform first, as a general one. The platform thus stays complete
  without the product.
* **When in doubt, start private.** Private code can be published later. Published Apache-2.0 code can't be taken back.
* It is one more tenant for the platform (Phase 1), which also proves that tenancy works for a repo it can't see.
* The product is a solution on top of the platform, not the platform itself (D62, 2026-12-26). Which one comes first, such as
  the autonomous software development process, is decided in S.0 and 11.4. The boundary holds either way.

---

## 4. Phased plan

**Order of the next steps (owner, 2026-12-29):** 1.0a → 1.0b → 1.0c → **1.0d (AWS EKS proof of concept)** → 1.1–1.8 → E.9 →
Phases 2–7. Phases 0, E (up to E.8), K, C and R are done.
E.9 comes after 1.8, because it needs the tenancy of 1.2–1.4, and the examples should get the right tokens from the start.

**Postponed, to be picked up at any time (owner, 2026-12-29):** **0.8c3** (what is left of going public) and **0.8d** (the web UIs
from the phone). No step waits for them. The check by a friend in 0.8c3 is ready to run as soon as 1.2d is merged. E.11 is optional and also independent.

**Critical path to "agentic SDLC MVP on kind":** 1.0 → 1.1–1.8 → 2 → 3.1–3.2 → 4.1–4.4 → 5.1–5.3 → 7.0–7.6. The estimate of
2026-12-06 was **5–7 weeks** of focused sessions for the whole path, including Phases 0 and E. Phase E
added about a week and de-risked everything after it. 1.0d is off this path and adds five or six sessions.
Pushback on scope: the Copilot harness (3.3–3.4), Matrix (Phase 8) and the recovery-aware SRE agents (Phase 9) come after
the MVP. The plan is ordered so each phase ships something demoable.

**Detours so far, all off the critical path:**
* **Phase K (Kafka streaming lab) and Phase C (ClickHouse product)**, added 2026-12-20, ran after E.1b and before E.2; planned at
  2–3 weeks. See "Detour" after Phase E.
* **Phase R (rename to Karchistrate)**, added 2026-12-26. R.0–R.2 secured the names at once; R.3–R.5 rename the platform after E.8 and
  before Phase 1. The regression steps 0.9b–0.9d came first, so that 0.9d could try the rename on a throwaway cluster before R.4
  deleted the live one. See "Phase R" after Phase E.

**Why examples come before the SDLC scaffolding (your question).** I considered moving the SDLC scaffolding
(golden-path charts 1.6, scaffolder 2.5) earlier and recommend **against** it. A scaffolder freezes patterns into
templates, and the patterns aren't proven yet. The canonical approach is to *pave the cowpath*:

```
hand-written examples (Phase E) → golden-path charts (1.6) → scaffolder templates (2.5) → SDLC agents use them (Phase 7)
```

What *does* move earlier is the **karchistrate-workloads repo skeleton** (Step E.0, formerly part of 2.1), because the
examples need a home. Each example also feeds the SDLC directly:
* its manifests seed the golden-path charts
* its `verify.sh` positive and negative checks become eval fixtures
* its README is indexed into the platform-docs RAG that the Planner and Coder read

```mermaid
flowchart LR
  P0[0 Repos] --> PE[E Examples: scripted agents + teardown] --> PR[R Rename] --> DM[1.0a-c Delivery model] --> POC[1.0d EKS proof of concept] --> P1[1.1-1.8 Tenancy] --> P2[2 Workloads + golden path]
  POC -. scripts reused .-> PD
  PE -. patterns harvested .-> P2
  P1 --> P3[3 LLM routing] --> P7
  P2 --> P4[4 Events] --> P5[5 Governance + HITL] --> P6[6 MCP servers] --> P7[7 Agentic SDLC]
  P5 --> P9[9 Recovery-aware SRE]
  P5 --> P8[8 Matrix chat]
  P7 --> PD[D dev on EKS - on-demand]
  P7 --> P10[10 Observability/evals] --> P11[11 Portfolio/product] --> P12[12 Deferred follow-ups]
  PD --> PS[S SaaS customer tenancy]
  P11 --> PS
  P1 -. workload tenants reused .-> PS
  PE -. detour .-> PK[K Kafka streaming lab]
  PE -. detour .-> PC[C ClickHouse product]
  PC -. Kafka to ClickHouse .-> PK
  PK -. console and generator harvested .-> P4
```

### Phase 0: Repository restructuring
**0.1 Pre-flight & freeze** · S · E · deps: none
* *Context pack:* this plan §1.3, `.gitignore`, `git status`.
* *Tasks:*
  * Land or park the uncommitted work on `se3/fix_remove_patches_to_charts`.
  * Prune merged remote branches (there are ~90 `se3/*`).
  * Back up `local_mount/` (especially `rustfs-data`) and the untracked `tls.*` files out of the tree.
  * Produce a **move manifest** (path → destination), and grep every reference for each moved path.
  * Inventory every embedded identifier (repo URL, `platform.devenv/`, `devenv-<env>`, `ghcr.io/senglehardt`,
    `/home/steve/repos/devenv` paths in scripts and memories).
* *Done when:* clean tree on `main`; manifest and inventory saved under `docs/roadmap/`.

**0.1b Bring the remote kind cluster up to `main` (baseline rebuild)** · M · E (human-run on the Mac mini; R if debugging) · deps: 0.1
**Why now:** the remote cluster was created 2026-11-15 and runs only 12 tiers. Five merged PRs never reached it:
* #98 monitoring
* #103 Jaeger
* #104 RustFS
* #105 Agent Registry
* #106 chart patches moved out of `infrastructure`

The root application's `applicationSets.include` comes from the bootstrap Helm release, so it still lists the old
12 tiers, and polaris, spark and substrate are stuck mid-rollout. #98, #104 and #105 also changed
`kind/kind-config.yaml`: new host mounts (Grafana DB, Agent Registry DB, RustFS) and the API-server flag
`service-account-jwks-uri` that RustFS web identity needs. Those apply only at cluster creation, so the cluster
**must be recreated**. Doing it now, before any renaming, gives a known-good baseline: any 0.3b failure is then caused
by the migration, not by drift.
* *Context pack:* `kind/scripts/deploy-kind-argocd.sh`, `kind/scripts/use-cluster.sh`,
  `scripts/bootstrap/deploy-argo-cd.sh`, `scripts/argocd/deploy-applicationsets.sh`, `scripts/local/identities.example.sh`.
* *Data impact:*
  * The script wipes the Kafka, JetStream, OpenSearch and all CNPG data directories.
  * CNPG restore-on-bootstrap finds no backups, because RustFS was never deployed on the remote host. So every
    database starts **empty**.
  * Re-run the identities script afterwards.
  * Export anything you want to keep from the old cluster first (e.g. Polaris catalog entries, kagent sessions).
  * From this rebuild on, databases back up continuously to RustFS, so later rebuilds (0.3b) restore automatically.
* *Procedure:* the exact commands are in [handoffs/0.1b.md](handoffs/0.1b.md).
* *Done when:*
  * all 16 ApplicationSets in the kind include list exist on the remote cluster, and every Application is
    Synced/Healthy (or has a documented exception)
  * SSO works for Argo CD, kagent and Grafana from the workstation
  * `cnpg-backups.sh status` shows archiving to RustFS

**0.2 🔒 Create org; transfer + rename** · S · E (human-led checklist) · deps: 0.1, D3a (org name). The domain (D4a) is
not needed until 0.3a, so Phase E can start without it.
* *Tasks:*
  * ~~Create the org~~ ✅ done 2026-12-12 (`archistrate`). Set the display name "Archistrate" and require 2FA for members.
  * ~~Transfer `senglehardt/devenv` → `archistrate/devenv`, then rename it to `archistrate-platform`~~ ✅ done
    2026-12-12 (`main` unchanged at `a86bf48`). Issues, PRs, stars and history are preserved, and the old SSH/HTTPS URLs
    redirect. The org was upgraded to **GitHub Team** first, so the private repo keeps branch protection, rulesets,
    CODEOWNERS and draft PRs (0.5 and Phase 7 need them). A verified mirror and bundle of all refs is in
    `~/backups/devenv-preflight-2026-12-12/`. The org requires 2FA.
  * Verify the heat map still shows past commits.
  * ~~Update the local remote~~ ✅ (`origin` = `git@github.com:archistrate/archistrate-platform.git`). Move
    `/home/steve/repos/devenv` → `/home/steve/repos/archistrate-platform`. The VS Code workspace folders are now
    clone-relative, so they survive the move; the `python/.venv` must be recreated, because its shebangs are absolute.
  * Verify the Actions secrets and variables after the transfer (re-create any that didn't move).
    ✅ `MIRROR_IMAGES_PR_TOKEN` moved. `AWS_REGION`/`AWS_TERRAFORM_ROLE_ARN` were never set (Phase D).
  * **Org PAT policy (found 2026-12-12):** `archistrate` rejects **classic PATs whose lifetime is over 366 days**. This
    broke Argo CD on the live cluster, because its `repo-devenv` credential reused the no-expiry GHCR PAT. It was fixed
    with a dedicated fine-grained, read-only `ARGOCD_REPO_TOKEN` (owner `archistrate`, Contents read, ≤ 366 days), and
    141/141 apps are Synced/Healthy again. Every future rebuild must export `ARGOCD_REPO_TOKEN`, because the GHCR PAT
    fallback in `deploy-argo-cd.sh` no longer works for Git. Replace `MIRROR_IMAGES_PR_TOKEN` with a fine-grained token
    as well (owner `archistrate`, Contents and Pull requests read/write).
  * **GHCR packages don't move** with a repo transfer; they stay owned by `senglehardt`. Plan: mirror and build fresh
    into `ghcr.io/archistrate/...` in 0.3a, then delete or archive the old packages once nothing references them.
    See [identifier-inventory.md](identifier-inventory.md) §2.
  * **Copilot memories** are keyed to `senglehardt/devenv`. Re-store the still-valid ones under
    `archistrate/archistrate-platform` after the transfer ([identifier-inventory.md](identifier-inventory.md)).
  * On the **remote kind host (Mac mini)**: update its clone's `origin` remote now. **Rename the directory only in 0.3b**,
    just before that full rebuild. `deploy-kind-argocd.sh` bakes the clone's absolute `local_mount/` paths into the kind
    node containers at creation, so renaming under a running cluster orphans its DB and RustFS mounts.
* *Done when:* `git push` works to the new remote, and Actions runs green on a no-op PR. Every validation workflow is
  path-filtered, so a docs-only PR triggers none; dispatch `helm-validate` and `terraform-validate` on its branch.
* ⚠ Don't create the new `devenv` repo until 0.3 has replaced every repo URL, because creating it breaks the redirect.
  The same applies to `archistrate/devenv`, the intermediate name.

**0.3a Identifier migration, mechanical** · L · E · deps: 0.2
* Replace repo URLs (87 files, → `github.com/archistrate/archistrate-platform`), `platform.devenv/` →
  `platform.archistrate.dev/` (51 files), `devenv-<env>` → `archistrate-<env>`
  (213 files, including Terraform `name_prefix`, the state bucket name, and AWS SM paths). Terraform state is not
  initialized yet, so this is cheap now.
* Set the GHCR namespace in `registry.yaml` to the org (`ghcr.io/archistrate`). Also fix the **23 split-registry
  lines in 12 files** (`registry: ghcr.io` + `repository: senglehardt/images/...`), which a search for
  `ghcr.io/senglehardt` misses. Then re-mirror and re-build all images. Make the 3 actor
  images (`golang-adk`, `kagent-claude-harness`, `kagent-codex-harness`) **public** again: atelet pulls them
  anonymously on kind (the substrate requirement; 0.3b found `golang-adk` had been missed).
* Point `kind/scripts/deploy-kgateway.sh` `TLS_KEY`/`TLS_CERT` at an out-of-tree path
  (`${XDG_STATE_HOME:-~/.local/state}/archistrate/tls/`), so no private key is ever written inside a clone.
* Argo CD's repo credential matches by URL. The live `repo-devenv` secret is for `https://github.com/senglehardt/devenv.git`,
  so a live cluster syncing the new `repoURL` needs a credential for the new URL. A rebuild creates
  `repo-archistrate-platform` from `ARGOCD_REPO_TOKEN`, which must be the fine-grained token from 0.2. Make
  `deploy-argo-cd.sh` fail loudly when `ARGOCD_REPO_TOKEN` is unset, rather than silently falling back to the GHCR PAT.
* Update the docs.
* *Done when:* `scripts/staging/validate-helm.sh` passes; `terraform validate` passes; no `devenv` matches outside an
  allow-list.

**0.3b Live kind rebuild verification** · M · R (debugging) · deps: 0.3a, 0.1b (compare against its baseline)
* **Order matters** (the live cluster auto-syncs `main`; see [handoffs/0.3a.md](handoffs/0.3a.md)): delete the old
  cluster → on the Mac mini rename its clone `~/repos/devenv` → `~/repos/archistrate-platform` (deferred from 0.2) →
  merge the 0.3a PR → `source ~/.config/archistrate/env` (incl. the fine-grained `ARGOCD_REPO_TOKEN`).
* Full kind rebuild from `main` in the renamed repo, restoring DBs from the RustFS backups, then the identities script.
* *Done when:* every ApplicationSet is Healthy, SSO works for Argo CD, kagent and Grafana, and a kagent RAG agent answers.

**0.4 Create `senglehardt/devenv` with history** · S · E · deps: 0.3a
* Run `git filter-repo --refs main --paths-from-file` with the **tested path list in
  [move-manifest.md](move-manifest.md)** on a fresh `--no-local` clone, then push to the new personal repo
  (`senglehardt/devenv`, private). The list also carries each file's pre-move history (`devenv/`, `.vscode/`,
  `scripts/installs/`…) and excludes the platform history under the old `devenv/kind` and `devenv/sh/build-*`. Re-run
  the dry-run checks in the manifest first if `main` gained commits touching these paths.
* In the platform repo:
  * remove the moved paths (including `helm/`, which now lives in devenv)
  * split `scripts/local_installs` into `scripts/prereqs`
  * **keep `deprecated/`**: re-run the owner audit from §1.3. Every current file is platform material, so nothing
    moves. Update docs that point into it.
* In devenv, `dotfiles/.vscode/steve.code-workspace`: its folders are clone-relative since 0.2 (`.`, `../..`). After
  the split, `../..` is the devenv clone, so add the platform as   `../../../archistrate-platform`. `python/` moves to devenv too: recreate `python/.venv` in the devenv clone (its
  shebangs are absolute) and delete the leftover one in the platform clone.
* Clone `senglehardt/devenv` to `~/repos/devenv` only after the workstation platform clone has moved to
  `~/repos/archistrate-platform` (0.2).

**0.5 Portfolio hygiene for the platform repo** · M · E · deps: 0.4
* README rewrite (what, why, architecture diagram, demo GIF placeholder), `AGENTS.md` and
  `.github/copilot-instructions.md`, CODEOWNERS, rulesets (require PR and checks on `main`), `SECURITY.md`.
* Retro ADRs: environment-first layout, ApplicationSets, actor-JWT MCP auth, product-owned Keycloak clients, vendored
  charts and patch policy.
* Link this plan (`docs/roadmap/PLAN.md`) from the README.

**0.6 Apple Silicon (arm64) readiness, closing the remaining gaps** · split 2026-12-13 into 0.6a/0.6b (the
hostname move alone touches ~200 files) · R · deps: 0.1b · (can run in parallel with 0.4–0.5)
* **Already proven (2026-12-12):** the remote kind cluster is the Mac mini (Docker Desktop, arm64 nodes), and 12 tiers
  (including Substrate and kagent) have run there since 2026-11-15. 0.1b adds the remaining four (monitoring, Jaeger,
  RustFS, Agent Registry) on arm64.
* Note: the x86_64 workstation can still run a *local* kind cluster (`use-cluster.sh local`) for amd64 checks.

**0.6a Multi-arch images, Substrate spike, Mac VM, macOS scripts** · M · R · ✅ done 2026-12-13 ([handoff](handoffs/0.6a.md))
* Audit every `images/*/images.yaml` source and GHCR mirror for an arm64 manifest. `build-images.sh` defaults
  `build.platforms` to `linux/amd64,linux/arm64`.
* `mirror-images.sh`: make it multi-arch safe (`skopeo copy --all`), and reject sources missing a required platform.
* Spike Agent Substrate on arm64: gVisor runsc, atelet, harness images and actor images.
* Choose and size the Mac container VM ([ADR 0006](../adr/0006-mac-container-vm.md)). Move the host prerequisites
  (`vm.max_map_count` etc.) into the VM.
* Port `kind/scripts/*` and `use-cluster.sh` to macOS (BSD `sed`, LibreSSL, bash 3.2, DNS cache).

**0.6b `*.kind.archistrate.dev` hostnames + full Mac bootstrap** · M–L · R · deps: 0.6a · ✅ done 2026-12-18
([handoff](handoffs/0.6b.md))
* Replace `*.local` hostnames with `*.kind.archistrate.dev`: gateway routes, the TLS SANs, Keycloak redirect URIs and
  issuer, the CoreDNS rewrite, `use-cluster.sh` HOSTNAMES and docs. On macOS, `.local` is reserved for mDNS (Bonjour),
  and `/etc/hosts` entries under it can resolve slowly. Until 0.7 publishes the DNS records, `use-cluster.sh` keeps
  mapping them in `/etc/hosts`.
* Before the rebuild, raise Docker Desktop's memory limit to 40 GiB (ADR 0006).
* `.dev` is HSTS-preloaded, so browsers refuse to click through an untrusted cert. `deploy-kgateway.sh` therefore keeps a
  per-machine local CA (name-constrained to `kind.archistrate.dev`) that signs the gateway cert; trust it once per
  machine with `use-cluster.sh trust-ca`. 0.7's Let's Encrypt certs replace it.
* *Done when:* a full kind bootstrap is Healthy on the Mac mini with zero `exec format error`/`ImagePullBackOff`, and
  SSO works on the new hostnames.

**0.7 Domain, DNS and tunnel** · S · E (human-led) · deps: D3a, D4a · ✅ done 2026-12-18 ([handoff](handoffs/0.7.md))
* ~~Register the domain at Cloudflare Registrar and use Cloudflare DNS~~ ✅ done 2026-12-12 (`archistrate.dev`).
* Create the DNS records:
  * `*.kind.archistrate.dev`: an A record to `127.0.0.1` (single machine) or the Mac's LAN IP. It's DNS-only, not proxied, so
    in-cluster traffic and the browser never leave the LAN.
  * Email authentication for SES or another sender (SPF/DKIM/DMARC) in Phase 5.
* cert-manager gets a Let's Encrypt `ClusterIssuer` using the **DNS-01** solver (Cloudflare API token scoped to this
  zone). Real certificates for `*.kind.archistrate.dev` retire the self-signed gateway cert and
  `oidc.tls.insecure.skip.verify`.
* Cloudflare Tunnel (`cloudflared` in-cluster) exposes only selected public hostnames: the GitHub webhook receiver
  (D17), and later the HITL approval page and ntfy, behind Cloudflare Access or Keycloak.
* Verify the domain on the GitHub org (verified badge).
* **Email DNS (verified 2026-12-12 on both Cloudflare nameservers):** all three domains publish "this domain sends no
  mail": SPF `v=spf1 -all`, DMARC `v=DMARC1; p=reject`, wildcard DKIM `*._domainkey` `v=DKIM1; p=`, and no MX.
  `.io`/`.ai` keep them permanently. On `archistrate.dev`, change them only when email is enabled:
  * **Cloudflare Email Routing** (receive, e.g. `steve@archistrate.dev` → Gmail): **replace** SPF with the record Email
    Routing adds (one SPF record per domain). Keep DMARC and the wildcard DKIM.
  * **Sending** (SES for the HITL hub, Step 5.3 / Phase D): edit SPF to include the sender (e.g.
    `include:amazonses.com`) and publish its DKIM records, which take precedence over the wildcard. Keep `p=reject`
    once SPF and DKIM pass (`p=none` is allowed while testing).
* For dev/prod EKS later: delegate `aws.archistrate.dev` (or `dev.`/`prod.`) to a Route 53 hosted zone with NS records, and
  have ExternalDNS manage that zone.

**0.8 🔒 License review, portable quickstart, then make the repos public.** Split into 0.8a / 0.8b / 0.8c (2026-12-19).
* **Why:** D18 recommends public repos, but no step actually makes them public. Also, the current `LICENSE`
  (Apache-2.0) was inherited, never deliberately chosen. Code published under a license stays usable under that
  license, so choose the license **before** the first public commit. And a public portfolio repo should run for
  anyone on their own kind cluster, not only on the owner's (`archistrate.dev` DNS, Cloudflare token, RustFS backups,
  private GHCR images).

**0.8a 🔒 License ADR and pre-public audits** · M · R · deps: 0.5
* *Context pack:* this step, D18, §1.2, §5 item 11, Step 11.4, `LICENSE`, `SECURITY.md`, `infrastructure/registry.yaml`.
* *Tasks:*
  * **License ADR** (`docs/adr/`). Compare Apache-2.0 (permissive, patent grant; matches kagent and most CNCF
    projects), MIT, MPL-2.0 (file-level copyleft), AGPL-3.0 (network copyleft) and source-available licenses (BSL,
    ELv2, FSL), measured against three goals:
    * the portfolio
    * upstream contributions (Step 11.3)
    * keeping the product options of 11.4 open (Apache-2.0 core vs. open-core, SaaS)
  * Also decide:
    * the workloads repo and `examples/` (owner decision 2026-12-19: the workloads license is decided when E.0 creates
      the repo)
    * whether docs need their own (e.g. CC-BY-4.0)
    * DCO vs. CLA (a CLA matters only if dual-licensing is likely later)
    * a trademark policy for the "Archistrate" name (a copyright license grants no trademark rights)
  * **Redistribution audit:** list the license of everything this repo *redistributes*: the vendored charts in
    `infrastructure/charts/`, the chart patches, the vendored raw manifests in `infrastructure/products/`, the
    platform-built images, and the GHCR mirror images (public in 0.8c). Check NOTICE obligations, and record AGPL
    components that are only deployed, not modified (e.g. Grafana).
  * **Pre-public audit:**
    * a full-history secret scan of all refs (gitleaks or trufflehog)
    * no real secrets, only kind's `change-me-*` placeholders
    * review personal or LAN details in scripts and docs (e.g. the Mac mini's LAN IP, user names)
    * GitHub-hosted runners only
  * **Apply:** update `LICENSE` (plus `NOTICE` if needed) and the README license section.
* *Done when:* the license ADR is approved, `LICENSE`/`NOTICE` are updated, the history scan is clean (or its
  findings are remediated), and the personal-details findings are fixed or accepted.

**0.8b Portable kind quickstart (stranger defaults, owner opt-ins)** · L · R · deps: 0.8a
* *Context pack:* this step, the 0.8a handoff, `kind/`, `scripts/bootstrap/`, `infrastructure/environments/kind/bootstrap/values.yaml`,
  [AUTH.md §6](../../infrastructure/AUTH.md#6-kind-vs-devprod), the 0.6b and 0.7 handoffs.
* *Design (owner-approved 2026-12-19):*
  * **Same hostnames for everyone; public DNS unchanged.** `*.kind.archistrate.dev` stays → the Mac mini's LAN IP, so
    the owner's devices (including the iPhone, which has no hosts file) keep working. `quickstart.sh` writes a marked
    `# BEGIN archistrate` … `# END archistrate` block to the stranger's `/etc/hosts` (every gateway hostname →
    `127.0.0.1`, generated from the HTTPRoutes; one `sudo` together with `trust-ca`), checks that each name resolves
    to `127.0.0.1` before printing URLs, and teardown removes the block. In-cluster names keep using the CoreDNS
    rewrite. (Owner decision 2026-12-19; the `127.0.0.1` public record was rejected because it breaks the iPhone.)
  * **Git holds stranger-safe defaults; owner extras are opt-in.** Without `CLOUDFLARE_API_TOKEN` the bootstrap
    uses the per-machine local CA instead of failing. Every OIDC client CA bundle carries the public roots **plus**
    the local CA (name-constrained, so always safe to trust). Without backups, databases start fresh (no RustFS
    restore). Images whose GHCR mirror stays private (today `kagent/claude-harness`, ADR 0007) are pulled from their
    upstream registry in the stranger defaults. Tokens are optional: repo (`ARGOCD_REPO_PUBLIC=1`), GHCR (public images), OpenAI (model tiers stay
    unavailable until seeded).
  * **Bootstrap chart layering:** `values.yaml` = stranger defaults (no `kind-integrations`; consider a lite
    include list); `values-owner.yaml` layered with `-f` adds the owner's tiers and settings. The base domain is
    **not** made configurable (kind only; `dev`/`prod` own real DNS; it becomes configurable in 1.0b, D63). *Changed in 1.2d:* the default is
    `kind.karchistrate.test`, and the owner's domain is in the owner's private settings.
  * **Owner profile** lives tracked in `senglehardt/devenv` (non-secret settings only: remote IP, include list,
    feature flags). It sources tokens from an untracked file or a secret manager; no secret is committed to either
    repo.
* *Split (2026-12-19, owner):* 0.8b1 builds the stranger path and verifies it on the Mac; 0.8b2 renames and
  rebuilds the owner's cluster. Owner decisions: the **full set** is the stranger default (about 21 GiB in use on
  the Mac; Kafka and OpenSearch use about 4 GiB each), and opting out of tiers must be obvious. Until 0.8c, the
  "no owner tokens" check may still use the access-only `ARGOCD_REPO_TOKEN` and a GHCR read token.
* *Findings that changed the design:* `kind-integrations` is cross-tier wiring (the RustFS Keycloak client and the
  LLM egress secrets), not owner-only, so the stranger include list keeps it. No owner-only tier exists, so
  `values-owner.yaml` became a generic layering hook (`BOOTSTRAP_VALUES_EXTRA`) that also carries a stranger's
  opt-outs. The `images/kagent-claude-harness` GHCR mirror is **public** today, although ADR 0007 requires it to
  be private: kind's atelet pulls harness images anonymously. kind now pulls Claude from upstream (same digest).

**0.8b1 Stranger defaults and `quickstart.sh`** · L · R · deps: 0.8a
* *Tasks:*
  * Every in-cluster OIDC client trusts the per-machine local CA: `deploy-kgateway.sh` seeds Secret
    `cert-manager/kind-gateway-ca`; a trust-manager Bundle copies it to every namespace (Argo CD's copy comes
    from `deploy-argo-cd.sh`, because Argo CD starts first). Go clients add it with
    `SSL_CERT_DIR=/etc/ssl/certs:/etc/archistrate/gateway-ca`, Dashboards with `NODE_EXTRA_CA_CERTS`.
  * Owner tokens become optional: without `CLOUDFLARE_API_TOKEN` the gateway keeps the local-CA certificate (the
    owner profile sets `KIND_PUBLIC_TLS=1` to require it); OpenAI stays optional; Claude comes from upstream.
  * One managed `/etc/hosts` block (`kind/scripts/lib-hosts.sh`, shared with `use-cluster.sh`) replaces the
    seeders' ad-hoc `sudo tee -a` lines.
  * `kind/scripts/quickstart.sh`: prerequisite and resource check, `--without <tier>` (cascades to the tiers that
    need it) → create kind → bootstrap with stranger defaults → hosts block + `trust-ca` → resolution check → print
    URLs and the seeded login; `teardown`. `QUICKSTART.md` (linked from the README) with hardware needs, the
    opt-out table, troubleshooting and teardown.
  * Owner profile in devenv (moves the `192.168.1.47` defaults out of the platform scripts).
* *Done when:* the Mac, rebuilt from the branch with a fresh clone and state directory and only the repo and GHCR
  tokens, deploys the platform with `quickstart.sh`, and every web UI logs in through Keycloak using the local
  CA. The Mac can't prompt for `sudo` here, so the hosts block and `trust-ca` are verified from the workstation.

**0.8b2 `distributed` → `archistrate` rename and owner rebuild** · M · R · deps: 0.8b1
* *Context pack:* this step, the 0.8b1 handoff, `kind/`, `scripts/bootstrap/`.
* *Tasks:* rename `distributed-cluster` → `archistrate` (kind cluster, contexts, node names pinned by local PVs) and
  `distributed-gateway` / `distributed-tls` → `archistrate-gateway` / `archistrate-tls`, then rebuild the Mac
  once with the owner profile.
* *Done when:* the owner's Mac rebuild (Let's Encrypt, RustFS restore, integrations) reaches all apps
  Synced/Healthy, and SSO works on every web UI.
* *Findings (2026-12-20):* a base backup is restorable only once its end WAL is archived; deleting the cluster right
  after `cnpg-backups.sh backup` lost the newest backups of 3 DBs (now `backup` waits). The Cloudflare tunnel route
  is dashboard-managed and must be re-pointed to `archistrate-gateway` by the owner.

**0.8c Make the repos public** · split into 0.8c1 / 0.8c2 / 0.8c3 (2026-12-24) · deps: 0.8a, 0.8b
* *Owner decision (2026-12-24):* no trademark filing first. This replaces the gate of 2026-12-19. `TRADEMARKS.md` and the
  notices are removed, and an open PR in each repo keeps them for later (ADR 0007 "Amendment").
* *Going public can't be undone.* GitHub publishes the whole history, every PR and its comments, and the `refs/pull/*`
  that only GitHub Support can purge. A text that must stay private has to be dealt with before the flip.

**0.8c1 Prepare the repos** · S · E · deps: none
* Trademark notices out, and the PRs that keep them. READMEs: broader introduction, current architecture diagram and
  application count (ClickHouse is missing), status of archistrate-workloads.
* `.gitattributes` in archistrate-workloads: GitHub skips `examples/` in the language bar as documentation.
* Repo descriptions and topics. Organization profile: repo `archistrate/.github` with `profile/README.md`, private until
  the flip. It names the maintainer and links the profile. `archistrate.dev` has no
  website yet (the name doesn't resolve), so the organization and the repos link to it only once it does.
* Secret scan of every ref and all PR text, repeated right before the flip. Result of 2026-12-24 (698 commits): nothing
  new since 0.8a.

**0.8c2 🔒 kind credentials out of Git** · M · R · deps: 0.8c1
* **Why:** with the repo public, everyone knows the committed `change-me-*` values. Whoever reaches the gateway of a
  running cluster could sign in as an admin of every product.
* *Tasks:*
  * Seed the Keycloak tier like every other tier: `scripts/bootstrap/deploy-keycloak.sh` generates `keycloak-local-vault`
    (bootstrap admin, operator client, database passwords, `platform-admin`, `limited-user`), and `local-vaults.sh` stops
    excluding it. The realm import takes the users' passwords from that Secret (`spec.placeholders` of the operator's
    `KeycloakRealmImport`; check it first), and `quickstart.sh` prints them.
  * Generate the OIDC client secrets that are still in Git, always both sides at once: `argocd`, `argo-workflows`,
    `agentgateway`, `agentgateway-ui` (and its cookie secret), `kafka-app`. The same for the Argo Events webhook token.
  * Rotate them on the owner's cluster. Keycloak reads its bootstrap admin only on the first start, so existing users and
    clients also change through `kcadm`. Afterwards take a backup; older ones contain the old credentials.
  * Remove the mock-OAuth key and route if nothing uses them, and `kind/keycloak-app-instance.yaml` (`password: admin`).
  * dev and prod: the Argo CD client secret comes from AWS Secrets Manager, not from the values file (1.0d3).
  * CI fails on a new `change-me-` value in a Secret or a realm import. Update AUTH.md, IDENTITIES.md, QUICKSTART.md and
    the rule about placeholders in both `AGENTS.md`.
* *Result (2026-12-24):* merged and rotated on the owner's cluster; the old values are refused. `rotate-keycloak-credentials.sh`
  repeats it. Left: the mock-OAuth key and route and
  `kind/keycloak-app-instance.yaml` (with any step that touches them, 1.0b at the latest), and the dev/prod client secret (1.0d3).
* *Done when:* no committed value signs in anywhere on the owner's cluster, a fresh `quickstart.sh` prints generated
  passwords, SSO works on every web UI, and the regression run (0.9) passes.

**0.8c3 The flip** · S · E (human-led) · deps: 0.8c1, 0.8c2 · the flip is done; **the rest is postponed** (owner, 2026-12-29) and can be
picked up at any time
* **Done 2026-12-24:** `archistrate-platform`, `archistrate-workloads` and `.github` are public. Secret scanning with push
  protection, Dependabot alerts and private vulnerability reporting are on, and every outside contributor's workflow run
  needs an approval. 68 platform packages are public; `images/kagent-claude-harness` stays private (ADR 0007).
* **Pull request numbers:** the platform repo was published as a new repository with its commit history. Numbers up to #192
  in this plan, the handoffs and the commit messages refer to the private original, not to PRs of the public repo.
* **The owner chose not to wait for 0.9a.** App health and sign-in on the web UIs were checked instead.
* **Also done:** the 8 packages under `workloads/` are public. `GHCR_TOKEN` (classic, only `write:packages`) and
  `MIRROR_IMAGES_PR_TOKEN` (fine-grained: contents and pull requests of this repo) are set, and both image workflows pass;
  renew them before they expire. The organization requires two-factor authentication. The tunnel is
  connected again since R.4, for `github-webhooks.karchistrate.dev` only. It answers 404 until the webhook receiver exists (4.2).
* *Left:*
  * The read tokens that only private repos needed revoked (`ARGOCD_REPO_TOKEN`, `ARGOCD_WORKLOADS_REPO_TOKEN`).
    R.4's rebuild already ran without the first one.
  * **The stranger check, by a friend of the owner on their own machine.** Do it after 1.2d is merged. They need nothing of the owner: no token, no
    profile, no `SETTINGS_FILE`, no `/etc/hosts` lines by hand. Send them only the link to `QUICKSTART.md`, and watch where they stop:
    1. `kind/scripts/quickstart.sh products`, then `up`, or `up kagent` with less than 29 GiB for Docker. It asks for `sudo` once, at the end.
    2. Sign in as `platform-admin` at `https://cd.argo.kind.karchistrate.test`, and at the UIs of the products that they chose.
    3. One example of karchistrate-workloads: deploy, verify, delete. `00-smoke` needs no model key.
    4. Once with a `SETTINGS_FILE` that has only another domain, on a new cluster, if they have the time.
    5. `quickstart.sh teardown --purge`: the cluster, the block in `/etc/hosts` and the CA are gone.

    With all products it also closes the open point of 1.0b, nine products under another domain than the Mac's. 1.2d did steps 1 to 3 on the workstation with
    kagent's selection, but in an isolated run by the session, not by a stranger.

**0.8d The web UIs from the owner's phone, away from home** · S · E (human-led) · deps: 0.8c2 · **postponed** (owner,
2026-12-29), can be picked up at any time
* **Why:** `*.kind.karchistrate.dev`, the owner's own domain (since 1.2d in the private settings, not the default), resolves to the Mac's LAN address, so the UIs open only on the home network. The tunnel
  serves one hostname, for webhooks.
* ★ Tailscale on the Mac as a subnet router for the Mac's own LAN address (`/32`), and Tailscale on the phone. Hostnames,
  certificates and Keycloak stay as they are, and nothing becomes public. Alternative: Cloudflare One private routing.
* Not chosen: a public tunnel route per UI. It would put every sign-in page on the internet.
* *Done when:* the phone signs in to one UI over cellular, and the same URL doesn't answer with the VPN off.

**0.9 Continuous regression: what was verified stays verified** · deps: E.8 · done (0.9a to 0.9d)
* **Why:** every K, C and E step was verified once, by a session. Nothing runs those checks again, so a later platform
  change can break an example without anyone noticing.
* **0.9a The suite, by hand** · M · R. `scripts/verify-all.sh` in archistrate-workloads runs, one after another: Argo CD
  health, `scripts/clickhouse/check.sh` with every flag except `--failover`, the Spark and Kafka smoke tests, then
  deploy → verify → teardown of every example. Before and after each suite it compares applications, restarts and
  leftovers. Output: one JSON file with both commits, the result and the time of each suite. A lock (a Lease) keeps two
  sessions or runs from using the cluster at once.
  * To solve: `04-registry` needs a person's device-flow sign-in, so it gets a throwaway test identity. `08-approval-gate`
    waits 30 minutes for its timeout, so the quick mode skips that check.
  * **As built:** Spark runs before ClickHouse, whose `--lake` check reads Spark's tables. Any object that is new or gone
    after a suite fails it, not only a labelled one, and so does a container that restarted. Sessions take the same lock
    with `scripts/cluster-lock.sh`, and the example scripts refuse everybody else. A new example is a suite by its folder
    name; a new platform check is a file in `scripts/suites/`. The kind host and the machine that
    runs it must stay awake.
* **0.9b Weekly, not nightly** · S · E. The full run takes an hour and a half (`08-approval-gate` alone 32
  minutes), so the owner starts it by hand, plus at most once a week from a timer on the workstation or the Mac. It runs
  against `main` and opens or updates one GitHub issue when a suite fails. Not a self-hosted GitHub runner: on a public
  repo a fork's PR could run code on the LAN (§5).
  * **As built:** `scripts/weekly-run.sh` in archistrate-workloads and a systemd user timer on the workstation, Sundays at 09:00,
    which catches up on a missed run. It tests its own clones of `main`. If the cluster is away or in use, it tries again for six
    hours. It keeps the Mac awake through an SSH connection, so only its own `caffeinate` ends with the run. The issue is
    public: a check's name is published only as the suite's source has it. A later run comments on the open issue, also when it passes.
* **0.9c Before a merge, optional** · M · R. A map from paths to suites (`kafka/` → `11-kafka-markets`, `07-ambient-agent`). The
  runner tests the branch on request and posts the commit status `live-verify` in both repos. It isn't a
  required check; the handoff template asks for the suites of the changed paths.
  * **As built:** `scripts/live-verify.sh` in archistrate-workloads, with a map for each repo. The request is a comment,
    `/live-verify <full commit>`, on a pull request from a branch of the repo itself; only the owner's count. A path that the
    map doesn't know runs every suite and makes the status `error`.
  * **The timer that looks for these comments stays off** (owner's decision, 2026-12-29): sessions run `live-verify.sh run`
    themselves before they hand over a pull request.
  * **A platform branch is pinned** (approved by the owner 2026-12-29): the root Application is paused, and the commit's
    ApplicationSets are applied wave by wave with the commit as `targetRevision`. To undo it, the root gets its auto-sync back
    and is asked to sync until everything is on `main`. A Job on the cluster does that if the workstation is gone and the
    lock has run out.
  * **The six database Applications stay on `main`.** Changing their source drops the setting for their backups, which only
    the cluster has. This was found after the approval.
  * **Upgrades that can't be undone are refused** (owner's decision): going back to `main` would be a downgrade. Those are
    merged after a backup, and their suites run right after (UPGRADING.md §F).
  * **Hooks** (found in the verify session): Argo CD always lists them as requiring pruning, so the check for deletions ignores
    those that were listed before the pin. A change to nothing but a hook isn't deployed by the pin.
* **0.9d Fresh cluster, weekly** · M · R · deps: 0.9b. A kind cluster from nothing with fewer tiers, which finds what an
  existing cluster hides: ordering, missing seeds, deadlocks. One script: create, wait for the apps, run the suites that fit,
  delete, report like 0.9b.
  * **Trimmed (2026-12-29), so it no longer waits for 1.0c:** the small profile is `quickstart.sh up --without kafka,opensearch`
    (minimum 17 GiB for Docker). 1.0c replaces it with a real profile. The step works out which suites pass without the
    dropped tiers; `integrations`, which holds the LLM egress keys, is one of them. **Since 1.0c:** the profile `light`, or `FRESH_PRODUCTS`.
  * **Never on the Mac mini.** Every kind cluster is named `archistrate`, and 11 files under `environments/kind/` pin its node
    names, so a second one can't run next to the live one: `quickstart.sh up --yes` would delete it. The script refuses to
    start if a cluster `archistrate` exists that it didn't create.
  * **Never against the live cluster by accident.** Public DNS resolves `*.kind.archistrate.dev` to the Mac mini. The script
    refuses to run a check unless these names resolve to 127.0.0.1 and `kubectl` targets the local cluster.
  * **From nothing means without old data.** `local_mount/` in the clone survives a deleted cluster, so it uses its own clone,
    `TLS_DIR` and state directory, and purges them after each run.
  * **Host:** built and proven on the workstation, like every build session (§0 item 8). Its WSL has 15 GiB, enough for the
    core tiers (`--without agentgateway,kafka,monitoring`, minimum 12 GiB). The profile above runs on the 128 GB MacBook Pro
    (D25) ★ once it's there. The step doesn't wait for it.
  * It doesn't replace the build sessions' throwaway clusters. Those test one change with few components; this one tests the
    platform's own bootstrap.
  * It takes a branch (`ARGOCD_TARGET_REVISION`), so R.4 can try the rename first.
  * *Done when:* a run from nothing passes and leaves nothing behind, a seed removed on a branch fails it, and both refusals work.
  * **As built:** `scripts/fresh-run.sh` in archistrate-workloads and a systemd user timer, Saturdays at 09:00. Everything runs
    without the caller's environment, with a `HOME` and, on Linux, an `/etc/hosts` of its own. So it has no kubeconfig or token
    of the live cluster, needs no `sudo`, and the workstation keeps using the Mac meanwhile. A cluster counts as its own if
    the nodes mount its folder.
  * **Which suites:** `scripts/fresh/needs.map` has the tiers that each suite needs; a test fails if one has no line. The core
    tiers run `argocd` and `00-smoke`. The profile above adds nothing without an `OPENAI_API_KEY`, and with one the examples
    `01` to `06` and `08`. The agents get their key from kagent's vault, so they don't need `integrations`.
  * **The bootstrap is a suite of its own,** `fresh-cluster`. `quickstart.sh` goes on after a failed seed or a timeout with a
    warning, so a warning fails the run. The seeded administrator also signs in to Argo CD with Keycloak: a wrong client
    secret leaves every Application healthy.
  * A failure of `main` opens an issue of its own, as in 0.9b. That of a branch is only printed.
* **Every new step adds its suite.** A step isn't done until its checks run in 0.9a. Phase 7's evals (7.8) and the platform
  contract (§3.1) build on the same runner.
* *Done when (0.9b):* a deliberately broken grant fails the right suite, and the weekly run reports it.

**0.10 Maintenance: Rust 1.101.0 and two Dependabot alerts** · S · E · deps: none
* In karchistrate-workloads: Rust 1.97.1 → 1.101.0 in `rust-toolchain.toml` and the seven Dockerfiles that use it, `quinn-proto`
  ≥ 0.11.15 (`08-approval-gate`) and `aws-smithy-json` ≥ 0.62.7 (root workspace, so its `rust-version` rises to 1.91.1). No
  unrelated upgrades. The images of examples 02, 03, 05, 07, 08 and 11 are rebuilt and pinned again.
* **No test run of its own (owner, 2026-12-30):** GitHub builds the images and runs the Rust checks. The weekly run (0.9b) tests the
  examples on the cluster.
* *Done when:* `ci-ok` passes with the new digests, both alerts are closed after the merge, and the next weekly run passes.

### Phase E: Examples. Scripted, Argo CD–integrated agents you can deploy and tear down (E.0–E.8 done)
**Goal:** experiment with real agents, MCP servers, policies and identity integrations **now**, before tenancy, the
compiler and the SDLC exist. Every example is a portfolio piece in `karchistrate-workloads/examples/` (§3.2) with four
entry points:

| Script | Contract |
|---|---|
| `deploy.sh` | idempotent; applies `prereq/` with your admin kubeconfig, then creates an Argo CD Application `ex-<NN>-<name>` (with the resources finalizer) that syncs `manifests/` from karchistrate-workloads; waits until Healthy |
| `verify.sh` | **positive and negative** checks (the allowed call succeeds; the forbidden tool, route or origin is refused with the expected 401/403/JSON-RPC error) |
| `teardown.sh` | idempotent; deletes the Application (cascade), then the prereqs, the Keycloak clients and roles, registry entries, topics, buckets and namespaces; then runs the leftover check |
| `README.md` | what it proves, which AUTH.md/IDENTITIES.md layer, a diagram, the expected `verify.sh` output |

**Rules for all examples:**
* `_lib/guard.sh` refuses to run unless the current kube context is a kind cluster on an allow-list (it respects
  `KUBECONFIG`, e.g. `~/.kube/config-remote`).
* Every object is labelled `examples.platform.karchistrate.dev/name=<NN-name>`, so `_lib/leftovers.sh` can prove teardown is
  complete.
* Namespaces are `ex-<NN>-<name>`.
* No secrets are committed, and no placeholder passwords either (0.8c2): scripts generate them.
* The label domain comes from `_lib/config.sh`, so the Step 0.3a migration is a one-line change.
* Examples run on whichever kind cluster `use-cluster.sh` selects (today: the remote Mac mini). They don't wait for
  Step 0.6.

**How examples compare with `substrate-book-src` and the kagent repo.**
* **Same shape as the Substrate book:** one folder with its code, a Dockerfile, manifests and deploy/cleanup scripts.
* **Two differences:**
  1. Examples deploy into the **shared platform cluster** and reuse its Keycloak, agentgateway, kgateway, Substrate
     and Agent Registry. Demonstrating those integrations is the point.
  2. Argo CD applies each example's manifests (the book uses `kubectl apply`).
* **Not like the kagent repo,** whose `make create-kind-cluster` builds a throwaway cluster per checkout. A per-example
  cluster would need all 18 platform tiers.
* **Nothing runs as "one big container."** kind runs each Kubernetes *node* as a Docker container. Inside it:
  * every example component is its own pod
  * the agent itself runs as a Substrate actor in a gVisor sandbox on a shared worker pod
* **A dev container is a separate thing.** It packages the *tools* (Rust, kubectl, argocd, yq), not the deployment.
  kagent's `.devcontainer/` is one; your `docker/` folder (moving to devenv) is another. E.0 may add one to
  karchistrate-workloads so the examples can be built from a clean machine or Codespaces.

**Pre-tenancy compromise (explicit and temporary).** Until Phase 1 lands:
* Objects that belong in platform namespaces are applied **imperatively** by `deploy.sh`, with your admin credentials:
  * `KeycloakOIDCClient` in `keycloak`, plus `sync-keycloak-realm.sh` for service-account roles
  * `KafkaTopic`/`KafkaUser` in `kafka`
  * Agent Registry entries
* Argo CD syncs only the example's own `ex-*` namespace, under a restricted `examples` AppProject.

Step E.9 removes this compromise.

**E.0 Workloads repo skeleton + examples harness + one-time platform enabler** · M · E · deps: 0.2
* Create `archistrate/archistrate-workloads` with the §3.2 layout (empty unit folders), README, AGENTS.md, CODEOWNERS and
  rulesets. Basic CI: shellcheck, yamllint, kubeconform, and `cargo fmt`/`clippy` when Rust appears.
* `examples/_lib/` with `guard.sh`, `argocd.sh` (create/wait/delete an Application), `keycloak.sh` (wrapping the
  platform's `sync-keycloak-realm.sh` and kcadm helpers), `registry.sh`, `leftovers.sh` and `config.sh`.
* **Platform PR (once):** add an `examples` entry to `additionalProjects` in `environments/kind/bootstrap/values.yaml`.
  This is platform config, added once, not a per-app edit. Settings:
  * `sourceRepos`: the workloads repo only
  * destinations: `ex-*`
  * `clusterResourceWhitelist: []`
  * an explicit `namespaceResourceWhitelist` of the kinds examples use
* Create the workloads repo **private**. It goes public only in Step 0.8c, after the license review. Until then, add Argo CD
  repo credentials for it (D18).
* *Spike (record the findings for 1.4b):*
  * Can kagent run Agents in a namespace other than `kagent` (Harness/WorkerPool scope, atespace creation)?
  * Can `ex-*` HTTPRoutes attach to the agentgateway `Gateway` (its `allowedRoutes`)?
  * If not, examples start in `kagent` with the `ex-` name prefix, and the gap goes to Phase 1.
* CI renders every example and unit for **kind, dev and prod** overlays (portability rule 1, §1.18).
* *Done when:* `examples/00-smoke/deploy.sh` (a ConfigMap via Argo CD), `verify.sh` and `teardown.sh` round-trip with
  zero leftovers.

**E.1 was split on 2026-12-19.** The owner decided that kagent must watch application namespaces instead of using
the E.0 fallback (Agents in `kagent` with an `ex-` prefix). That pulls the kagent part of 1.4b forward.

**E.1a 🔒 kagent Agents in application namespaces (ADR 0008 + platform enabler)** · M · R · deps: E.0
* Design: [ADR 0008](../adr/0008-kagent-agents-in-application-namespaces.md) (Accepted). It covers platform-owned
  agent namespaces in the kagent watch list, a Substrate credential grant per atespace, a shared `kagent/shared-openai`
  ModelConfig, and a Harness and WorkerPool per namespace owned by the application.
* Build (after approval), as one platform PR:
  * `ex-01-hello-agent` in kagent `prereq/namespaces.yaml` and `global.watchNamespaces`
  * a `namespacePolicies` entry in the Substrate values
  * the `shared-openai` ModelConfig
  * `Harness` and `WorkerPool` in the `examples` AppProject whitelist, then `helm upgrade argocd`
  * *(found in the build)* `ex-*` in the `kind` AppProject destinations, because the kagent chart renders its Roles
    into each watched namespace
* Verify the ADR's two open points on the Mac: a `kagent-users` caller can start an Agent outside `kagent`, and
  worker pods need no extra NetworkPolicy. Do this with a scratch Harness, WorkerPool and Agent in
  `ex-01-hello-agent`, applied by hand and then deleted.
* *Done when:* the scratch Agent answers through `invoke-agent-as.sh`, all apps are still Synced/Healthy, and
  ADR 0008 is Accepted.

**E.1b `01-hello-agent`: declarative kagent Agent** · M · E · deps: E.1a
* Argo CD syncs the Harness, WorkerPool, worker ServiceAccount and Agent into `ex-01-hello-agent` (ADR 0008). The
  model is OpenAI through `kagent/shared-openai`; Anthropic and Ollama (D35) are later options.
* `deploy.sh` creates a throwaway Keycloak user `ex-01-hello-agent` (random password in a labelled Secret in the
  example namespace). `teardown.sh` deletes it. The README documents a manual option: create your own Keycloak users
  and groups and point the agent (and later MCP servers) at them, for demos.
* `verify.sh` invokes the agent through the existing `scripts/kagent/invoke-agent-as.sh` and checks that the
  Substrate actor template, golden tag and session actor exist in atespace `ex-01-hello-agent`. It uses
  `kubectl ate` with a short-lived `substrate-admin` token through a new `_lib/substrate.sh`.
* `teardown.sh` deletes the user's kagent sessions first (`SessionService.DeleteSession` as that user), *then* the
  Application and the user. kagent's runtime-revision GC (1-minute sweep) deletes an actor template and tag only
  when no Agent and no session references them. A leftover session pins them until `sessions.idleTtl` (3 days on
  kind), and once the user is gone nobody can delete it (E.1a finding, ADR 0008 decision 4).
* Proves: Agent → Substrate actor lifecycle, Argo CD ownership, and clean teardown. The actors, actor templates and
  tags (snapshots) are gone from the atespace, and the worker pod is gone.

> Phases **K** and **C** (after Phase E, below) ran between E.1b and E.2.

**E.2 `02-mcp-actor-jwt`: your first Rust MCP server behind agentgateway** · L · R · deps: E.1b
* A tiny `rmcp` server with one *read* tool and one *write* tool.
* `RemoteMCPServer` with `actorJwt`; an `HTTPRoute` plus `AgentgatewayPolicy` (issuer and atespace CEL); backend
  `mcp.authorization` allow-listing only the read tool; a NetworkPolicy allowing only agentgateway.
* First image build in workloads CI (linux/amd64 + linux/arm64 → GHCR, digest-pinned).
* `verify.sh`: read succeeds; write is rejected at layer 4; a direct pod call is blocked.
* Proves: AUTH.md §4.5 and IDENTITIES.md §7.4 layers 2–4.

**E.3 `03-per-user-tools`: user token passthrough (Pattern A)** · M · R · deps: E.2
* Two kind test users with different realm roles; `tokenPassthrough: true`.
* `verify.sh`: user A sees and calls the tools; user B gets 403.
* Proves: IDENTITIES.md §7.6, and documents the "not OAuth OBO" caveat.

**E.4 `04-registry`: publish and discover** · S · E · deps: E.2
* Publish the agent and MCP server to Agent Registry (publisher token, device flow). A second agent discovers them via
  the read-only registry MCP. Teardown unpublishes.

**E.5 `05-edge-exposure`: kgateway edge with Keycloak JWT** · M · R · deps: E.2
* Expose the example MCP server (and the agent's A2A endpoint) to an external client through kgateway, with JWT
  validation, CEL RBAC and a device-flow CLI token. A NetworkPolicy makes the gateway the only path.
* Proves: AUTH.md §3.7 and §3.10 patterns for your own workloads.
* Scope (owner, 2026-12-23): only on the kind gateway, not through the Cloudflare tunnel. The checks include four
  refusals: no token, a token for another audience, a user without the role, and a direct call around the gateway.

**E.6 `06-egress-and-secrets`: Substrate egress control** · M · R · deps: E.1b
* An `EgressPolicy` allowing one external origin, with credential injection (the sandbox holds only a placeholder).
* `verify.sh`: the allowed origin works and the secret never appears in the sandbox; any other origin is blocked.

**E.7 was split on 2026-12-23** (owner decision, before the build). The event half needs a route to one agent for one
client. The scheduled half needs a different security decision, because kagent creates schedules through its API.

**E.7a `07-ambient-agent`: an event-woken agent** · L · R · deps: E.1b
* A `KafkaTopic` (prereq), and an Argo Events Kafka EventSource plus Sensor in the example's own namespace. The Sensor
  calls a small Rust service, the `waker`, which calls the agent's A2A endpoint through agentgateway with an M2M client.
  *(A Sensor can send only a fixed header, and Keycloak tokens expire; it also can't see a run that failed inside an
  HTTP 200.)*
* **Platform grants:** the agent namespace, the Kafka listener and CA, `EventBus`/`EventSource`/`Sensor` in the
  `examples` AppProject, and a platform-owned route to this one agent for this one client (ADR 0008 decision 6), limited
  to 4 calls a minute and 20 an hour, because each run costs LLM tokens.
* Duplicates start no second run (a message id derived from the event); a failing call is retried with the same id, then
  goes to a dead-letter topic.
* `verify.sh` produces an event and asserts the agent acted, once.
* This is the precursor to `agent-waker` (4.4).

**E.7b `07-ambient-agent`: a scheduled agent** · M · R · deps: E.7a
* A weekly schedule (Mondays 06:00 UTC, because each run costs LLM tokens) wakes E.7a's agent: an Argo Events calendar
  `EventSource` in Git, through the same Sensor, `waker`, Keycloak client, route and rate limit. No new platform grant.
* **Decided on 2026-12-23 (owner):** this, and not kagent's `ScheduledRunService` (ADR 0008 decision 6). A kagent
  schedule is a database row that Argo CD can't see. Creating it takes `kagent-user` or a way around the gateway. It runs
  the agent inside kagent, past the route's rate limit, and goes on after its creator has lost the role. A `CronJob` was
  the third option: it has a pause and a "run now", but would need its own retries and dead letters.
* Argo gives every tick a random id, so the `waker` derives the message id from the slot: one slot, one run.
* A calendar can't be fired by hand. `verify.sh` creates a copy that ticks every 15 seconds as one fixed slot, and asserts
  one run (one kagent session). `teardown.sh` stops the schedule first.

**E.8 `08-approval-gate`: agents propose, workflows dispose** · M · R · deps: E.7a
* An Argo WorkflowTemplate with a `suspend` approval step and an ntfy notification. The agent can only *submit* it,
  through a small Rust MCP tool behind agentgateway; an approver resumes or rejects in the Argo Workflows UI. No answer
  within 30 minutes counts as rejected.
* **Owner decisions (2026-12-23):** the workflows run in a second namespace that kagent doesn't watch; only a realm role
  of its own may approve, not every Argo Workflows admin; ntfy runs inside the example, nothing goes to ntfy.sh.
* **Platform grants** ([ADR 0011](../adr/0011-approval-gates-for-application-workflows.md)): both namespaces, the
  approver's SSO account, two admission policies (RBAC can't stop a workflow that is created as already approved), a
  quota, and `WorkflowTemplate` in the `examples` AppProject.
* The precursor to the HITL hub (5.3) and approval-gated actions (5.4).

**E.9 Migrate examples onto tenancy** · M · E · deps: 1.2–1.4
* Point the examples' Applications at the `tenant-workloads` project with sync impersonation. **Decided in 1.1 (owner):** a tenant `examples` of its own with the prefix `ex-`, because the examples
  have to show how a real workload works. So: the same document, account, policies and golden-path charts, and nothing that only examples may do.
* One example comes from a **private repo**, with a token from the platform's secrets. A Git server in the cluster can stand for it, so that nobody needs a private repo to try it.
* Decide how an example is still deployed on demand, although a tenant's ApplicationSet deploys every folder that it finds: all of them at once don't fit on a small cluster.
* Move the MCP servers of 02, 03, 05 and 07 out of the agents' namespaces (the one of 08 is in its gate since E.8), and take the `WorkerPool`s from the platform (ADR 0014, point 11).
* `08-approval-gate` asks for its gate with `gate:` in the document (1.3b): new names of its requests (`publish-notice-…`), the annotation `platform.karchistrate.dev/requested-by`, and the group
  `approval-gate-approvers`. Then delete `argo-workflows/manifests/approval-gates.yaml` and its Application.
* 07 and 11 take Kafka's CA from the trust bundle of 1.4b (`access: [kafka]`), and `kafka-ca-readers.yaml` loses their entries. 07 needs a second namespace for its event bus, which reads the topic: a tenant's namespace with agents has no access and no other pods.
* 11's buckets, catalog and database come from the document (1.4c), and its hand-written roles, users and policies go out of the platform. Two things are still missing for it and come here:
  * **ClickHouse reads a tenant's topics by itself** (a named collection, `Read` on the topics, and a consumer group with the tenant's prefix). Since 1.4c a tenant's writer has only the MergeTree engines, so `Kafka` has to be given on purpose
  * the engine `KeeperMap` for the sink connector: its path isn't protected, so a tenant could open the one of somebody else. Use another way, or give each tenant a path that the platform checks
* ADR 0014 lists what 01, 08 and 11 use that no grant covers yet, and the step that solves it. Creating throwaway users in Keycloak stays with the test scripts.
* Replace the imperative platform-namespace prereqs with grant-checked claims.
* Take domains, registry and names from the central settings (1.0b) in manifests and scripts, not from literals.
* Delete the `examples` AppProject.
* **A new suite for OpenSearch's agents** (owner, 2026-12-31), `scripts/suites/` in karchistrate-workloads, so that `verify-all.sh` runs it: load one document into `rag-platform`, ask
  `opensearch-rag-agent` and `opensearch-obo-agent` about it as a throwaway user, and check that both answers name the document as their source. Then delete the document, the sessions and the user.
  In 1.3c both agents worked with Claude, but the knowledge base was empty. It needs nothing of the tenancy, so it can also be built earlier.
  * **Built ahead of the rest of E.9 (2027-01-01):** the suite `opensearch-agents`, `scripts/suites/50-opensearch-agents.sh`. It passed on the Mac (2027-01-02, 15 checks), and nothing was left over. The document has a random part number and address, and both answers must have both.
    The suite writes it into the index and not into Kafka, which would keep it, so Data Prepper is still without a test. On a fresh cluster the suite needs OpenAI's key too, for the embeddings.
* *Done when:* every example still passes `deploy`/`verify`/`teardown`, with no admin-only steps beyond creating the
  namespace.

**E.10 `10-opensearch-notes`: a program writes documents into OpenSearch, and an agent answers from them through MCP** · M · R · deps: E.9, 1.4c (owner, 2027-01-01)
* **What it shows:** how a tenant gets its own data to an agent. No example uses OpenSearch yet. The platform's own agents (`opensearch-rag-agent`, `opensearch-obo-agent`) read only the platform's knowledge base `rag-*`; the suite for
  them in E.9 is a test, and stays there.
* **Writing:** a small program creates an index with the tenant's prefix and puts a few documents into it, with the token of its ServiceAccount and the grant `opensearch.readWrite`. No password. Start from `opensearch()` in
  `scripts/staging/tenancy-test/data.py` (1.4c), which does exactly this for a dummy tenant.
* **Reading:** an MCP server with one read-only search tool, and a kagent Agent that calls it through agentgateway with its own identity, as in `02-mcp-actor-jwt`.
* **Two namespaces:** the program and the MCP server in one, the agent in the other. A namespace with agents gets no grants for data (ADR 0014, ADR 0017).
* **To decide before the build: which MCP server.**
  * ★ One of the example's own, whose ServiceAccount has only `opensearch.read`. It needs no new right in the platform
  * The platform's `/mcp/actors/opensearch`. Today it lets in only agents of the namespace `kagent`, and OpenSearch gives them only `rag-*`. So the platform would need a new grant: which agent may read which index
* `verify.sh`: one document has a random value that no model can guess. A throwaway user asks the agent for it, and the answer has the value and names the document. Refused are: writing with the MCP server's account, an agent of another
  namespace at agentgateway, and the index for an account without the grant.
* *Done when:* `deploy`/`verify`/`teardown` pass, and nothing is left over: the index, the agent's sessions and the user are gone too.

**E.11 (optional) `12-raw-substrate-actor`: port the Substrate book's Repo Workbench** · M · E · deps: E.0 · was E.10 until 2027-01-01; the folder 11 is `11-kafka-markets`
* Bring the `substrate-book-src` workbench (ActorTemplate, WorkerPool, credential-brokering source-control service)
  under the examples harness with Argo CD.
* It shows Substrate *without* kagent: actors you create directly, suspend/resume, durable files. Its existing
  `workbench-secrets` AppProject destination then moves out of the platform values.

**E.0 extra (optional):** a `karchistrate-workloads/.devcontainer/` with the toolchains the examples need (Rust,
kubectl, argocd, helm, yq, crane), so the repo builds on any machine or in Codespaces.

E.1–E.4 were the **minimum** before Phase 1; E.0–E.8 are done. E.9 comes after 1.8, because it needs the tenancy of 1.2–1.4, and E.10 after E.9. E.11 is optional, at any time.

### Phase R: rename to Karchistrate (detour, added 2026-12-26)
**Goal:** the name "Archistrate" becomes **Karchistrate** everywhere: GitHub, images, domains, cluster, code and docs. The
owner wants less risk that someone else's trademark forces a rename later. Protecting the name himself matters less.

**When.** After E.8 and 0.9, and before Phase 1, which adds many new labels, API groups and hostnames. All of it is done (R.5 on 2026-12-30).
R.0–R.2 ran first, to secure the names. 0.9a had to run before R.4, because its suite is the acceptance check of the rebuild, and the
owner's order also put 0.9b–0.9d before R.3. E.9 needs Phase 1, so it comes after the rename.

**`main` was kept quiet from the start of R.3 until R.4 was done:** no image digest PRs or upgrades, because R.3 rebuilt and re-pinned
every workloads image, and R.4 compared the cluster with a baseline.

**Capitalization (D61):**

| Form | Where |
|---|---|
| `karchistrate` | GitHub login, repos, images, domains, Kubernetes names, labels, paths. Image references and Kubernetes names must be lowercase |
| **Karchistrate** | prose, titles, the organization's display name: "Karchistrate Platform" |
| `KARCHISTRATE_` | environment variables |
| never `KArchistrate` or `KarchiStrate` | a capital A shows the old name inside the new one, which is what the rename moves away from |

**History is safe.** Renaming an organization or a repo rewrites no commit: hashes, authors, PRs, issues and stars stay, and so
does the contribution graph, which matches commits by author email. All 234 platform commits (since 2024-12-23) and all 32
workloads commits use the owner's noreply address (checked 2026-12-26). To keep it that way:
* rename; never re-create a repo, and never rewrite history to remove the old name
* keep `archistrate-platform-archive`: it holds the original PRs #1–#192. It isn't renamed

**What the organization rename breaks:**

| Thing | After the rename |
|---|---|
| Git and web URLs of the repos | redirect, until someone creates a repo with the old owner and name. Argo CD keeps syncing through the redirect |
| `ghcr.io/archistrate/*` | the packages move to `ghcr.io/karchistrate/*`; pulls from the old name answer 404 (checked 2026-12-26). **R.1 fixes this** |
| `github.com/archistrate` (the profile), `api.github.com/…/archistrate/…` | 404 |
| The name `archistrate` | free for anyone, so R.0 takes it back |

**R.0 🔒 Rename the organization and the repos** · S · E (human-led) · deps: none
* *Done 2026-12-26:* both repo descriptions rewritten. `karchistrate` was free on GitHub, npm, PyPI, crates.io and Docker Hub.
* *Before:*
  * `git clone --mirror` of both repos into `~/backups/`.
  * Prepare R.1's changes locally, but don't push them: a branch push starts `mirror-images`, which can't write to
    `ghcr.io/karchistrate` yet.
  * Search USPTO, EUIPO and WIPO for `karchistrate`, `archistrate` and similar names in software classes (9, 42). One added
    letter lowers the risk but doesn't remove it: trademarks are compared by similarity, not by exact match. A finding here is
    cheap; after R.4 it isn't.
* *Owner, in the browser:*
  1. Organization → Settings → Danger zone → **Rename organization** → `karchistrate`. The API can't do this.
  2. Right away, create an empty free organization named `archistrate`. It keeps strangers from taking over the redirects.
     **Never create a repo in it**: one with an old name would break that repo's redirect.
  3. Display name `Karchistrate`; description and the `.github` repo's description likewise.
* *Then:*
  * `gh repo rename karchistrate-platform -R karchistrate/archistrate-platform`, and the same for `karchistrate-workloads`.
    `.github` keeps its name.
  * `git remote set-url origin …` in the clones on the workstation (worktrees share it) and on the Mac. The directories keep
    their names until R.4/R.5.
  * `profile/README.md` in `.github`: name and links.
* *Done when:* the old SSH and HTTPS URLs still answer `git ls-remote`; Argo CD refreshes without errors; the Actions policy,
  rulesets, two-factor rule and both secrets (`GHCR_TOKEN`, `MIRROR_IMAGES_PR_TOKEN`) survived; R.1 is under way.

**R.1 Image references → `ghcr.io/karchistrate`** · S · E · deps: R.0 · **in the same sitting as R.0**
* **Why it can't wait:** the kind cluster runs 174 container references from `ghcr.io/archistrate`. The 167 with
  `IfNotPresent` run from the nodes' caches, but the 7 with `Always` (Keycloak, Argo Workflows, the Argo Events webhook) fail
  at their next restart. A stranger's `quickstart.sh` fails at once, and so do the image workflows.
* *Tasks:*
  * Platform: `registry.target`; the 99 lines with `ghcr.io/archistrate`; and the 26 split ones (`repository:
    archistrate/images/…`) that a search for `ghcr.io/archistrate` misses.
  * Workloads: manifests, `images.yaml` and `lib.sh`. **Not** the two defaults in `kafka-console`'s Rust code: they're image
    inputs and would trigger a rebuild. The manifest overrides them; R.3 changes them.
  * **Leave every `repoURL` alone.** The AppProjects allow exactly the current URL, and the redirect serves it (0.3a's incident).
  * Digests don't change, so nothing is rebuilt.
* *Before the merge:* pull every new reference anonymously (`crane manifest`), because a private package stops the rollout
  (0.3a, 0.3b). Take a `cnpg-backups.sh backup`: the merge auto-syncs and restarts nearly every pod, databases included.
* *After the merge:* the Argo CD image is set in `kind/bootstrap/values.yaml`, so re-run the bootstrap `helm upgrade`. Sync
  examples that are deployed.
* *Done when:* no running pod uses `ghcr.io/archistrate`, all apps are Synced/Healthy, and `mirror-images` and `build-images`
  pass on `main`.

**R.2 Domains** · S · E (human-led) · deps: R.0
* The three zones exist in Cloudflare (`karchistrate.dev`, `.com`, `.io`). As with D4a, only `.dev` ever appears in labels, API
  groups and hostnames.
* `.com` and `.io` → `.dev`: in each zone, proxied placeholder records for `@` and `www` (`AAAA 100::`), plus one Redirect Rule:
  all requests → `concat("https://karchistrate.dev", http.request.uri.path)`, 301, keep the query string.
* `karchistrate.dev` has no website yet, so those redirects would end nowhere. Until it has one, a **302** from `@` and `www` to
  `https://github.com/karchistrate`. The rule matches only these two hostnames, never `*.kind`.
* Verify `karchistrate.dev` for the organization (a TXT record), then set it as the organization's website and both repos'.
* *Done when:* `curl -sI` on `.com` and `.io`, with and without `www`, shows a 301 to `.dev` with the path kept.

**R.3 Rename in Git, both repos** · L · R (build session) · deps: R.1, E.8 (and E.11, if it's done at all), 0.9b–0.9d (owner's order)
* *Context pack:* this phase, [0.3a](handoffs/0.3a.md) and [0.8b2](handoffs/0.8b2.md) handoffs, [identifier-inventory.md](identifier-inventory.md).
* *Size (2026-12-26):* platform 585 files / 2,422 lines, workloads 156 files / 395 lines. Most of it is mechanical.
* **Rewrite with a guard**, because `karchistrate` contains `archistrate` and a second pass would write `kkarchistrate`:
  `s/(?<![Kk])archistrate/karchistrate/g`, and the same for `Archistrate` and `ARCHISTRATE`. Search for leftovers with the same
  guard (`git grep -P`).
* *What changes:*

  | Family | Examples |
  |---|---|
  | Repo URLs | ~500 `repoURL` lines in the ApplicationSets, the bootstrap `sourceRepos`, schema `$id`s |
  | Hostnames and OIDC issuer | `*.kind.archistrate.dev`, `iam.kind.archistrate.dev/realms/platform`, `github-webhooks.archistrate.dev` |
  | Labels, annotations, API groups | `platform.…/trust-bundle`, `examples.platform.…/name`, `config.autonomous.…/v1alpha1` |
  | kind cluster | cluster, context, node names in the local PVs, the CA names |
  | Gateway and TLS Secret: **neutral names** (D63) | `archistrate-gateway` → `platform-gateway`, `archistrate-tls` → `platform-tls`. ~165 lines that never carry a brand again |
  | dev/prod (Git only, nothing is deployed) | `archistrate-<env>` for EKS, ECR, S3, IAM and Secrets Manager; the Terraform state names |
  | Paths and variables | `/etc/archistrate/…`, `~/.config/archistrate`, `~/.local/state/archistrate`, `ARCHISTRATE_*` |
  | Event types | `dev.archistrate.ex07.…`, `dev.archistrate.ex11.…`, in Rust, Python and the schemas together |
  | File names | `kind/scripts/archistrate-gateway*.yaml`; `events/schemas/archistrate.dev/`, `workflows/archistrate.dev/` |

* *What stays:* the handoffs, `move-manifest.md`, `identifier-inventory.md` and finished plan steps: they're history. This
  plan's open steps and the ADRs' current identifiers do change. A short ADR 0012 records the rename.
* The hosts block: `lib-hosts.sh` must also remove an old `# BEGIN archistrate` block, as 0.3a did for `devenv-kind`.
* Changing Rust code, schemas and Cargo files changes the inputs of every workloads image: rebuild and re-pin them
  (`scripts/images/pin.sh`).
* `senglehardt/devenv`: `archistrate/kind-owner.env` and its directory, `steve.code-workspace`, the READMEs.
* **The two trademark drafts stay as they are** (karchistrate/karchistrate-platform#1, karchistrate/karchistrate-workloads#29; owner,
  2026-12-29): not rebased, closed, merged or deleted, and `main` gets no trademark file. Their branches `se3/trademark-policy` keep
  the old name and need a rebase when the owner takes them up again.
* **Merge neither PR before R.4 starts.** The live cluster syncs `main`; new labels, issuer and node names can't be applied to
  a running cluster piece by piece.
* *Done when:* `validate-helm.sh kind dev prod`, `terraform validate` and the workloads CI pass, and no unguarded old name is
  left outside the list above.
* **As built (2026-12-29):** three draft pull requests, because `senglehardt/devenv` is a repo of its own; it waits for R.4 too. Not planned:
  `deploy-kgateway.sh` replaces a local CA that is constrained to the old domain (it can't sign for the new one) and ignores a saved
  Let's Encrypt certificate for it. R.4 moves both files along with the state directory. [Handoff](handoffs/R.3.md)

**R.4 🔒 Rebuild the kind cluster under the new name** · M · R (verify session) · deps: R.2, R.3, ★ 0.9a
* **Why a rebuild:** kind can't rename a cluster or its nodes, and the local PVs are pinned to node names. 0.3b and 0.8b2 went
  the same way.
* *Order:*
  0. Owner: add the `karchistrate.dev` zone to `CLOUDFLARE_API_TOKEN` (edit it, don't roll it; keep `archistrate.dev` until
     R.5). Then `deploy-cloudflare-dns-tls.sh --check` passes.
  1. Bootstrap R.3's branch with 0.9d's script on the workstation: `FRESH_REF=<workloads branch> scripts/fresh-run.sh run
     <platform branch>`, from the workloads branch's checkout and with `KARCHISTRATE_PLATFORM_DIR=<platform checkout>` (the
     default is `../karchistrate-platform`). Not on Saturday or Sunday at 09:00: the old timers' runs have a lock of their own.
     The core tiers are enough, so this doesn't wait for the MacBook. Fix what it finds before anything is
     deleted. The other tiers, the restore and Let's Encrypt are verified on the Mac in this step. Then keep the Mac awake
     (`caffeinate`) and record the baseline: applications, and a new full 0.9a run.
  2. `cnpg-backups.sh backup`, and wait for each end WAL (0.8b2 lost newer backups by not waiting). ClickHouse backup too.
     Then disable the weekly timer, before the cluster is deleted: `systemctl --user disable --now
     archistrate-weekly-run.timer` on the workstation. It stays off until R.5. The same for
     `archistrate-fresh-run.timer`, if it is enabled. `archistrate-live-verify.timer` is off anyway.
  3. Delete the cluster by its old name, `kind delete cluster --name archistrate`: the renamed scripts only look for
     `karchistrate`. Its Kafka topics and OpenSearch indexes are lost, as in every rebuild.
  4. On the Mac: rename the clone, which carries `local_mount/` and with it the RustFS data; move `~/.config/archistrate` and
     `~/.local/state/archistrate` to `karchistrate`. The same two directories on the workstation. Merge the `senglehardt/devenv` PR and
     pull it on both machines: its profile reads the tokens from the new directory. Until R.5 renames the workstation's clones, symlinks
     `~/repos/karchistrate-{platform,workloads}` to them serve the VS Code workspace and the scripts' default paths.
  5. Merge both R.3 PRs. Run `deploy-kind-argocd.sh` with the owner profile. It creates the DNS records and orders a new Let's
     Encrypt certificate for `*.kind.karchistrate.dev`.
  6. `sync-keycloak-realm.sh`: the restored realm still has the old redirect URLs. Then `use-cluster.sh fetch-remote`, a new
     hosts block and `trust-ca remote` on the workstation: the Mac has a new local CA.
  7. Search the restored databases for the old hostnames: Keycloak clients, Polaris catalogs, Agent Registry entries, Grafana.
  8. Owner: point the Cloudflare tunnel route at `platform-gateway` and `github-webhooks.karchistrate.dev`.
* *Rollback:* the old `main` commit and the same backups rebuild the old cluster. Keep the old DNS records until R.5.
* *Done when:* all apps are Synced/Healthy, the 6 databases are restored and archiving, sign-in works on every web UI, the 0.9a
  suite matches the baseline, and `kubectl get … -A -o yaml` finds no old name outside restored history.
* **As built (2026-12-29):** the rebuild took 36 minutes, and the platform was down for about an hour. The full run
  gave exactly the baseline's result: 14 of 14 suites, 569 checks ok, 0 failed, 1 skipped, the same counts in every suite.
  [Handoff](handoffs/R.4.md).
  For the next rebuild:
  * **Save the passwords first:** `scripts/bootstrap/local-vaults.sh snapshot kind`, on the kind host. The saved copy was ten days old and 7
    of 18 stores were missing. New passwords would not have fitted the restored databases.
  * **An idle database may not archive its end WAL,** and then its newest backup can't be restored: `CHECKPOINT`, then
    `pg_switch_wal()`.
  * ClickHouse was missing from the list of products whose passwords the bootstrap creates or restores. Fixed in
    `deploy-applicationsets.sh`.
  * `kind-kafka-podmonitors` can stay OutOfSync, because Argo CD tries it before the monitoring CRDs exist and doesn't try again
    ([argo-cd#30556](https://github.com/argoproj/argo-cd/issues/30556)). One manual sync fixes it.

**R.5 Clean up** · S · E · deps: R.4
* Workstation: finish or delete the extra worktrees (R.3's and R.4's among them) of both repos *before* renaming the clones, and delete R.4's symlinks. Then run
  `git worktree repair` for the ones that stay. Check the VS Code workspace, and update the agents' memory notes that cite old names.
* Remove the old local CA from the trust stores (on the Mac its certificate is `ca-previous.crt` in the TLS directory, on the
  workstation `remote-ca-previous.crt`), and the old `*.kind.archistrate.dev` record. The old tunnel hostname went in R.4. Then
  `archistrate.dev` can leave `CLOUDFLARE_API_TOKEN`.
* Delete R.4's safety copy on the Mac (`~/backups/karchistrate-r4-2026-12-29`): it holds passwords in plain text.
* `archistrate.dev`, `.io` and `.ai` → 301 to `karchistrate.dev`. Before each renewal, decide whether to let them lapse. Keep the
  empty `archistrate` organization as long as old links may exist.
* **Last:** install the weekly units under their new names (`scripts/weekly-run.sh install`, `scripts/fresh-run.sh install`), and
  remove the old unit files. Run all
  suites, not `--quick`, through that unit against `main` on the renamed cluster, and compare the result with R.4's baseline.
  Enable the timer only after all of them have passed.
* *Done when:* a guarded search over the three repos finds only history, and all suites
  passed through the renamed weekly unit, matched R.4's baseline, and its timer is enabled.
* **As built (2026-12-30):** the full run through `karchistrate-weekly-run.service` took 85 minutes and gave R.4's result: 14 of 14
  suites, 569 checks ok, 0 failed, 1 skipped, the same counts in every suite. The weekly timer is on (Sundays 09:00).
  `karchistrate-fresh-run.timer` is installed but off, until the owner enables it. [Handoff](handoffs/R.5.md).
  * 41 worktrees were deleted and their branches kept, so `git worktree repair` had nothing to do.
  * **Homebrew on Linux has its own CA bundle,** which still trusted the old CA. `brew postinstall ca-certificates` rebuilds it.
  * `use-cluster.sh trust-ca` installed the CA file on Linux readable by root only. Fixed.

### Detour (added 2026-12-20): Kafka streaming lab (Phase K) and ClickHouse (Phase C)
**Done (2026-12-20 to 2026-12-24).** The owner asked for these on 2026-12-20, after E.1b. Neither phase needs agents, tenancy or
E.2–E.9, so they ran before E.2, in parallel, planned at 2–3 weeks:
* K.0–K.6 needed only tiers that already existed: Kafka, Spark, Polaris, RustFS and Keycloak.
* Phase C needed only Phase 0.
* The one join point was **K.7** (Kafka → ClickHouse), which needed K.1 and C.3.

Two things moved earlier because of it:
* **The first workloads image build** (multi-arch → GHCR, digest-pinned) moved from E.2 to K.1.
* **Phase 4's event-contract ADR (4.1) got a rehearsal.** K.0 picked topic naming, keys, schemas and a DLQ for one
  domain; 4.1 can adopt or reject those choices.

### Phase K: Kafka streaming lab, `examples/11-kafka-markets` (detour)
**Goal:** one self-contained example, `archistrate-workloads/examples/11-kafka-markets/` (namespace
`ex-11-kafka-markets`), that follows the Phase E contract: `deploy.sh`/`verify.sh`/`teardown.sh`/README, labels,
guard and leftover check. It doubles as a **lab** for learning Kafka end to end:
* a realistic market-data **generator** writes to Kafka, keyed by security;
* a **Kafka console** (React + Rust BFF, Keycloak SSO for Kafka admins) observes and manages the cluster, brokers,
  topics, partitions and consumer groups. In a separate **Lab** area it sets every simulation and pipeline parameter
  and turns the lab's producers and consumers on and off;
* **consumers** (a Rust lake sink and Spark Structured Streaming) land the data in S3 (RustFS on kind) and Iceberg,
  and later in ClickHouse (K.7);
* **experiments** (`LAB.md`) build the evidence you'd otherwise get at work for *"batch and stream processing at
  scale: state management, replay, backpressure and delivery guarantees"*. Each one maps to a chapter of
  *Kafka: The Definitive Guide* (2nd ed.). They **break the system on purpose**: predict, inject a fault, collect
  evidence, explain.

It isn't agentic yet. Later, the console and generator are harvested into building blocks (`apps/kafka-console`,
`services/market-sim`, §3.2). There they watch the agent event backbone (Phase 4) and feed Phase 10 dashboards.

```mermaid
flowchart LR
  subgraph EX[ex-11-kafka-markets]
    GEN[market-sim<br/>Rust generator]
    CON[kafka-console<br/>React SPA + Rust BFF]
    SINK[lake-sink<br/>Rust consumer]
    SPK[Spark Structured Streaming<br/>bars, joins]
    AUD[auditor<br/>Rust: gaps, dups, latency]
  end
  KC[(Kafka in ns kafka<br/>3 brokers, KRaft, OAuth)]
  S3[(RustFS / S3<br/>raw Parquet, checkpoints)]
  ICE[(Iceberg via Polaris)]
  CH[(ClickHouse, K.7)]
  KCL[Keycloak<br/>kafka-admins, kafka-viewers]
  GEN -- trades, quotes --> KC
  KC --> SINK --> S3
  KC --> SPK --> ICE
  SPK -- 1m bars --> KC
  KC --> AUD
  KC -.-> CH
  CON -- Admin API, tail, control topic --> KC
  CON -- browse --> S3
  KCL -- OIDC via oauth2-proxy --> CON
```

**Design anchors (approved in K.0, 2026-12-20).** Workloads `examples/11-kafka-markets/DESIGN.md` holds the detail, and
§1 of it lists every change against the original anchors. K.1–K.7 read DESIGN.md's per-step map, not this table.

| Area | ★ Default | Why |
|---|---|---|
| Price model | Geometric Brownian motion, so prices are lognormal: `S(t+Δ) = S(t)·exp((μ − σ²/2)Δ + σ√Δ·Z)`. Sector-correlated shocks (a market + 11-sector factor model, Cholesky of the factor matrix), Merton jumps, U-shaped intraday volatility, Poisson trade arrivals scaled by liquidity, bid/ask quotes with spreads, a session calendar (open and close bursts). A simulated clock: `speed` ★ 10×, configurable 1–60× and live | realistic enough to make keys hot, rates bursty and aggregates meaningful. A **seed makes runs deterministic**, so replays can be checked exactly |
| Instruments | **Configurable universe, ★ 100** synthetic securities (22–1000; applies at the next simulated day): stable `security_id` (FIGI-like), ticker, sector, liquidity tier. Published to a **compacted** reference topic. The load knob is `rate` (★ 200 events/s), not the universe size | teaches compaction; gives consumers a table to join; a small universe keeps the shared cluster light and the per-name activity realistic |
| Topics | `ex11.markets.trades.v1`, `ex11.markets.quotes.v1`, `ex11.markets.instruments.v1` (compacted), `ex11.markets.bars.1m.v1` (Spark output), a DLQ per source topic (`<topic>.dlq`), `ex11.lab.control.v1` (compacted spec), `ex11.lab.state.v1` (compacted status), `ex11.lab.audit.v1`, `ex11.scratch.*` (console-created) | one prefix gives one prefixed ACL and a clean teardown |
| Keys, partitioning | key = `security_id`, murmur2 partitioner (librdkafka must set `partitioner=murmur2_random`; its default is CRC32). Switchable to a sector partitioner and a **hot-key skew** mode | per-security ordering; skew and repartitioning become experiments |
| Payload | JSON validated by JSON Schema in the example's `schemas/` (D16). Every event carries `producer_id`, a per-key `seq`, `event_time` (simulated) and `ingest_time` (= the record timestamp). CloudEvents binary-mode headers (workloads ADR 0003) | `seq` lets the auditor prove loss or duplication; event time vs ingest time drives the watermark experiments |
| Languages | **Rust** for the generator, BFF, lake sink and auditor (`rdkafka` on librdkafka: OAUTHBEARER/OIDC, idempotence, transactions). **PySpark** for Spark. **React + TypeScript (Vite)** for the UI | your preference (D12). librdkafka is the reference non-JVM client. Spark has no Rust API |
| On/off control (D55) | The console's **Lab** area writes desired state (`running`, `universe`, `speed`, `rate`, `acks`, `skew`, late-event %…) to the compacted `ex11.lab.control.v1` topic; components report to `ex11.lab.state.v1`. The generator and Rust consumers apply it live; consumers use `pause()`/`resume()`. Spark jobs start and stop as `SparkApplication`s that the BFF creates and deletes | survives pod restarts; avoids fighting Argo CD `selfHeal` over `replicas`; teaches compaction as state |
| UI auth (D54) | oauth2-proxy (platform precedent) in front of the SPA and BFF on `kafka-lab.kind.archistrate.dev`. The BFF re-validates the JWT. Realm roles `kafka-viewer` (read) and `kafka-admin` (mutate), through groups `kafka-viewers`/`kafka-admins` | backend-for-frontend pattern: no tokens in the browser. The roles are product-wide (the realm's singular-role, plural-group convention), not per example |
| Kafka identities | The BFF, generator, sink, Spark job and auditor each get a Keycloak M2M client and a `KafkaUser` with least-privilege prefixed ACLs on `ex11.`. The BFF's structural rights (Create, Alter, AlterConfigs) cover only `ex11.scratch.`, so the broker keeps GitOps topics read-only | the broker principal is the token's `azp` (client id); see `kafka-cluster.yaml` |

**Console scope (K.2a/K.2b observe; K.3 manages and adds the Lab area).** Two separate areas: **Cluster** (monitoring, with
admin actions in context) and **Lab** (every parameter, and start/stop of each producer and consumer; owner request,
2026-12-20).
* **Observe:**
  * cluster: KRaft quorum, controller, brokers, versions, configs;
  * topics: partitions, replication factor, ISR, size, retention, cleanup policy, and **whether GitOps manages it**;
  * partition drill-down: leader, replicas, ISR, log start/end offsets, size, records/s, under-replicated flags;
  * **message browser:** by partition and offset, by timestamp (`offsetsForTimes`), by key; decoded JSON;
  * **live tail:** SSE; uses `assign` without a group, so it never moves anyone's offsets; a bounded buffer drops
    and counts when the browser falls behind;
  * consumer groups: members, assignment, lag per partition and over time;
  * lab components (rates, state), the S3 lake (objects, Parquet preview) and Iceberg snapshots.
* **Manage** (`kafka-admin` only; typed confirmation; every action written to `ex11.lab.audit.v1`):
  * create and delete topics;
  * alter configs (retention, `min.insync.replicas`, cleanup policy);
  * add partitions, with a warning that the key → partition mapping changes;
  * **delete records before an offset** (`DeleteRecords`, the Kafka form of "truncate");
  * reset group offsets (earliest, latest, timestamp, offset), only for an empty group.
* **Lab** (its own page; `kafka-viewer` sees it read-only, `kafka-admin` changes it):
  * the producer's parameters: universe, speed, rate, seed, delivery mode, acks, linger, partitioner, skew, late,
    out-of-order and poison percentages; start and stop production;
  * each consumer's parameters and start/pause (lake sink, auditor), and start/stop for the Spark stream and the
    batch reconcile;
  * spec next to status for every component, presets, and reset to the Git defaults;
  * Cruise Control shown read-only: switching it rolls the shared brokers and stays an admin script.
* **GitOps-managed topics are structurally read-only.** The Strimzi Topic Operator would revert changes made
  outside a `KafkaTopic` CR, so for those topics the UI shows the owning CR instead. Data operations (delete
  records, offset resets) work on every `ex11.*` topic. Structural changes work only on topics without a CR, such as
  `ex11.scratch.*`.
* Kafbat UI, AKHQ and Redpanda Console are a feature checklist for K.0, not something to deploy.

**Processing:**
* **`lake-sink` (Rust, K.4):**
  * writes trades as Parquet to `s3://ex-11-kafka-markets/raw/<topic>/date=/hour=/`, one object per
    `<partition>-<firstOffset>-<lastOffset>`;
  * commits offsets **only after** the upload succeeds. That's at-least-once delivery; because a replay overwrites
    the same objects, the result is effectively exactly-once;
  * uses cooperative-sticky assignment, commit-on-revoke and static membership, and pauses partitions while the
    upload queue is full (backpressure).
* **Spark Structured Streaming (PySpark on the platform Spark image, K.5):**
  * computes 1-minute OHLCV + VWAP bars with event-time watermarks and the RocksDB state store, plus a trades ⋈
    quotes stream-stream join (effective spread);
  * writes Iceberg tables through Polaris (exactly-once by batch id) and publishes bars back to Kafka
    (at-least-once), with checkpoints on S3;
  * builds on the platform's `kafka_to_lakehouse.py`.
* **Batch (K.5):** a Spark batch job recomputes a day of bars from the raw Parquet and **reconciles** them with the
  streaming output (counts, OHLC equality). This is the batch half of "batch and stream", and the replay proof.
* **`auditor` (Rust, K.4):** a `read_committed` consumer that checks per-key `seq` for gaps and duplicates and
  measures end-to-end latency. It exports both as Prometheus metrics.

**Experiments** (K.6, `LAB.md`). Each one is a script with a hypothesis, the knob it turns, the metric it observes
and the book chapter it covers. Chapter numbers are for the 2nd edition (owner-confirmed in K.0). DESIGN.md §11
expands the themes below into 35 experiments.

**Break it on purpose** (owner refinement, 2026-12-20). Each experiment follows six stages; the script does stages
2–5:
1. predict;
2. set up from a known state: a seeded run of N events into a fresh scratch topic, or the live pipeline;
3. inject one fault;
4. collect the evidence (event timeline, 2-second lag samples, processed offset ranges, auditor report) into a
   results file;
5. restore;
6. **explain** in your own words.

DESIGN.md §11 maps the owner's six themes to experiments: partitioning, consumer groups, backpressure, delivery
guarantees, broker failures and replay. Instruments that keep the experiments flexible without changing the
architecture:
* **bounded generator runs:** publish exactly N deterministic events into a chosen topic;
* **8 lab consumers:** a StatefulSet whose instances start stopped. Each one can be started, stopped (leaves the
  group), paused (keeps its partitions), slowed or crashed (no leave) from the Lab area or a script, with
  configurable commit strategy, group protocol, assignor and static membership;
* **an event timeline topic:** rebalances, commits, crashes, run progress;
* **broker stop/start helpers**, gated by `EX11_DISRUPTIVE=1`.

Worked example **G6** (built in K.4):
1. publish 100,000 events into a 6-partition scratch topic;
2. run two consumers;
3. stop one;
4. observe the reassignment and lag;
5. restart it;
6. the results file explains what happened and why.

Its variants (crash, pause, static membership, KIP-848) isolate each mechanism.

| Theme | Experiments | Ch. |
|---|---|---|
| Delivery guarantees | `acks=0/1/all` × idempotence on/off while a broker pod is deleted, with the auditor counting loss and duplicates; transactions + `read_committed` consume-transform-produce; `min.insync.replicas=2` with one, then two brokers down (`NotEnoughReplicas`) | 3, 7, 8 |
| Replay | reset a group to a timestamp and rebuild into a new Iceberg table; restart Spark with and without its checkpoint; re-run a seed and get the same day; retention and `DeleteRecords` as the replay horizon | 4, 6, 8 |
| Backpressure | 10× burst; client quotas throttle the producer; `maxOffsetsPerTrigger`; consumer `pause()`; producer `buffer.memory`/`max.block.ms`; lag grows, then drains | 3, 4, 14 |
| State | watermarks vs injected late and out-of-order events; state-store size and TTL; kill the driver and recover from the checkpoint; compacted topics as state | 6, 14 |
| Partitions and groups | hot-key skew; adding partitions mid-stream (per-key ordering breaks); eager vs cooperative rebalances; more consumers than partitions; static membership | 4, 6 |
| Pipelines, admin, security | the S3 sink and the ClickHouse sinks (K.7); AdminClient behind the console; OAuth and prefixed ACLs (negative checks) | 5, 9, 11 |
| Operations | ISR shrink and expand, leader election, preferred-leader rebalancing; retention vs compaction; lag monitoring | 6, 12, 13 |

**Kind budget and platform prerequisites (settled in K.0; DESIGN.md §8–§9):**
* **Budget (measured on the Mac, 2026-12-20).** About 9 GiB of the shared VM's memory is free. The lab peaks at
  ≈ 3.7 GiB with one Spark application (★ at most one at a time). Kafka's 1 Gi volumes are host bind mounts (not
  enforced), and the lab caps itself at ≈ 555 MiB per broker with `retention.bytes`.
* **One K.1 platform PR (P1–P7) + platform ADR 0010** ("Data-plane grants for application namespaces"; 0009 is
  C.0's):
  * P1: the platform-owned namespace `ex-11-kafka-markets`, watched by the Spark operator;
  * P2: Kafka `internal` listener peer + cluster-CA reader;
  * P3: RustFS network allow-list + web-identity opt-ins;
  * P4: `examples` whitelist (StatefulSet, SecretStore, PodMonitor) + `helm upgrade argocd`;
  * P5: realm roles `kafka-viewer`/`kafka-admin` via groups `kafka-viewers`/`kafka-admins`;
  * P6: `kafka-lab` in `KIND_HOSTNAMES`;
  * P7: Polaris ingress for the namespace.
* **P8 (K.2a, done):** Strimzi metrics reporter, Kafka Exporter, PodMonitor and dashboards as two last-wave elements,
  plus a Prometheus grant for the console pod (ADR 0010 monitoring row).
* **P9 (K.6):** Cruise Control as a runtime switch, off by default (`scripts/kafka/cruise-control.sh on|off`).
  Switching rolls the brokers once.
* **Pre-tenancy compromise, as in Phase E:** `deploy.sh` applies the `KafkaTopic`s and `KafkaUser`s (in `kafka`),
  the `KeycloakOIDCClient`s (in `keycloak`), the RustFS bucket and per-ServiceAccount policies (`_lib/rustfs.sh`)
  and, from K.5, the namespace-scoped Polaris principals (`_lib/polaris.sh`); `teardown.sh` deletes them.
* **New images** (workloads ADR 0002): one Rust services image and one console image, built natively for amd64 and
  arm64, tagged by a hash of their inputs, pinned by digest.

**K.0 🔒 Design: event model, topology, identities, console scope** · M · R · deps: E.0
* *Context pack:* this phase; Phase E rules; `environments/kind/kafka/manifests/cluster/*`;
  `platforms/spark/README.md` (Streaming); `platforms/rustfs/README.md`; `infrastructure/AUTH.md` (Kafka OAuth,
  oauth2-proxy); workloads `examples/_lib/`.
* Output: `examples/11-kafka-markets/DESIGN.md` that confirms or changes the anchors above, plus the platform PR list,
  the kind budget, D54/D55 and the experiment list mapped to the book. Add a workloads ADR for any choice that
  outlives the example.
* *Done when:* you approve the design. **Approved 2026-12-20** (DESIGN.md + workloads ADRs 0002, 0003).

**K.1 Generator, topics and the example harness** · M · R · deps: K.0
* *Context pack:* DESIGN.md §1 + the sections its K.1 row lists; workloads ADRs 0002/0003; `examples/_lib/`.
* `market-sim` (a Rust crate under `crates/`) implements the model above:
  * a CLI with `--sink stdout|kafka`; it runs in the cluster or on the workstation, through kgateway with OAuth
    client credentials;
  * statistical tests: log-returns ≈ N((μ − σ²/2)Δ, σ²Δ), the correlation matrix is recovered, and a seed is
    deterministic.
* deploy/verify/teardown skeleton, with `EX11_UNIVERSE`/`EX11_SPEED`/`EX11_RATE`/`EX11_SEED` overrides written to
  the control topic; the platform PR (P1–P7 + ADR 0010); the first workloads image pipeline (ADR 0002).
* *Done when:* `verify.sh` shows that:
  * offsets advance on every partition;
  * each `security_id` always lands on the same partition;
  * a write to a forbidden topic is refused (an ACL negative check).

  Teardown leaves zero leftovers, topics included.

**K.2 Kafka console: observe (SSO, read-only)** · L · R · deps: K.1 · **split into K.2a and K.2b** (owner decision,
2026-12-20, at the start of the build)

**K.2a Console BFF, auth and the Cluster pages; image build cache; P8** · M · R · deps: K.1 · ✅ 2026-12-20
* *Context pack:* DESIGN.md §1, §4.2, §5, §9 (P8); workloads ADR 0002; `examples/_lib/`.
* **Image build caching first** (planning review, 2026-12-20): cargo-chef dependency layers plus the BuildKit GitHub
  Actions cache, with `main` warming it; `inputs-<hash>` tags and digest pins unchanged (workloads ADR 0002,
  decision 9). Owner decision: release builds on every branch, with a cheaper release profile (no LTO).
* The Rust BFF (`crates/kafka-console`) and the React SPA (`console/`) as a second image; oauth2-proxy, the sign-in
  client, three throwaway users and `_lib/oidc.sh`; P8.
* *Done when:* a `kafka-viewers` member signs in through oauth2-proxy and goes cluster → topic → partition; a user
  without the role gets 403; the BFF refuses a missing or foreign-client token. **Done** (34/34 checks on the Mac).

**K.2b Console: messages, live tail, consumer groups** · M · R · deps: K.2a · ✅ 2026-12-20
* *Context pack:* DESIGN.md §1, §5 (the K.2b rows and "Where the Cluster area's data comes from"); the K.2a handoff;
  `crates/kafka-console/`.
* Message browser (partition + offset, timestamp, key with the murmur2 partition, bounded content filter), live tail
  (SSE, `assign` without a group, bounded buffer, ★ 3 tails per user), consumer groups (members, assignment, protocol,
  lag per partition, history from Kafka Exporter), the schema and ACL views.
* *Done when:*
  * a `kafka-viewers` member goes from partition → messages, and watches the live tail;
  * a running group's lag shows per partition.

  **Done** (54/54 checks on the Mac, with a classic and a consumer-protocol group).

**K.3 Kafka console: manage + the Lab area** · L · R · deps: K.2 · **split into K.3a and K.3b** (owner decision,
2026-12-21, at the start of the build)

**K.3a Console: Cluster-area admin actions and the audit trail** · M · R · deps: K.2b · ✅ 2026-12-21
* *Context pack:* DESIGN.md §1, §5 (the K.3 rows); the K.2b handoff; `crates/kafka-console/`, `console/`.
* Admin actions in context, `kafka-admin` only, each with a typed confirmation and one `ex11.lab.audit.v1` record:
  create, alter (retention, `min.insync.replicas`, cleanup policy) and delete a scratch topic; add partitions (with
  the key → partition warning); delete records before an offset on any `ex11.*` topic; reset an empty group's
  offsets (earliest, latest, timestamp, offset); produce a message to a scratch topic. Quotas from the `KafkaUser`s,
  read-only.
* *Done when:*
  * as a `kafka-admins` member you create, alter and delete a scratch topic;
  * you delete records before an offset and see the log start offset move;
  * you reset an empty group's offsets;
  * a `kafka-viewers` member's mutations are refused by the BFF;
  * every admin action appears in `ex11.lab.audit.v1`.

  **Done** (71/71 checks on the Mac: 54 + 17 for K.3a).

**K.3b Console: the Lab area** · M · R · deps: K.3a · ✅ 2026-12-21
* *Context pack:* DESIGN.md §1, §5.1, §6; the K.3a handoff; `crates/kafka-console/`, `console/`,
  `crates/market-sim/src/plane.rs`.
* The **Lab area** is its own page, separate from the monitoring views (DESIGN.md §5.1). K.3b builds:
  * the page and the schema-driven form over the control topic;
  * spec next to status, presets, and reset to the Git defaults;
  * the producer panel.

  K.4 and K.5 add their components' panels.
* *Done when:*
  * from the **Lab** area you start and stop production, and change the rate, the speed (live) and the universe size
    (applied at the next simulated day, shown as pending until then). The settings survive a pod restart;
  * a `kafka-viewers` member sees the Lab area read-only, and the BFF refuses their mutations;
  * every Lab change appears in `ex11.lab.audit.v1`.

  **Done** (83/83 checks on the Mac: 71 + 12 for K.3b; the universe applied at the next simulated day in a browser
  pass).

**K.4 Rust consumers: lake sink, auditor, lab consumers; lake browser and timeline** · L · R · deps: K.1 (K.3 for the
UI controls) · **split into K.4a and K.4b** (owner decision, 2026-12-21, at the start of the build)

**K.4a Lake sink, market-auditor and the lake browser** · M · R · deps: K.3b · ✅ 2026-12-21
* *Context pack:* DESIGN.md §1, §5.1, §6, §7.1, §7.2; the K.3b handoff; `crates/ex11-common/`, `crates/kafka-console/`,
  `console/`, `crates/market-sim/src/plane.rs`; platform `platforms/rustfs/README.md` (web identity).
* `lake-sink` and `market-auditor` (Rust crates in the services image), their Lab panels, and the console's **Lake** page
  (objects, coverage per partition, Parquet preview).
* *Done when:*
  * Parquet lands in RustFS and shows in the RustFS console and the lab console;
  * killing the sink mid-batch and restarting it leaves no gaps and no duplicate objects (the auditor is clean);
  * pausing the sink from the Lab area grows lag; resuming drains it. The auditor starts and pauses there too.

  **Done** (106/106 checks on the Mac: 84 + 22 for K.4a; the RustFS console listing is the owner's browser check).

**K.4b Lab consumers, generator runs, the timeline and G6** · M · R · deps: K.4a · ✅ 2026-12-21 · runs as a **build**
session (xhigh) and a **verify** session (high), §0 item 8
* *Context pack:* DESIGN.md §1, §5.1, §6, §7.5, §11.1; the K.4a handoff; `crates/ex11-common/src/plane.rs`,
  `crates/kafka-console/`, `console/`, `crates/market-sim/src/runs.rs`.
* The 8 `lab-consumer` instances (StatefulSet) and their Lab panel, the "Publish N events" panel over bounded runs, the
  timeline panel, the read-only brokers panel, `experiments/lib.sh` and `experiments/G6.sh`.
* *Done when:* **G6 runs end to end, from the Lab area and from `experiments/G6.sh`.** Its results file shows:
  * the reassignment and the per-partition lag curves;
  * a duplicates count consistent with the variant: about 0 after a stop, up to one auto-commit interval after a
    crash;
  * zero gaps.

  **Build** (2026-12-21, branch `se3/K.4b-lab-consumers`): the crate, the BFF and SPA panels, the experiment
  scripts and verify.sh's K.4b checks, tested against a local Kafka 4.1 (see the handoff).
  **Done** (verify, 2026-12-21: 118/118 checks on the Mac; `G6.sh` with 100,000 events for stop, crash, pause and
  static on both protocols, all without a gap; G6 once from the Lab area in a browser).

**K.5 Spark streaming + batch reconciliation** · L · R · deps: K.1 (K.3 for the UI controls) · **split into K.5a and
K.5b** (planning review, 2026-12-21, like K.2–K.4)

**K.5a Spark bars stream: Iceberg, Kafka, checkpoints** · M · R · deps: K.3b (runs after K.4b) · ✅ 2026-12-22
* *Context pack:* DESIGN.md §1, §4.3, §5.1 (the "Spark: bars stream" panel), §7.3 (bars, settings); the K.4b handoff;
  platform `platforms/spark/README.md` (Streaming, isolated team namespace) and `images/spark/jobs/kafka_to_lakehouse.py`.
* `bars_stream.py` from the jobs ConfigMap: 1-minute OHLCV + VWAP bars into Iceberg `lakehouse.ex11_markets.bars_1m`,
  and a second query publishing them to `ex11.markets.bars.1m.v1`, both with S3 checkpoints. Also the Polaris principal
  for the example's namespace (`_lib/polaris.sh`), the BFF's create/delete of the `SparkApplication`, the Lab panel,
  and Spark progress from the driver metrics.
* *Done when:*
  * bars appear in Iceberg (Polaris) and on `ex11.markets.bars.1m.v1`;
  * after a driver kill, the job recovers from its S3 checkpoint with no duplicate Iceberg rows (S3);
  * a restart with its checkpoint has no duplicate rows; without it, `latest` leaves a gap and `earliest` duplicates
    (R2);
  * `maxOffsetsPerTrigger` bounds the batch size (B5);
  * the Spark stream starts and stops from the Lab area, and teardown removes the Iceberg tables and the principal.

**K.5b Spread join and batch reconciliation** · M · R · deps: K.5a · ✅ 2026-12-22
* *Context pack:* DESIGN.md §1, §5.1 (the "Spark: reconcile" panel), §7.3 (spread), §7.4; the K.5a handoff.
* The trade ⋈ quote as-of join for the effective spread. ★ `transformWithStateInPandas`; if the platform image lacks
  pandas/pyarrow, use the interval-join fallback. Also `bars_batch.py`, `reconcile.py` and the Lab panel.
  *(Built: the image lacks both, and the interval join was too slow near the open, so the as-of join runs over
  sliding windows; DESIGN §7.3.)*
* *Done when:*
  * for a replayed window with `late_pct = 0`, the batch job's bars equal the streaming bars;
  * with late events, the difference equals Spark's `numRowsDroppedByWatermark` (S1);
  * the spread appears for trades that have a quote at or before them;
  * the reconcile runs for a date from the Lab area and shows its result.

**K.5c Platform Spark: renew the Polaris token** · S · R · deps: K.5a (added 2026-12-23; found in K.6a)
* **Problem.** Iceberg renews its Polaris token by token exchange unless `token-exchange-enabled` is `false`. Keycloak
  refuses that for these clients. In the lab, the first commit after the token's 5 minutes ended the job, and nobody
  noticed because the operator restarted it from its checkpoint. K.6a fixed the lab's jobs only.
* **The platform's own Spark probably fails the same way** (not tested). It uses the same client, and sets
  `token-refresh-enabled` without `token-exchange-enabled`, in two files for each of kind, dev and prod:
  * `environments/<env>/spark/manifests/spark-connect/server.yaml`: Spark Connect, which runs for days;
  * `environments/<env>/spark/manifests/argo-workflows/defaults.json`: every job submitted through Argo Workflows,
    `spark-kafka-to-lakehouse` included.
* **Reproduce it first, on the Mac.** One job commits to an Iceberg table, waits until its token has expired, and commits
  again. Run it through Spark Connect and through `spark-submit`. If it doesn't fail, find out why before changing
  anything.
* **Fix:** `spark.sql.catalog.lakehouse.token-exchange-enabled: "false"` in all six files. Say why in a comment in
  `server.yaml` and in `platforms/spark/README.md` (JSON has no comments).
* **Keep the check:** `scripts/spark/check-token-renewal.sh` runs that job on both paths. It stays out of
  `spark-platform-smoke`, which has to stay short. An offline check fails if a file sets one property without the other.
* The fix restarts the Spark Connect server, so run this step when nothing else uses Spark.
* *Done when, on the Mac:*
  * the check fails before the fix and passes after it, on both paths, with commits after 6 and 11 minutes (two
    renewals) from the same driver;
  * `spark-platform-smoke` still passes;
  * every app is Synced/Healthy.

**K.6 Experiments and write-up** · L · R · deps: K.3–K.5 · split into K.6a and K.6b (planning review, 2026-12-20),
and further per theme if either grows
* Every `LAB.md` experiment is a script under `experiments/` with assertions: predict, break, observe, restore. They
  become Phase 10 eval fixtures.
* Each run writes `experiments/results/<id>/<UTC>.md` (prediction, parameters, steps, observations, then **your
  explanation** and the production takeaway). RUNS.md quotes the runs worth keeping. This is the portfolio piece.
* **K.6a, inside the example's scope:** every experiment that doesn't need `EX11_DISRUPTIVE=1`. It also checks the
  network-isolation lever against kind's NetworkPolicy implementation (DESIGN §11.1).
* **K.6b, shared-cluster events, in a session of their own:**
  * the platform PR P9 (the Cruise Control switch). Prove first that RollingSync syncs an Application changed this
    way; if it doesn't, use the Git-switch fallback (DESIGN §9);
  * every experiment that kills or stops a broker or rolls the cluster: D1, D2, O1, O2, O4. D2 can lose the KRaft
    quorum, and the P9 switch rolls all three brokers.

  Run K.6b with nothing else using Kafka. Afterwards all apps must be Synced/Healthy again and the switch off.
* *Done when:* every experiment runs from a clean deploy and asserts its expected outcome. After K.6b, the platform's
  own Kafka consumers have recovered.

  **Done** (K.6a: 30 experiments; K.6b: the 5 that stop brokers, 154/154 checks on the Mac, 2026-12-22).

**K.7 Kafka → ClickHouse (the join with Phase C)** · L · R · deps: K.1, C.3 (K.7b also P10) · split into a (Kafka
engine + `ch-sink`) and b (`KafkaConnect` + A3) if it grows
* A Kafka engine table + materialized view feeds `ReplicatedMergeTree` trades and an `AggregatingMergeTree` of bars.
  They live in the example's database on the shared cluster, through a grant to the clickhouse tier (D51).
* **Three ingestion paths, one table each, so they compare side by side** (D53; DESIGN.md §7.6):
  * the Kafka engine above (★);
  * Strimzi `KafkaConnect` + the ClickHouse sink connector;
  * **`ch-sink`, the example's own Rust consumer application** (simulation → Kafka → consumer → ClickHouse). It uses
    lake-sink's deterministic batches and `insert_deduplication_token`, so retries don't duplicate rows.

  A delivery-guarantee experiment (A3) crashes each path mid-batch. The grant to the clickhouse tier also gives
  `ch-sink` its own ClickHouse user (`INSERT` on its table) and network access from the example namespace.
* **`KafkaConnect` needs a platform PR first (P10, DESIGN §9; planning review, 2026-12-20).** The Strimzi operator
  watches only `kafka` (`watchNamespaces: [kafka]`), and ADR 0010's tier table has no Strimzi row. Before K.7b, P10
  decides and lands:
  * **where Connect runs.** ★ Watch the example namespace: a new ADR 0010 row (Strimzi
    `watchNamespaces`), plus `KafkaConnect`/`KafkaConnector` in the `examples` AppProject whitelist (then
    `helm upgrade argocd`). The alternative is a central Connect cluster in `kafka`, which the example would only
    configure;
  * **the Connect image** with the ClickHouse connector plugin. ★ Build it with the ADR 0002 pipeline (native
    multi-arch, digest-pinned), not Strimzi's `spec.build`, which needs registry push credentials in the cluster;
  * the plugin's license check and notices inside the image (workloads ADR 0002 decision 8).

  **As built (K.7b, 2026-12-23):** in the example's namespace (owner's OK). Two things the plan had missed:
  * the namespace had to move from the Spark tier to the Kafka tier. On a fresh cluster Strimzi's chart (wave 2) would
    have waited for Spark's tier (wave 4) for ever. **The move can delete the namespace** if Spark's Application syncs
    first, so the live object gets `Prune=false` before the branch or the merge reaches the cluster (ADR 0010);
  * the sink's exactly-once mode needs ClickHouse: the server setting `keeper_map_path_prefix`, the grant for `KeeperMap`,
    and the user `ex11_markets_connect`.
* The console gains a live ClickHouse tab. The example still deploys and tears down without the ClickHouse tier.
* **With C.4, a lake cross-check (optional).** ClickHouse also reads the example's lake: lake-sink's Parquet
  (`s3()`) and Iceberg `ex11_markets.bars_1m` through `DataLakeCatalog`. One query compares ClickHouse's own bars with
  Spark's. The read grants on the `ex11` bucket and Iceberg namespace are part of K.7's ClickHouse grant.
* *Done when:*
  * rows reach both replicas within seconds of being produced;
  * counts reconcile with the auditor for each path (A3 records where the Kafka engine and Connect differ);
  * teardown empties the example's database and deletes the consumer groups. (Changed in K.7a: the database and its users
    are the platform's, ADR 0010 decision 4.)

### Phase C: ClickHouse product (detour)
**Goal:** add open-source ClickHouse as a platform product by following `infrastructure/ADDING-A-PRODUCT.md`,
as close to a production deployment as kind allows. **[ADR 0009](../adr/0009-clickhouse-product-design.md) (C.0) is the
design; where the text below and the ADR differ, the ADR wins.**
* the **ClickHouse Operator** (ClickHouse Inc., Apache-2.0; the owner's choice; D52);
* a **2-replica, 1-shard** cluster with a 3-node **ClickHouse Keeper** ensemble;
* `Replicated` databases with `ReplicatedMergeTree` tables;
* TLS from cert-manager, SQL access control as code, and Keycloak SSO for people (through Grafana; desktop SQL clients
  use personal SQL users, D57);
* backups to S3 (RustFS on kind), metrics and dashboards;
* a native Kafka ingestion path (C.3);
* **read access to the data lake**: Parquet in S3 (RustFS on kind) and Iceberg tables through Polaris (C.4, D56);
* **desktop SQL clients**: DBeaver and `clickhouse-client` from the workstation, through kgateway (C.4, D57).

Phase C is independent of Phase K except for K.7. Update ADDING-A-PRODUCT.md with whatever the onboarding teaches.

**Data-plane model (D51, decided in C.0):**

| Option | Shape | Fit |
|---|---|---|
| Central (Kafka model) | one platform cluster in `clickhouse`; databases, users and grants by PR to the tier | cheap on kind, but one blast radius and one sizing for every consumer |
| App-owned (Postgres model) | operator only; each app ships its own `KeeperCluster` + `ClickHouseCluster` from a platform chart | isolation, but ≥ 5 pods per consumer (2 servers + 3 Keepers), and the operator pairs each cluster 1:1 with its Keeper |
| ★ **Hybrid (OpenSearch model)** | an operator in `clickhouse-system` with an explicit watch list (ADR 0009 decision 1), and **one platform-shared cluster** in `clickhouse` (the 2-replica cluster). Its databases, users, roles and quotas are config-as-code in the tier; consumers PR a grant, like Kafka users and Polaris principals. Apps that need isolation own a cluster in their namespace from the **same** chart | ClickHouse is usually a shared analytics sink for many streams, and kind can't afford a Keeper ensemble per app. The isolation path stays open |

**Production canon (C.0 checks each item against the operator docs):**
* **Keeper:** 3 replicas (an odd quorum), separate from the servers, with anti-affinity across kind workers and PVCs.
* **Servers:**
  * `replicas: 2`, `shards: 1`, pod anti-affinity, a PDB, requests and limits;
  * databases `ENGINE = Replicated`; tables `ReplicatedMergeTree` with `ORDER BY` chosen for the queries, `PARTITION BY`
    day or month, and TTL;
  * an `insert_quorum` / `async_insert` policy.
* **TLS** on native (9440), HTTPS (8443) and interserver traffic (9009, by an override), issued by
  `platform-internal-ca`. The plaintext client ports are off. The operator's management ports 9001/9002 can't be
  turned off, so a NetworkPolicy limits them to the cluster and the operator.
* **Users and roles:**
  * SQL-driven access control (replicated access storage), applied by an idempotent tracked Job (the
    OpenSearch/Polaris config-Job pattern);
  * passwords come from ESO-generated Secrets;
  * the `default` user is locked down.
* **People:**
  * **Open-source ClickHouse can't take Keycloak tokens.** JWT authentication is in ClickHouse Cloud (Enterprise) and
    ClickHouse Private only (checked against the docs on 2026-12-22). The open-source server authenticates with
    passwords, X.509 client certificates, SSH keys, LDAP or Kerberos.
  * ★ Queries and dashboards go through Grafana's ClickHouse data source; Grafana already has Keycloak SSO. Realm
    roles: `clickhouse-admin`, `clickhouse-user` (groups `clickhouse-admins`, `clickhouse-users`).
  * Desktop SQL clients (DBeaver, `clickhouse-client`) use **personal SQL users** managed as code (D57, C.4).
  * The built-in web SQL UI (`/play`) isn't exposed: C.0 found no safe mapping from a Keycloak user to a SQL user.
* **Backups:**
  * scheduled native `BACKUP … TO S3`: RustFS on kind, S3 with Pod Identity on EKS;
  * a **restore drill** in the acceptance checks (the same discipline as CNPG/barman).
* **Observability:**
  * the built-in Prometheus endpoint → a ServiceMonitor, rendered only if the CRD exists;
  * Grafana dashboards and operator events;
  * the README explains the key system tables: `system.replicas`, `system.replication_queue`,
    `system.kafka_consumers`.
* **NetworkPolicies:** default-deny in `clickhouse`; Keeper only from the servers; clients only from listed namespaces
  and kgateway.
* **dev/prod:** gp3 PVCs, zone spread, S3 through Pod Identity. CI renders both overlays (§1.18).

**Kafka → ClickHouse (D53):**
* ★ The ClickHouse **Kafka table engine + materialized view → `ReplicatedMergeTree`**. It's native (no extra product)
  and at-least-once, uses one consumer group per table, and scales with `kafka_num_consumers`.
* Alternatives, kept for the K.7 experiment:
  * Strimzi `KafkaConnect` + the ClickHouse Kafka Connect sink (Apache-2.0; claims exactly-once);
  * a custom Rust consumer.
* ClickPipes is ClickHouse Cloud only, so it's excluded.
* **Spike in C.3:** librdkafka's OAUTHBEARER OIDC (`sasl.oauthbearer.method=oidc`) through the kgateway TLS-passthrough
  listener, set in ClickHouse's `<kafka>` config. If it fails, C.3 picks a fallback; loosening the Kafka listeners
  isn't one.

**Lake access (D56; owner request, 2026-12-22):**
* **Why not mount the bucket into `user_files`.** `user_files` (`user_files_path`, default
  `/var/lib/clickhouse/user_files/`; the Bitnami chart kept it on its data volume) is the read/write folder of the
  `file()` table function. Mounting S3 there needs a FUSE driver (s3fs, Mountpoint for S3), which brings:
  * a privileged pod or a CSI driver;
  * POSIX semantics that object storage doesn't have;
  * two replicas writing through the same mount.

  ClickHouse reads object storage natively, so it doesn't need a mount. `user_files` stays on the data PVC, for ad-hoc
  local files only.
* ★ **Parquet in the lake:** the `s3()` / `s3Cluster()` table functions and the `S3` table engine, with glob paths and
  Hive-style partition columns (`date=`, `hour=`). Credentials live in a **named collection**, never in SQL.
* ★ **Iceberg through Polaris:** the `DataLakeCatalog` database engine against Polaris's Iceberg REST catalog
  (`catalog_type = 'rest'`). It needs ClickHouse **≥ 26.1**, so C.0's LTS must be at least that. It uses a read-only
  Polaris principal, and every catalog table appears as a ClickHouse table. **26.8 LTS has a regression** that breaks
  every read when the catalog returns `s3.endpoint`, as ours does (ClickHouse/ClickHouse#136141); ADR 0009 decision 7
  has the tested workaround and fallback.
* **S3 credentials:**
  * **Iceberg:** Polaris vends table-scoped credentials, on kind too (corrected in C.0).
  * **Plain `s3()` on kind:** a static read-only key from an ESO-generated Secret, in the named collection. Web identity
    can't work (C.0): ClickHouse's S3 client only calls AWS's own STS address.
  * ClickHouse's OpenSSL client config trusts the RustFS CA.
  * **On EKS:** Polaris vends credentials, and Pod Identity covers plain `s3()`.
* **Read-only.** Spark owns Iceberg writes. ClickHouse writing to the lake (`INSERT INTO FUNCTION s3`, Iceberg writes)
  is out of scope.

**SQL clients (D57; owner request, 2026-12-22).** How people usually work with ClickHouse:
* `clickhouse-client` is the canonical CLI: native protocol, fast, scriptable.
* A desktop SQL IDE is the norm for interactive work: **DBeaver Community** (free; ClickHouse's documented partner
  integration, JDBC over HTTPS) or **JetBrains DataGrip** (paid).
* Grafana is used for dashboards; Superset or Metabase for BI.
* `clickhouse-local` (or chDB in Python) queries local files and S3 without a server.

The plan provides:
* ★ **DBeaver and `clickhouse-client` from the workstation**, both through kgateway:
  * HTTPS on `clickhouse.kind.archistrate.dev`, for DBeaver/JDBC;
  * native TLS by SNI passthrough on `clickhouse-native.kind.archistrate.dev`, for `clickhouse-client`.

  Both use port **443**: the kind host doesn't map 8443 or 9440, and adding them needs a cluster rebuild (C.0).

  The hostnames go in `KIND_HOSTNAMES`. A NetworkPolicy admits only kgateway from outside the listed namespaces.
* **Personal SQL users as code,** with roles `clickhouse_admin` or `clickhouse_reader`.
  * ★ Password from an ESO-generated Secret that the owner reads once.
  * Alternative: an X.509 client certificate from cert-manager (DBeaver and `clickhouse-client` support both).

  This isn't SSO, and the README says so. Grafana is the SSO path.
* `clickhouse-local` is documented for ad-hoc work on downloaded Parquet. It needs no cluster changes.

**C.0 🔒 ADR 0009: ClickHouse product design** · M · R · deps: 0.8b2
* *Context pack:*
  * `infrastructure/ADDING-A-PRODUCT.md`: operator decision, data-plane models, the OpenSearch and Polaris patterns,
    final checklist;
  * `infrastructure/AUTH.md`, `platforms/opensearch/README.md`,
    `environments/kind/kafka/manifests/cluster/kafka-cluster.yaml`;
  * [ADR 0010](../adr/0010-data-plane-grants-for-application-namespaces.md) (data-plane grants for application
    namespaces);
  * workloads `examples/11-kafka-markets/DESIGN.md` §7.6 (what `ch-sink` needs) and §8 (the measured kind budget);
  * for D56/D57: `platforms/polaris/README.md` (principals, credential vending), `platforms/rustfs/README.md` and
    AUTH.md §4.12 (web identity);
  * the ClickHouse Operator docs: overview, configuration, TLS, scaling, monitoring, network policies.
* Decide:
  * **the operator (D52):** the ClickHouse Operator ★ or Altinity `clickhouse-operator`. The ClickHouse Operator is
    pre-1.0 (`v0.0.9`, `v1alpha1`/`v1alpha2` APIs as of 2026-12); Altinity's is mature and also Apache-2.0. Record
    the alpha risk, the CRD upgrade policy and the exit path;
  * the server **LTS** version and image (arm64 check, 0.6a). It must be **≥ 26.1**, for `DataLakeCatalog` with
    Polaris (D56);
  * D51 and D53;
  * **D56 (lake access):** how ClickHouse authenticates to RustFS (web identity or static key) and to Polaris (a
    read-only principal);
  * **D57 (SQL clients):** personal users with a password or a client certificate; the kgateway routes;
  * **ClickHouse as an ADR 0010 tier.** An application namespace's grant is a database, an application user with
    table-level privileges, and network access from the namespace. The application owns its data objects and drops
    them on teardown (ADR 0010 decision 4). This is what K.7 needs for its Kafka engine tables and for `ch-sink`;
  * **sizing against the measured headroom.** DESIGN §8 measured about 9 GiB free on the Mac; the lab peaks near
    3.7 GiB, or 4.5 GiB with Cruise Control on. Set requests and limits for 2 servers + 3 Keepers so the cluster fits
    next to the lab, or record which combinations can't run at once;
  * the kind storage class, the auth model and the backup tool;
  * namespaces `clickhouse-system` + `clickhouse`, and the waves;
  * what ADDING-A-PRODUCT.md gains.
* *Done when:* ADR 0009 is accepted.

**C.1 Operator tier** · M · E · deps: C.0
* **Chart and images:**
  * pin **both** charts at the same version in `registry.yaml` (`clickhouse-operator`, `clickhouse-cluster`, from
    `oci://ghcr.io/clickhouse`), vendor them, and follow the CRD lifecycle policy (step 2a);
  * add `images/clickhouse/images.yaml` (operator, server, Keeper) and mirror the images multi-arch; values use the
    mirrored image with a full version tag;
  * add the ECR repositories to both Terraform environment roots.
* **`environments/kind/clickhouse/`:**
  * prereq: namespaces (the trust-bundle label on `clickhouse`), `argocd-rbac.yaml` and the StorageClass;
  * operator values: watch list `[clickhouse]` with a chart patch for per-namespace RBAC, webhook TLS from
    cert-manager, metrics, version checks off (ADR 0009 decision 1).
* **Argo CD wiring:**
  * `applicationsets/kind-clickhouse.yaml` (prereq → operator);
  * AppProject destinations and Argo CD health checks for `ClickHouseCluster`/`KeeperCluster`;
  * the bootstrap include list, then `helm upgrade argocd` (the bootstrap is imperative).
* **Validation and notices:** the validation map; dev/prod overlays rendered in CI; the CRs checked offline against the
  CRD schemas with unknown fields rejected; `THIRD_PARTY_NOTICES.md` rows.
* **Docs:**
  * start `platforms/clickhouse/README.md` with **"Alpha operator and the Altinity fallback"** (owner's request): the
    operator is alpha, what contains the risk, when to leave, and the migration steps (ADR 0009 decision 1);
  * the README also has the playbook's operator product decision, the data-plane model and the upgrade procedure.
* **Quickstart:** register the tier in `kind/scripts/quickstart.sh` (size, dependencies, description).
* *Done when:* the operator is Synced/Healthy on the Mac, it can't read a Secret outside its namespaces (or the ADR's
  fallback is recorded), the README has the fallback section, and every other app is still Synced/Healthy.

**C.2 Shared cluster, access, TLS, backups, observability** · L · R · deps: C.1 · **split into C.2a and C.2b**
(planning review, 2026-12-21)

**C.2a Shared cluster, TLS, access control, NetworkPolicies** · M · R · deps: C.1
* **Carried over from C.1:** add the cluster and Keeper values files to `CHART_VALUES["clickhouse-cluster"]`
  (`validate-helm.sh` then checks them against the CRDs). In `kind/scripts/quickstart.sh`, set the `clickhouse` tier's
  memory (~1,100 MiB), its description and what it needs; C.2b adds `monitoring`, C.3 and C.4 check `kafka` and
  `polaris`.
* **In `clickhouse`:** KeeperCluster (3) + ClickHouseCluster (2 replicas × 1 shard), TLS from `platform-internal-ca`,
  the access-control Job, and the NetworkPolicies.
* **Secrets:** `scripts/bootstrap/deploy-clickhouse.sh` seeds the kind vault (a no-op on dev/prod); ESO copies the
  passwords.
* **The access Job:** base and offline tests in `infrastructure/products/clickhouse/access-job/`, a tracked Job
  rather than a Sync hook (ADR 0009 decision 15).
* **dev/prod:** the same resources with gp3, `aws-secrets-manager` and zone spread, rendered in CI.
* **Docs:** extend `platforms/clickhouse/README.md` (architecture, ports, users and roles, the checks to re-run after
  an upgrade).
* *Done when, on the Mac:*
  * a row inserted on replica 0 reads back on replica 1;
  * deleting a server pod doesn't stop inserts, and the replica catches up (`system.replicas`);
  * deleting the Keeper leader keeps the quorum;
  * 8123 and 9000 are closed, 9009 answers only over HTTPS, 9001/9002 are refused from any other pod, and a user
    without a grant is refused;
  * `default` is refused from outside its pod, even with the right password;
  * memory on arm64 is measured against ADR 0009's sizing table;
  * no app is non-Healthy.

**C.2b Backups, Grafana SSO, observability, docs** · M · R · deps: C.2a
* **In `clickhouse`:** the backup schedule, `scripts/clickhouse/restore.sh`, the ServiceMonitor and dashboards.
* **Carried over from C.3:** the named collection `backups` gets a generated name (ADR 0009 "As built (C.3)").
* **RustFS:** the static-key onboarding for `clickhouse-backup` (`platforms/rustfs/README.md`): `grants.txt`,
  `IAM_USERS`, the vault Secret and its reader, and the network allow-list entry.
* **Identity:** Keycloak realm roles and groups in every realm import, then `sync-keycloak-realm.sh`; the Grafana data
  source in its own Grafana organization (Grafana OSS has no data source permissions; ADR 0009 decision 6). The plugin
  comes from a platform-built image (`build:` in
  `images.yaml`), not a runtime download.
* **dev/prod:** the backup bucket and Pod Identity role in Terraform.
* **Docs:** finish `platforms/clickhouse/README.md`; AUTH.md (table row and section); IDENTITIES.md §3; the Keycloak
  README; "Patterns from the ClickHouse onboarding" in ADDING-A-PRODUCT.md.
* *Done when, on the Mac:*
  * a backup restores into a scratch database with equal counts;
  * a user in group `clickhouse-users` queries through Grafana, and a Grafana viewer without the role can't;
  * no app is non-Healthy.

**C.3 Kafka integration (platform side)** · M · R · deps: C.2a
* The product-owned Keycloak client `clickhouse` (C.4 uses the same one; whichever step runs first ships it) and a
  `KafkaUser` `clickhouse`, whose ACLs follow consumer grants.
* The Strimzi cluster CA copied into `clickhouse`, as an optional last element with `optional: true` mounts.
* A smoke topic → Kafka engine → MV → `ReplicatedMergeTree`.
* Documentation of how a consumer requests its grant: a database, an application user, network access from its
  namespace (the ADR 0010 row from C.0), and a Kafka ingestion grant.
* *Done when:*
  * smoke events appear on both replicas;
  * a scratch application namespace with that grant can insert into its own table, and is refused on another
    database (negative check);
  * without the kafka tier, only this element is unhealthy.

**C.4 Lake access and SQL clients** · M · R · deps: C.2a (owner request, 2026-12-22; independent of C.3)
* *Context pack:* ADR 0009; the C.2a handoff; Phase C "Lake access (D56)" and "SQL clients (D57)";
  `platforms/polaris/README.md`, `platforms/rustfs/README.md`, AUTH.md §4.12; `kind/scripts/lib-hosts.sh`.
* **Carried over from C.3:** the named collection `lake` gets a generated name, and `remote_url_allow_hosts` must also list
  the Kafka bootstrap address (ADR 0009 "As built (C.3)"). The Keycloak client exists; add only its role annotation.
* **Carried over from C.2b:** add the Secret of `lake` as one more source of the volume `collections`, and the prefix
  `lake` to `query_masking_rules` (both in `cluster-values.yaml`). Give the RustFS user `clickhouse-lake` the same
  onboarding as `clickhouse-backup`. A new settings profile needs
  `s3_allow_server_credentials_in_user_queries = 0 CONST`.
* **One platform PR across the tiers it touches:**
  * the Keycloak client `clickhouse` (shared with C.3) with the realm role `polaris-lakehouse-reader`, and its
    read-only Polaris principal (the Polaris config payload);
  * the static-key onboarding for the read-only RustFS user `clickhouse-lake`, as in C.2b;
  * the trailing slash on the Polaris catalog's `endpoint` in `polaris.json` (the 26.8 workaround; approved by the
    owner).
    **Note it where it is:** JSON has no comments, so the note goes in the header of `polaris/manifests/config/`
    `kustomization.yaml`, next to `kmsUnavailable`: why the slash is there, ClickHouse/ClickHouse#136141, and when to
    remove it. Repeat it in `platforms/polaris/README.md` and in the ClickHouse README's upgrade section;
  * the named collection and the `DataLakeCatalog` database `lakehouse`, from the access-control Job;
  * the kgateway routes (HTTPS + native TLS passthrough, both on 443), the Gateway listener, and the `KIND_HOSTNAMES`
    entries (the NetworkPolicy already admits `kgateway-system`, from C.2a);
  * the owner's personal SQL user and roles.
* **Docs:** the README gains "Query the lake" (`s3()`, `DataLakeCatalog`) and "Connect with DBeaver /
  `clickhouse-client`" (driver, URL, CA, user), plus a short guide to choosing a SQL client.
* *Done when, on the Mac:*
  * `s3()` with the named collection reads a platform smoke Parquet prefix, with equal counts on both replicas;
  * `SHOW TABLES FROM lakehouse` lists the Iceberg table `iceberg_events` that the platform's
    `spark-platform-smoke` workflow writes (`lakehouse_smoke.py`), and its count equals Spark's;
  * that Spark workflow still passes with the trailing slash, and a second run of the `polaris-config` Job reports the
    catalog as unchanged;
  * a write to the lake and a read of an ungranted bucket or Iceberg namespace are both refused (negative checks);
  * DBeaver (JDBC over HTTPS) and `clickhouse-client` (native TLS) connect from the workstation as the owner's user;
  * a wrong password and plaintext are refused;
  * no app is non-Healthy.

### Phase 1: Platform multi-tenancy (the bridge)
*"Tenant" in this phase means a **workload tenant** (a team or repo inside one installation, §1.5), not a SaaS customer
(Phase S).*
**1.0 The delivery model** · split into 1.0a / 1.0b / 1.0c (2026-12-26), and 1.0d added (2026-12-29) · deps: R.5. Two questions change the same
ApplicationSets, so one ADR answers both: where an installation's settings come from, and how products bring their
dependencies.

**1.0a, 1.0b and 1.0c run as one combined step** (owner, 2026-12-30). This replaces "one step = one session" of §0 for these three; all
their goals and *Done when* checks still apply.
* Three parts with one PR each: the ADR with the trial and the prototype (1.0a), the conversion with one commit per product (1.0b), the
  profiles (1.0c). After part 1 the owner approves the ADR; parts 2 and 3 then continue without waiting for the merges.
* Each branch is based on the one before, and the owner merges the PRs in order. Each PR updates this plan, §8 and the handoff, so a new
  session can continue from any of them.
* Each product is edited once: part 2 also declares what it requires, and part 3 starts to use it.
* **One deployment on the Mac for all three parts** (owner, 2026-12-30): the full suite takes over an hour, so the Mac's cluster is rebuilt once,
  from the last branch, with its databases restored from their backups, and everything is tested there together. Nothing on the old cluster has
  to be kept. **So nothing is merged before that run**, and then all PRs in order. The owner restarts the
  Mac before it, to free memory: **remind them first**.

**1.0a 🔒 ADR: central settings, product dependencies and per-product delivery** · L · R · deps: R.5 · runs before
1.1, because tenancy builds on whatever delivery model this step chooses
* **Problem 1, settings (D63):** domains, names and accounts are written into the files. On 2026-12-26 that was ~330 lines
  with kind hostnames, ~350 with `example.com` placeholders and ~190 with the placeholder AWS account `111122223333`. The
  placeholders have to go before 1.0d anyway, and nobody else can install the platform under their own domain.
* **Problem 2, dependencies:** `applicationSets.include` in `environments/kind/bootstrap/values.yaml` is a hand-kept
  brace-list of 18 tier files. It brings products up in groups, not one at a time, and dependencies are implicit. To
  deploy only kagent, you have to know that it needs Argo CD, ESO, cert-manager, Postgres (CNPG), Keycloak, Substrate, agentgateway and so
  on. Cross-tier glue (`kind-integrations`, product-owned Keycloak clients) adds hidden edges. The list also lives in
  the bootstrap Helm release, so changing it needs a `deploy-argo-cd.sh` run.
* **Goals:**
  0. **Settings:** a new installation edits one settings file and bootstraps. Nothing in this repo has to change.
  1. **kind / laptop:** deploy from scratch at any time, for demos, only the products named, and have their
     dependencies come along automatically.
  2. **dev / prod:** a more enterprise-canonical pattern. Platform components are decoupled, Argo CD manages each one
     independently (possibly onboarded one at a time), and the contracts between them are explicit.
* **Required coupling (don't design it away):** Postgres (CNPG operator, a database per app), Kafka (shared topics),
  S3 (RustFS / AWS S3), secrets (ESO), Keycloak, OpenSearch and cert-manager trust are shared by many products. That
  is what makes databases on Kubernetes interesting. The goal is coupling that is *explicit and contract-based*, not
  zero coupling.
* *Context pack:* this step, ADRs 0001/0002/0004, `infrastructure/bootstrap/README.md`,
  `environments/kind/bootstrap/values.yaml`, `environments/kind/appsets/*` (the `list` elements and waves only),
  ADDING-A-PRODUCT "GitOps delivery", §1.5–1.6, §1.18.
* *Settings: evaluate this design first* ★ (GitOps Bridge):
  * **Source:** the `global:` block of the bootstrap values on kind; on EKS, Terraform outputs. The file can live outside this
    repo, so an installation can use the platform unmodified.
  * **Transport:** metadata on Argo CD's cluster Secret. The ApplicationSets read it with a cluster generator next to their
    explicit lists and pass the values on. This amends ADR 0002: the lists stay static, some values no longer are.
  * **Use:** Helm values for the vendored charts. Kustomize has no variables, so raw manifests that contain settings become
    small Helm charts; Kustomize stays for structural differences between environments.
  * **Configurable:** domains, name prefix, AWS account and region, registry, repo URL and revision. **Fixed:** the label,
    annotation and API prefixes, event types and in-container paths. They belong to the software, not to an installation.
  * **To solve:** `cnpg-backups.sh` owns `helm.valuesObject` on the database apps, so settings must reach those another way;
    hostnames inside Kafka, SQL, JSON and properties text; charts that don't template their values.
* *Dependencies: evaluate; don't assume the answer.* First, is the pattern itself sound? Then the options:
  * Keep the include list, but add a documented dependency map and named **profiles** (e.g. `demo-kagent`,
    `full`).
  * Each product **declares its dependencies** (e.g. `requires:` in a small product manifest). A resolver computes
    the closure into the include list, and CI checks the graph (no cycles, no missing providers).
  * **Self-contained per-product ApplicationSets/Applications** with cross-product ordering. Argo CD has no native
    cross-Application dependencies, so cover the options: health gates, sync retries, RollingSync, or an ordering
    controller.
  * **Provider/consumer split:** shared services expose claims (a DB per app, a topic, a Keycloak client, a bucket,
    secrets). This ties into the 1.1 grants/claims contract and the 1.6 golden-path charts.
  * Should the include/profile selection come from Git rather than the bootstrap Helm release?
  * Should the `kind-integrations` glue move into the consuming products?
  * Should kind and dev/prod share one mechanism (e.g. profiles on kind, one Application per component in dev/prod)?
* *Output:*
  * an ADR with a mermaid dependency graph of today's tiers, the options evaluated, and a recommendation
  * the settings: the schema of the settings file, and one product converted as a trial (one with a chart, a route and a
    Keycloak client), with the same rendered output as before
  * 1.0b and 1.0c below adjusted to the decision, with 1.0d and Phase D consuming the result
  * a prototype proof: on a fresh kind cluster, deploy kagent alone, plus exactly its dependencies
* *Done when:* the ADR is approved and 1.0b and 1.0c match it.
* **Result (2026-12-30), approved by the owner the same day:** [ADR 0013](../adr/0013-installation-settings-and-product-dependencies.md). The folder
  `infrastructure/environments` is a Helm chart that the root Application renders: it fills in `${settings.…}`, adds each Application's
  sources, and deploys the named products with everything their ApplicationSets declare as `requires`. kagent is converted.

**1.0b Central settings: convert every product (Helm and Kustomize)** · L, about 3–5 sessions · R for the first product, then E ·
deps: 1.0a · **required before 1.0d**
* **This is the step that centralizes the configuration.** Product by product, in kind, dev and prod together, following the
  1.0a trial (ADR 0013):
  * a file with a domain, name prefix, registry, account or region uses `${settings.<key>}` instead. That is the same for values files,
    raw manifests and Kustomize folders; no raw manifest becomes a chart of its own
  * the ApplicationSet loses `repoURL`, `targetRevision`, `server`, `valuesRef`, `project: default` and its `templatePatch`; the chart adds them
  * the ApplicationSet gets the annotation `platform.karchistrate.dev/requires` with its direct, hard needs. Nothing uses it before 1.0c.
    Until all have it, `products: [kagent]` leaves out cert-manager, which only its needs need
* **Every need is in an earlier wave than its product** (owner, 2026-12-30). The chart fails otherwise and names both, and so does CI. That excludes
  cycles, and finds a wrong order. It finds one today, in kind, dev and prod: kafka needs monitoring's `PodMonitor` CRD, and both are in wave 2. So
  **kafka moves to wave 3**, in a commit of its own, because the render of its ApplicationSet changes.
* CI shows which Applications a PR changes (`render-apps.sh diff` against the base): one chart renders most of them, so a mistake in it reaches all.
* **Found in 1.0a, to solve here:**
  * the Keycloak operator's image is in `infrastructure/products/`, which can't have settings: a Kustomize folder with an image override
  * Kafka's Cruise Control switch edits the live Application, and each merge drops that: make it a value of the root Application, like
    `databases`
  * ConfigMap files with settings: substrate `providers.json`, spark `defaults.json`, clickhouse `lakehouse.sql`, polaris `polaris.json`
  * literals outside of Argo CD: `kind/scripts/` (`lib-hosts.sh`, `deploy-kgateway.sh`, `use-cluster.sh`, the gateway and its certificate, the
    cluster's name), Argo CD's own values, the token helpers in `scripts/`, and `sync-keycloak-realm.sh`, which reads `realm-import.yaml` itself
* **Safety: each product's rendered output on kind is identical before and after its conversion.** Compare the full render of
  every Application in the PR. The running cluster then has nothing to change. dev and prod may differ only where a
  placeholder became a setting.
* CI fails on a hard-coded domain, account ID, registry or repo URL outside the settings files, and renders everything once with
  a made-up installation. It also compares each `requires` with the CRDs, namespaces and Services that the product's manifests use.
* Docs: ADDING-A-PRODUCT.md, the bootstrap README, and QUICKSTART.md (how to use your own domain).
* **Less memory on kind** (owner, 2026-12-30; measured on the Mac: the pods use 26 of 39 GiB): a heap of 512 MiB for each Kafka broker, small heaps for
  Kafka's entity operator, one Redis for Argo CD instead of three and three proxies, one Keycloak instance instead of two. About 2.2 GiB, estimated.
  OpenSearch stays at three nodes, the databases keep their standbys, and what votes by majority stays at three. dev and prod don't change.
* *Done when:* a fresh kind cluster under a different domain and name prefix, changed only in the settings file, reaches all
  apps Synced/Healthy with sign-in working, and the 0.9a suite passes on the owner's cluster.
* **Result (2026-12-30):** [handoffs/1.0b.md](handoffs/1.0b.md).
* **Measured on the Mac (2026-12-30),** after a full run of the suites: Kafka's brokers, its entity operator, Argo CD's Redis and Keycloak use 2.6 GiB less.
* **Where the other domain is tested:** with kagent's selection on the workstation (15 GiB), and with the rendered manifests of every product, also in CI. The
  one deployment on the Mac (owner, 2026-12-30) has the owner's domain, because the suites name it. **Open:** the other nine products on a cluster under
  another domain, sign-in above all. Do it before somebody else installs all products. Since 1.2d this includes everybody who follows the quick start, because
  its domain is not the Mac's. It needs a machine with 29–40 GiB for Docker, or the Mac for one rebuild without the owner's profile.

**1.0c Product dependencies and profiles** · M–L · R · deps: 1.0a, 1.0b · 1.0d deploys one of its profiles
* Build the mechanism that 1.0a chose, so that naming a product also deploys what it needs. It comes after 1.0b because it does
  change what gets deployed.
  With ADR 0013 that is `products: [kagent]` in the settings of the bootstrap release, and profiles are named lists of products in this repo.
* `quickstart.sh` and the bootstrap take products or a profile. `tier_needs` in `quickstart.sh` goes: it says that substrate needs monitoring, which
  it doesn't, and not that kafka does.
* Dissolve `kind-integrations`: the OpenAI key goes to kagent, OpenSearch's client key to opensearch, and the Keycloak client of the RustFS
  console to keycloak.
* Switch 0.9d from `--without` to a profile.
* **The settings and the selection of dev and prod are in a private configuration repo** (owner, 2026-12-30), because this repo is public and dev's
  settings get the real AWS account. For dev and prod `deploy-argo-cd.sh` refuses a file that isn't committed, and records its repo and commit on the
  root Application; a check compares the live root Application with the file. kind stays free. Not encrypted (SOPS, Sealed Secrets): settings
  have no secrets, and nobody could read the changes. A commit there deploys nothing by itself: `deploy-argo-cd.sh` does. The repo is created in 1.0d.
* *Done when:* on a fresh kind cluster, kagent alone comes up with exactly its dependencies, and the full set still works.
* **Result (2026-12-30):** [handoffs/1.0c.md](handoffs/1.0c.md). `applicationSets.products` takes products and profiles
  (`environments/profiles.yaml`; `light` is all that needs neither Kafka nor OpenSearch). `quickstart.sh up kagent`, `up light`, and `--without` still
  works. `deploy-argo-cd.sh <env> --check` is the check of the live root Application. The fresh run has `FRESH_PRODUCTS` instead of `FRESH_WITHOUT`.

**1.0d Proof of concept on AWS EKS** · split into 1.0d1–1.0d5, five or six sessions · deps: 1.0b, 1.0c · **before 1.1** (owner,
2026-12-29; D47)
* **Goal:** the platform runs on EKS once, installed from scripts and Git only, and is then torn down. It shows whether the design
  holds on AWS (Pod Identity, EBS, load balancers, Substrate's gVisor sandboxes) before Phases 1–7 build on it.
* **One deployment, then no AWS until Phase D.** No later step updates or tests AWS. CI keeps rendering `dev`, which finds broken
  configuration but doesn't prove that it runs. Phase D repeats the bring-up with the same scripts.
* **The work is described in D.0–D.5;** this step says which part runs when, and what is different. **Not part of it:** backups of
  the dev databases (D.6, needs 1.5), workloads, the examples and promotion (D.7), and `prod`.
* **Scope:** the core first, as a profile of 1.0c: shared-infra, cert-manager, postgres, keycloak, substrate, kagent and
  agentgateway. That is exactly what `products: [kagent]` deploys in dev (1.0a), so it needs no profile. Argo CD reads the GitHub repos (no Git repo in AWS), Keycloak stays the identity provider, and secrets come from AWS
  Secrets Manager. The other tiers follow only if the core is healthy and the budget allows. Write down which ones never ran.
* **Money:** no `apply` before the budget alert has arrived as a test mail. The cluster doesn't stay up overnight unless the next
  session needs it. If it must stay up, say what it costs per day.
* *Context pack:* this step, D.0–D.5, §1.18, `environments/dev/README.md`, `terraform/README.md`, `terraform/TODO.md`, the 1.0a ADR.

| Session | Size | What | Ends with |
|---|---|---|---|
| **1.0d1** 🔒 Account | S · E, human-led | **First discuss with the owner: an existing AWS account, or a new one named `karchistrate` or similar (D65).** Then D.0, and the vCPU quota request: `terraform/TODO.md` asks for 24 + 6 vCPUs in dev, which a new account rarely has. Decide D64. **Can be done at any time**, and early is better: a quota request can take days. The settings part of D.0 waits for 1.0b. **Done (2026-12-30):** [handoffs/1.0d1.md](handoffs/1.0d1.md) | budget alert received, quota granted, `dev.karchistrate.dev` delegated |
| **1.0d2** Terraform | L · R | D.1. First the inputs that `terraform/TODO.md` lists as unfixed, the region `us-east-2`, and Graviton node groups (D48). The DNS zone exists already and has to survive `destroy`. **Done (2026-12-30):** [handoffs/1.0d2.md](handoffs/1.0d2.md) | `apply`, a node test, and a clean `destroy`, both by script |
| **1.0d3** Prerequisites | L · R | D.2–D.4: gateway, load balancer, DNS, certificates, images and gVisor assets, secrets. Also the Argo CD client secret from Secrets Manager (left over from 0.8c2). **Done (2026-12-30):** [handoffs/1.0d3.md](handoffs/1.0d3.md) | every script ran against the cluster; no `change-me-*` value is used |
| **1.0d4** Bring-up | L · R | D.5 for the core, then the other tiers. **Done for the core (2026-12-30):** [handoffs/1.0d4.md](handoffs/1.0d4.md). The other tiers never ran on EKS (owner's decision) and are in D.5 | see *Done when* |
| **1.0d5** Teardown | S · E | record the evidence (screenshots, versions, application list), `destroy`, look for leftovers, compare the cost. **Done (2026-12-30)**, in the same session and [handoff](handoffs/1.0d4.md), with the evidence as text. Open: the real cost, from 2027-01-02 on | nothing left that costs money |

* **Teardown has traps:** most products in dev keep their volumes (`reclaimPolicy: Retain`), so their EBS disks outlive the cluster.
  Load balancers and DNS records belong to controllers in the cluster, so delete those objects before `terraform destroy`. Also look
  for elastic IPs, snapshots, log groups, and secrets and keys that are only scheduled for deletion. Look at the bill again after
  two days.
* *Done when:*
  * the core's applications are Synced/Healthy on EKS, installed by scripts and Git without a manual fix that isn't in either
  * sign-in with Keycloak works on Argo CD and kagent at `*.dev.karchistrate.dev` with a trusted certificate
  * an agent answers from a Substrate sandbox. dev's RAG agent needs OpenSearch, so the core uses a small one like `01-hello-agent`
  * the teardown is checked, the actual cost is in the handoff (now: in the private configuration repo, because this one is public), and what didn't port is fixed or listed in Phase D
  * the README says what was proven on EKS, and nothing more

**1.1 🔒 ADR: tenancy & delivery contract** · M · R · deps: 1.0a, 1.0b; after 1.0d (owner's order), whose findings
it takes into account
* *Context pack:* this plan §1.5–1.6, `ADDING-A-PRODUCT.md` (sections: ApplicationSet path, Scoped tenant AppProject,
  Application-owned identity clients, Jaeger "shipping into a namespace"), `bootstrap/templates/*`, AUTH.md §9.
* *Output:*
  * ADR plus the `tenant.yaml` JSON Schema: grants for namespaces (prefix), quotas, Kafka prefix/ACL ops, OpenSearch
    index pattern, Keycloak client prefix and allowed realm roles, buckets, egress origins, gateway hostnames, autonomy
    ceiling, environments
  * the namespace convention (D10)
  * the impersonation model
  * the contract versioning scheme
* *Result (2026-12-31, accepted by the owner):* [ADR 0014](../adr/0014-workload-tenancy-and-delivery-contract.md), the schema with examples in `infrastructure/schemas/v1alpha1/`, and
  `scripts/staging/check-tenants.py` in CI. The trial ran on a throwaway kind cluster. [Handoff](handoffs/1.1.md).

**1.2 Argo CD tenancy plumbing** · M · E · deps: 1.1 · split into 1.2a and 1.2b, each a build session, and 1.2c, one verify session on the Mac for both (owner, 2026-12-31).
The pull requests of 1.2a and 1.2b were to be merged after 1.2c, because the Mac follows `main`. The owner then had them merged first, and 1.2c ran from `main`. 1.2b builds on the branch of 1.2a.

**1.2a Impersonation, the `platform-tenant` chart and the deploy script** · M · E · deps: 1.1
* *Changed by 1.1:* no `tenants/` here, no `kind-tenants.yaml`, no include list, and no matrix over the tenant files (§1.5).
* Enable sync impersonation in the Argo CD values, **after** every existing AppProject maps `*` to `argocd-application-controller`. Otherwise nothing of the platform
  syncs any more. CI checks that each project has a mapping.
* Add the `platform-tenant` chart with its two parts, *base* and *delivery*, the project `tenancy`, and the template in the root chart that renders them.
* `deploy-argo-cd.sh`: validate the tenant documents with `check-tenants.py`, put them into the root Application's values, record repo and commit, compare them with `--check`,
  and name grants without a product, and tenants or namespaces without a document.
* The tenant's ApplicationSet has `applicationsSync: create-update` and `preserveResourcesOnDeletion: true`. Its Applications have `FailOnSharedResource=true`, so that two of them can't
  fight over one object in a shared namespace (a second line behind the policies of 1.3). No right to `deletecollection`.
* A private tenant repo: a repository Secret with `project: tenant-<name>`, from the platform's secrets and never from the document. The deploy script names a repo that it can't read.
  The dummy tenant comes from a private repo, so that this path is tested.
* The names in the documents of an installation can collide with a new product of the platform: the deploy script checks it, because CI here can't.
* Create a dummy tenant to prove a tenant Application can't write outside its namespaces (negative tests), as a script that every Argo CD upgrade repeats,
  because impersonation is beta. **No real tenant before 1.3.**
* Set `spec.project` in the ApplicationSet's template, not in the `templatePatch`, where Argo CD ignores it. Found in 1.1: six of Keycloak's applications in each environment
  run in the privileged project instead of `keycloak-tenant`. Correct ADDING-A-PRODUCT.md with it.
* *Result:* built and proven on a throwaway kind cluster with `products: [keycloak]`, see [handoffs/1.2a.md](handoffs/1.2a.md). `scripts/staging/tenancy-test.sh` has the negative tests.

**1.2b Lists from `runs`, the cleanup script and prod only from `main`** · M · E · deps: 1.2a
* Fill kagent's watch list, Substrate's policies, Strimzi's and Spark's lists from `runs` in the document, and create the `WorkerPool` of each agent namespace.
* **A script that cleans up a unit, a namespace or a tenant:** it shows what it will delete, asks, and keeps the order of ADR 0014 (the tenant's account last, because Argo CD deletes with it).
* `deploy-argo-cd.sh` takes tenant documents, and everything for prod, only from `main` of the configuration repo. Today any committed file will do, so the ruleset there could be bypassed.
  That repo also gets a CI check of its tenant documents with `check-tenants.py`, as a required check.
* *Result:* built; what needs kagent, Kafka or Spark was proven by rendering only, and ran in 1.2c. See [handoffs/1.2b.md](handoffs/1.2b.md).

**1.2c Verify 1.2a and 1.2b on the Mac** · S · E · deps: 1.2a, 1.2b · one deployment and one full run for both
* Move the running cluster of the Mac to the branch with the commands of the 1.2a handoff: every application stays Synced and Healthy, and no pod outside of `argocd` is replaced.
* `scripts/staging/tenancy-test.sh run` there, with all products. 1.2b adds to the script what the workstation can't run: a grant for Kafka, and an agent namespace with its `WorkerPool`.
* Then the owner merges both pull requests, and `deploy-argo-cd.sh kind` runs once more from `main`: a merge alone doesn't turn impersonation on.
* *Result:* passed, from `main`. ADR 0014 is corrected in three places. See [handoffs/1.2c.md](handoffs/1.2c.md).

**1.2d A kind installation for anybody, with a private file for what differs** · M · E · deps: 1.0b, 1.2c
* **Why:** the defaults for kind had the owner's domain and options, so a stranger's cluster used names that lead to the owner's network, and the owner's values
  were in a public repo.
* `environments/kind/settings.yaml` works for anybody, with the domain `kind.karchistrate.test`. What was the owner's is an option now: ports on other
  addresses (`KIND_LISTEN_ADDRESS`), Let's Encrypt and Cloudflare (`KIND_PUBLIC_TLS=1`; a token alone does nothing any more).
* On kind, `SETTINGS_FILE` is laid over the defaults, in one place (`scripts/lib/settings.sh`). dev and prod stay as they were (ADR 0013, decision 1).
* The owner's file is `kind/settings.yaml` in karchistrate-configuration, and the owner profile in devenv exports it.
* The examples in karchistrate-workloads have no domain: they take it from the platform that is deployed. Their CI fails on a literal one.
* *Merge order:* karchistrate-configuration, devenv, karchistrate-workloads, karchistrate-platform. See the handoff.
* *Done when:* the quick start works without tokens, profile or file, and the Mac's manifests are the same as before. See [handoffs/1.2d.md](handoffs/1.2d.md).

**1.2e Claude as the default model, and the AI models as settings** · M · E · deps: 1.2d
* **Why:** every agent used `gpt-5.5`, written into the manifests of kind. To change the model or the provider, somebody had to edit the public repo.
* `global.settings.models` has the default provider (Claude) and one model for each provider. The defaults are in `environments/values.yaml`, for every environment
  ([ADR 0013](../adr/0013-installation-settings-and-product-dependencies.md), decision 11).
* `default-model-config` and the new `shared-default` follow the default provider; `shared-anthropic` is new, and `shared-openai` is now in dev and prod too.
* A merge alone moves a running cluster to Claude. Without the Claude key nothing becomes Degraded, but the agents on the default don't answer.
* OpenSearch and agentgateway's route stay on OpenAI. Routes, fallback and budgets for each provider are step 3.1.
* *Merge order:* karchistrate-platform, karchistrate-configuration, karchistrate-workloads.
* *Done when:* an agent answers with Claude, and the provider changes with the settings alone. See [handoffs/1.2e.md](handoffs/1.2e.md).

**1.3 Guardrail policies (VAP/MAP)** · M · R · deps: 1.2, D11 · split into 1.3a and 1.3b, each a build session, and 1.3c, one verify session on the Mac (owner, 2026-12-31).
**No real tenant before all of 1.3 is verified.** D11 is decided: Kubernetes' own policies, a MutatingAdmissionPolicy only where it is really needed, and the `kyverno` CLI only for tests.

**1.3a The policies for tenants, their tests and the contract** · L · R · deps: 1.2, D11
* Policies:
  * claims within grants (KafkaTopic/KafkaUser names and ACLs, KeycloakOIDCClient prefix/redirects/roles annotation,
    HTTPRoute hostnames/parents)
  * pod security baseline
  * allowed image registries
  * required labels
  * **protected-delete** for CNPG/backup kinds
  * `NetworkPolicy` egress of tenants within their grant (a tenant can add an allowing policy to the baseline; hostnames can't be checked there, only the internet or not)
* Pod security: agent namespaces have worker pods that no Pod Security level allows. 1.2 gives the tenant no right to create pods there. A policy could allow harmless ones.
* Then the first tag, `contract-v1alpha1.1`. From then on CI validates the examples of the last tag with the new schema. 1.3a prepares it; the tag itself comes after 1.3c.
* Parameters come from the tenant grants (`paramKind`; 1.1 found that writing them into the policy is safer, see the next point).
* **Shared namespaces (`kafka`, `keycloak`), from the trial of 1.1:** check CREATE, UPDATE and DELETE, the old and the new object, and the name that counts (`spec.topicName` of a `KafkaTopic`).
  Refuse an account without a grant. A missing grants object must not stop the platform's own objects. `matchConditions` belong to the policy; a binding has none.
* CI: run the `kyverno` CLI against VAPs offline. Then verify live with allowed and denied fixtures.
* *Result:* 12 policies per tenant, from the chart `platform-tenant`, see [handoffs/1.3a.md](handoffs/1.3a.md) and [TENANTS.md](../../infrastructure/TENANTS.md). Grants are written into them, not read with `paramKind`. Only the owner can confirm the deletion of a database.
  New optional grant `images.repositories`. Not covered yet: Kafka, kagent and Spark with the products themselves (1.3c).

**1.3b The approval gate as a part of the platform** · M · R · deps: 1.3a
* Policies:
  * the approval gate of ADR 0011 as a part of the platform, not of one example
* *Result:* the optional field `gate` of a namespace in a tenant's document, three policies per gate, and one approver account for all gates, see [handoffs/1.3b.md](handoffs/1.3b.md),
  [ADR 0011](../adr/0011-approval-gates-for-application-workflows.md#gates-of-tenants-step-13b) and [TENANTS.md](../../infrastructure/TENANTS.md#an-approval-gate).

**1.3c Verify 1.3a and 1.3b on the Mac** · S · E · deps: 1.3a, 1.3b · one deployment and one full run, together with 1.2d and 1.2e
* `scripts/staging/tenancy-test.sh run` with all products, and `verify-all.sh --quick` in karchistrate-workloads. Then the tag `contract-v1alpha1.1`.
* The AppProject `tenancy` changed in the bootstrap chart, so `deploy-argo-cd.sh kind` runs before the first tenant. The approver's role gets into the realm with `sync-keycloak-realm.sh kind`.
* *Result:* everything passed, see [handoffs/1.3c.md](handoffs/1.3c.md). On kind, nothing of 1.3 stands in the way of a real tenant any more.

**1.4a De-imperative Keycloak for tenants** · M · R · deps: 1.1
* Run keycloak-config-cli as a PostSync step (AUTH.md backlog), or a tiny reconciler, so tenant service-account roles
  and the device grant need no script. Set `no-delete` for product-owned clients.
* Also for a tenant (1.1): realm roles and groups of its own (not for approvers: 1.3b has one role for all gates), and the secret of its client, which has to be in the namespace `keycloak`.
* *Result:* a small reconciler, not keycloak-config-cli (owner). The operator grants the service accounts' roles itself: that the field is read-only was wrong. A tenant's roles, groups
  and client secrets are in its document. See [handoffs/1.4a.md](handoffs/1.4a.md), [ADR 0015](../adr/0015-keycloak-realm-reconciler.md) and [TENANTS.md](../../infrastructure/TENANTS.md#keycloak-for-a-tenant).

**1.4b Shared services for tenants: network access and Kafka's CA** · M · R · deps: 1.1 · split off from the data grants (1.4c) by the owner, 2027-01-01
* **Decided (owner, 2027-01-01):** access by a label that only the platform sets on a namespace, not by generated lists; Kafka's CA as a trust bundle; smaller Roles for External Secrets.
  [OPERATORS-MANUAL.md, section H](../OPERATORS-MANUAL.md#h-the-network) explains why.
* Move to labels that the tenant chart sets: the Jaeger OTLP NetworkPolicy, Kafka's `networkPolicyPeers`, the network policies of RustFS, Polaris and ClickHouse, and the trust-bundle labels. Look at the gateways' `allowedRoutes: All` too:
  the policies already limit a tenant's hostnames, so say whether a label adds anything.
* **Prometheus has no sign-in,** so a label for a whole namespace would show a tenant everybody's metrics. It keeps its one named pod, or gets something better.
* **Agreed with the owner (2027-01-01):** an optional list `access` for each namespace in the document, with `clickhouse`, `kafka`, `polaris` and `traces`, so that only what needs Kafka can reach Kafka. `runs: [kafkaConnect]` brings the access to Kafka,
  and a bucket the access to buckets. An approval gate and a namespace with agents get none: agents connect from Substrate's namespace, so a label on their own would do nothing.
* Kafka's CA (only the public certificate) as a ConfigMap in the namespaces with access to Kafka.
* Narrow every Role for External Secrets that may `list` or `watch` all Secrets of its namespace, in kind, dev and prod: 2.8 needs only `get` on the named ones (tried in 1.4a).
* Example 11 and the other application namespaces of ADR 0010 have to work as before. Amend that ADR: it had refused labels, because an application could have set them itself.
* `tenancy-test.sh` proves both directions: a namespace with the label gets through, one without doesn't, and the tenant can't set it. Nothing of a tenant's name is left in a product's file.
* Spike: kagent and substrate in tenant namespaces (watch scope, Harness/WorkerPool per namespace vs. shared, atespace
  = namespace).
  * *E.0 findings (2026-12-19):* kagent's controller watches only `global.watchNamespaces` (`kagent-system`, `kagent`
    in `environments/<env>/kagent/values.yaml`; the same list drives its per-namespace Roles), with no wildcard or
    label selector. Agent → Harness → WorkerPool references are namespace-local (CRD docs), so a tenant namespace
    needs its own Harness and WorkerPool, which means a gVisor worker pod per namespace unless upstream adds
    cross-namespace refs. Gateways: `platform-gateway` and `agentgateway` both use `allowedRoutes: All`, so tenant
    HTTPRoutes already attach; the selector work is the allow-list side only. Atespace = namespace was not tested.
  * *Pulled forward to E.1a ([ADR 0008](../adr/0008-kagent-agents-in-application-namespaces.md)):* explicit agent
    namespaces (platform-created, watch list, Substrate credential grant), plus a Harness and WorkerPool per
    namespace. 1.4b generates those three entries from tenant grants and can take upstream label-selector watching
    if kagent adds it.
  * *State on 2027-01-01:* since 1.2b, `runs` in the document fills the lists of kagent, Substrate, Strimzi and Spark, and each agent namespace gets a `WorkerPool`. Only look whether kagent can watch by label now.
    It can't: 1.1.1 and its `main` have only the list `watchNamespaces`.
* *Result:* done, and verified on the Mac (2027-01-01): see [handoffs/1.4b.md](handoffs/1.4b.md), [TENANTS.md](../../infrastructure/TENANTS.md#shared-services) and the amendment of
  [ADR 0010](../adr/0010-data-plane-grants-for-application-namespaces.md). The gateways keep `allowedRoutes: All`: the policies check every route of a tenant, and a label would add nothing.

**1.4c Data grants for tenants** · L · R (**xhigh**: its fields are hard to change later, and it writes rights into five products) · deps: 1.4b · split by the owner on 2027-01-01: secrets are 1.4d
* **Decided (owner, 2027-01-01),** with the reasons in [ADR 0017](../adr/0017-data-grants-for-tenants.md):
  * Polaris: a catalog for each tenant, not a namespace in the shared one
  * People: through Grafana, with an organization for each tenant. One role of the tenant is enough for the sign-in and the data. No sign-in to Polaris for people yet
  * The new optional fields `opensearch.readWrite`/`read`, `polaris.catalogs`, `clickhouse.databases` and `grafana.roles`; `buckets` starts to work on kind
  * Only names with the tenant's prefix and the rights `read` and `readWrite`, no SQL and no names of Polaris roles
  * A grant that is taken out is revoked, and no data is deleted
* `tenancy-test.sh`: each grant works for its own tenant, is refused for the other one, and is gone after it is taken out of the document. What `v1alpha1.3` allows stays allowed.
* **Moved:** ClickHouse reading a tenant's topics by itself, with the tenant's prefix in the consumer group → E.9. Buckets of tenants on EKS (Terraform, Pod Identity) → Phase D.
* *Result:* done, and verified on the Mac together with 1.4d (2027-01-01): see [handoffs/1.4c.md](handoffs/1.4c.md). One contract `v1alpha1.4` for both.

**1.4d Secrets for tenants** · M · R (**xhigh**: its field is hard to change later) · deps: 1.4c (the same contract, and its branch)
* **Decided (owner, 2027-01-01):** the document says which namespace gets which secret, `secrets: [{name: github, namespaces: [wl-platform-mcp]}]`, and the platform makes the copies, as for `clientSecrets`. A tenant still can't write an
  `ExternalSecret`: one could name other stores and generators, and each would need a policy. Explained in OPERATORS-MANUAL.md, [section G](../OPERATORS-MANUAL.md#g-secrets).
* **Where the values are:** on kind a *vault namespace* for each tenant, on EKS a path in Secrets Manager. Only the operator of the installation writes them.
* **`conditions` on the store `aws-secrets-manager`, before any tenant is on EKS:** today an `ExternalSecret` in any namespace could read every secret of the platform.
* `clean-tenant.sh` and the snapshot of the local vaults know about the vault namespace.
* **No person in the public repo:** `15-people.sql` of ClickHouse has a personal SQL user in all three environments, so every installation gets it. People belong to the operator: into the settings or a script.
* `tenancy-test.sh`: a secret is in the namespaces that the document lists and in no other, and is gone after it is taken out.
* *Done when:* the verify session of 1.4c and 1.4d has passed on the Mac. Then both are merged, and the tag `contract-v1alpha1.4` is set.
* *Result:* done, and verified on the Mac together with 1.4c (2027-01-01): see [handoffs/1.4d.md](handoffs/1.4d.md) and [ADR 0018](../adr/0018-secrets-for-tenants.md). People went into the settings of an installation.

**1.5 CNPG backups GitOps-native for any DB** · split into 1.5a (design) and 1.5b (build) by the owner, 2027-01-01 · deps: 1.1
* **Goal:** replace the hardcoded list and host-storage detection in `cnpg-backups.sh` with a design that works for tenant clusters.

**1.5a 🔒 ADR: who chooses the archive of a database, and how it is restored** · M · R · deps: 1.1 · ran next to 1.4c
* Compare a generation recorded in Git, a MAP-assigned `serverName` and a small Rust controller, for backup, restore to a point in time, switchover, deleting a tenant, a rebuilt kind cluster and EKS. Try what is uncertain
  on a throwaway kind cluster. Only docs.
* *Result:* [ADR 0016](../adr/0016-database-backups-and-restores-from-git.md), accepted by the owner on 2027-01-01 with all six decisions as proposed, and [handoffs/1.5a.md](handoffs/1.5a.md). The generation is the name of the `Cluster` in Git (`orders-g1`,
  `orders-g2`), and a restored database starts next to the old one. A mutating policy can't make a unique name for a database, and hides that a rebuilt cluster has lost its data.

**1.5b Build it** · L · R · deps: 1.5a, 1.4c (the grants for buckets), 1.4d (where a tenant's password comes from) · a build and a verify session (§0, item 8)
* **Policies** (`platform-tenant`): the archive of an existing database can't change, and `cnpg.io/skipEmptyWalArchiveCheck` is refused. With cases in `tenancy-test/policies/`, and a new version of the contract.
* **Visible failures:** the health rule for databases in the bootstrap chart makes a tenant's database *Degraded* when its archiving fails, unless it is fenced. Not the platform's own: there it would stop the rollout, so an alert is better. A check also finds databases
  without any backup, which report that archiving works.
* **An example in Git of a tenant's database** with its fixed Service, ServiceAccount, certificate and `ObjectStore`, and the three pull requests of a restore. Step 1.6 makes the chart `platform-db` of it, with these defaults: backups on, data
  checksums (on by default in PostgreSQL 18), prune and delete protection.
* **Prove the switchover with Argo CD** (owner, 2027-01-01), which the trial of 1.5a didn't have. The fenced old database has to be *Healthy*, so that the sync goes on to the Service without waiting. Also try the switch away from a database whose
  archiving fails, and a later sync while the old one sleeps (*Suspended*, so it belongs into the last wave). ADR 0016 has the order and why.
* **A check for names that were used before:** it names every database in a tenant's repo that already has a folder in its bucket, before the tenant is deployed on a new or rebuilt cluster. D.6 uses it on EKS.
* **The ServiceAccount of a database is only for the database.** Look at whether a policy can enforce it, and not only the default of the charts (1.6).
* **The restore drill,** scheduled, as an Argo workflow: the newest backup into a throwaway database that archives nothing, a query, a result, and the deletion. The policy for deletions has to allow exactly this one without the owner.
* **Cleaning up an old generation:** a command that shows the folder in the bucket, asks for its name and deletes it, but only when the new generation covers the retention time.
* **`cnpg-backups.sh`** stays for the platform's own databases on kind. Its header says so and why. dev and prod get theirs in D.6, from the configuration repo.
* Docs: TENANTS.md (restore, switch, and what a rebuilt cluster means) and OPERATORS-MANUAL.md.
* *Done when:* a tenant DB can be backed up, PITR-restored into a new generation, and switched over through pull requests, with no laptop script; the drill has run on its schedule; and with Argo CD, a rebuilt cluster shows
  that the database isn't the old one.
* *Result:* done, and verified on the Mac with all products (2027-01-02): see [handoffs/1.5b.md](handoffs/1.5b.md) and "As built" in [ADR 0016](../adr/0016-database-backups-and-restores-from-git.md). Contract `v1alpha1.5`. Not on EKS (D.6).

**1.6 Golden-path charts v1** · L · E (R for review) · deps: 1.0b, 1.2–1.5, E.1–E.4
* The charts take domains and names from the central settings (1.0b) from the start.
* **Harvested from the Phase E examples:** their manifests become chart templates, and their `verify.sh` checks become
  chart tests.
* **A program never runs with the ServiceAccount of its database** (owner, 2027-01-01): whoever has that one can delete the backups in the bucket ([ADR 0016](../adr/0016-database-backups-and-restores-from-git.md)). `platform-app` and `platform-mcp` give each
  program an account of its own, and only `platform-db` uses the one with access to the bucket. A chart test checks it. A policy refuses it too, when the tenant's document has the account in `buckets[].databases` (1.5b).
* **`platform-db` starts from [`infrastructure/examples/tenant-database/`](../../infrastructure/examples/tenant-database/README.md)** (1.5b): the waves, the fixed objects and the drill are proven there with Argo CD. Each pull request of a restore should become one
  or two values, like `generations: [{name: g1, stopped: true}, {name: g2, from: g1, targetTime: …}]` and `inUse: g2`. `database-test.sh` then tests the chart instead of the example.
* `platform-app`: Deployment/Service, HTTPRoute, KeycloakOIDCClient + ESO, CNPG via `platform-db`, KafkaTopic/User,
  OpenSearch index/ISM via a tenant-scoped config Job, ServiceMonitor (capability-guarded), OTLP env, NetworkPolicies.
* `platform-agent`: Agent, RemoteMCPServers, EgressPolicy, AgentgatewayPolicy.
* `platform-mcp`: Deployment, agentgateway route/backend, tool allow-list, actor JWT.
* Publish to GHCR OCI. Add chainsaw tests on an ephemeral kind in CI.
* *Result:* built and tested on throwaway kind clusters, see [handoffs/1.6.md](handoffs/1.6.md), the charts' [README](../../infrastructure/charts/golden-path/README.md) and [ADR 0019](../adr/0019-golden-path-charts.md) (accepted). Contract `v1alpha1.6`. Nothing is published yet. The verify session on the Mac is next.

**1.7 Docs: `ADDING-A-TENANT.md` with the runbook for removing one, AUTH/IDENTITIES updates** · S · E · deps: 1.6
* *Result:* [ADDING-A-TENANT.md](../../infrastructure/ADDING-A-TENANT.md), only docs. It describes tokens as they work before 1.8, which has to update its section *Tokens, as they work today*, and with it AUTH.md §4.14 and §7.
* **Found on the way:** ClickHouse's backups of a removed tenant's databases stay without an end, because the daily job only looks at databases that exist, and `clean-tenant.sh` doesn't say so. The runbook has the command. Better is that the script names them.

**1.8 Tokens only for the service they are meant for, with standard token exchange (RFC 8693)** · L · R · deps: 1.7 · then run **E.9** (examples onto tenancy) (owner, 2027-01-02)
* **Why:** a service has to refuse a token that doesn't name it as the audience ([RFC 9068](https://www.rfc-editor.org/rfc/rfc9068), section 4), and MCP [forbids passing a token on](https://modelcontextprotocol.io/specification/latest/basic/security_best_practices).
  Today agentgateway, OpenSearch and Polaris don't check the audience, and some agents pass on the person's own token ([IDENTITIES.md §7.6](../../infrastructure/IDENTITIES.md#user-token-passthrough-is-not-oauth-obo)). `platform-app` with `callers: jwt` and `platform-mcp` check it already.
* **Before the first real tenant:** the client scope `microprofile-jwt` carries all the platform's roles, and a tenant's client can ask for it. A tenant's app that a platform admin signs in to could then hold a token that OpenSearch takes as an admin's, if the tenant has network access to it. This is read from
  the configuration, **not tried**.
* **In this order,** because refusing tokens first would break sign-ins and agents that work:
  1. **Try both on a throwaway cluster:** the tenant's case above, and standard exchange with `examples/03-per-user-tools` or the agent `opensearch-obo-agent`. Keycloak supports it fully, and agentgateway 1.7.0 has the fields (`oauthTokenExchange` in an `AgentgatewayPolicy`), but nobody here has tried them.
     Also: what happens when Keycloak is down, or the person's token is old?
  2. **Keep the platform's roles out of tenants' tokens,** for example with scopes of their own. This may be the quickest protection.
  3. **List who calls which service,** and give each caller a token with the right audience.
  4. **Exchange the token** wherever a person's token is passed on today.
  5. **Then the services refuse every other token:** agentgateway, OpenSearch and Polaris.
* An ADR records the decision, and IDENTITIES.md, AUTH.md and TENANTS.md follow. Split the step as §0 says if it grows too large: 1 and 2 first.
* Not part of it: a token that also names the agent (6.5).
* *Done when:* tests show that each of the three services refuses a token for another audience, that a tenant's app can't get a token with a role of the platform, and that a person still gets their own rights through an agent, and somebody without the role doesn't.
* *Result:* built and tested on throwaway kind clusters, see [handoffs/1.8.md](handoffs/1.8.md) and [ADR 0020](../adr/0020-tokens-only-for-their-service.md) (accepted). The tenant's case was real, and for Polaris and Spark Connect without any network access. So Spark Connect is the fourth service. The verify session on the Mac is next.

### Phase 2: Workloads repo and golden-path proof (done manually before automating)
**2.1 Complete karchistrate-workloads CI** (the skeleton already exists from E.0) · M · E · deps: 1.6
* Toolchains (Cargo workspace, `go.work`, uv), justfile.
* CI: path-filtered lint/test/build; image build → **cosign keyless sign + SBOM (syft) + provenance** → GHCR; run the
  compiler and fail if `deploy/generated/` is stale (D32); policy check against the pinned contract.

**2.2 🔒 Register tenant `workloads`** (in the owner's configuration repo, which has a ruleset since 1.1; its prefix `wl` still has to be confirmed by the owner) · S · E · deps: 2.1, 1.3 · *Done when:* Argo CD discovers units and the deny tests pass.

**2.3 Reference app `ledger` (financial-services flavored)** · L · R+E (pair with you) · deps: 2.2
* A Rust/axum service plus a small UI:
  * owns a CNPG DB
  * emits `wl.ledger.transactions.v1`
  * indexes into OpenSearch `wl-ledger-*`
  * Keycloak SSO (UI) and M2M (API)
  * kgateway route, traces, metrics, backups, a restore drill
* This becomes the template agents copy.

**2.4 Preview environments** · M · R · deps: 2.3, D17
* Argo CD **pull-request generator** → `<unit>-pr-<n>` namespaces on kind, with TTL, quotas and cleanup.
* GitHub event ingress decision: polling first, then a tunnel.
* The platform creates namespaces from a list (ADR 0014), so this step has to add short-lived ones within a prefix and a limit.

**2.5 Deterministic scaffolder + unit templates** · M · E · deps: 2.3
* `tools/scaffold` turns an `AppSpec` into a new unit (the default) or repo (the exception, D20). No LLM. This is the
  Planner→Coder hand-off tool. Its templates are harvested from the examples and the `ledger` app.

### Phase 3: LLM access and model routing
**3.1 agentgateway LLM routes for all providers** · M · E · deps: Phase 1
* OpenAI and Anthropic keys via ESO, in every environment. *Done for kagent in 1.2e:* both keys are in its vault, and the agents call the providers
  directly through the ModelConfigs `shared-default`, `shared-anthropic` and `shared-openai`. Here these three get the gateway's address, so no agent changes. The
  model names stay settings (`models.*`), and agentgateway needs an ExternalSecret for the Claude key.
* Check first which kagent version is deployed: 1.0.0 drops Claude's thinking blocks (kagent-dev/kagent#4111), and a gateway must send them on unchanged.
* **Optional, EKS: AWS Bedrock** (Pod Identity, no keys) as an alternative provider for the same profiles (D35).
* **Optional, kind: Ollama (self-hosted custom LLM).** Run it natively on macOS, not in kind: the Docker VM has no Metal
  GPU access, so in-cluster Ollama would be CPU-only. agentgateway routes to the host (`host.docker.internal:11434`,
  or the Mac mini's LAN IP from the MacBook). The 128 GB MacBook can serve large quantized models. Use them where
  they're good enough (triage, summaries, eval judging) to save budget.
* **Copilot is not an agentgateway route.** The Copilot harness talks to GitHub's Copilot API directly through
  Substrate egress (token injected there). Its spend is governed by the Copilot premium-request limit, not
  agentgateway budgets.
* Per-actor **token budgets and rate limits**, usage metrics, a Grafana cost dashboard, and GenAI traces without
  payloads.
* **$1,000/month budget (D29), starting allocation:**

  | Bucket | $/month | Enforced by |
  |---|---|---|
  | Copilot (seat + premium requests used by the in-cluster harness) | ~60 | GitHub billing + premium-request spending limit |
  | Agentic SDLC runs (plan, code, review, verify) | 550 | agentgateway per-actor budgets + charter `usdPerRun`/`usdPerDay` |
  | Ambient/SRE agents | 100 | same |
  | Evals and red-team suites | 150 | same, on scheduled runs |
  | Experiments / headroom | ~140 | same |
  * Alerts at 50/80/100 % (Prometheus on agentgateway usage metrics → HITL hub). At 100 %, a hard stop on
    autonomous triggers; human-initiated runs stay allowed.
  * Backstop caps at the providers: OpenAI project budget, Anthropic workspace spend limit, AWS Budgets for Bedrock
    (if used), and a Copilot premium-request spending limit.
  * Keep a price table (USD per 1M input/output tokens per model) in `models/model-policy.yaml`, so token budgets
    convert to dollars.

**3.2 ModelPolicy schema + compiler (part of the charter tool)** · M · E · deps: 3.1, 5.1 (schema only)
* Define `ModelPolicy` in the `ae-contract` crate and generate its JSON Schema (§1.16). Per-environment overrides
  compile to different `ModelConfig`/Harness choices per env overlay (Copilot harness on kind, optional Ollama on
  kind, optional Bedrock in EKS).

**3.3 🔒 Spike: Copilot SDK in the cluster** · M · R · deps: 3.1, E.1
* *Context pack:* this plan §1.11 and §1.11a; kagent `docs/architecture/{configuration-and-compilation,process-configuration,
  runtime-and-lifecycle,credential-injection,human-in-the-loop,telemetry-contract}.md`; `proto/kagent/config/v1/adk.proto`;
  the Copilot SDK Rust README.
* *Questions to answer (each one gets a yes/no and evidence):*
  1. Does the `copilot-sdk` crate (bundled runtime) start inside a Substrate gVisor sandbox, on amd64 **and** arm64?
  2. Does the Copilot runtime honour the egress trust bundle (CA environment variables), and authenticate with a
     **placeholder** token that Substrate's egress gateway replaces with your Copilot token?
  3. Does BYOK mode work through agentgateway for Anthropic/OpenAI (the EKS mode)?
  4. Is kagent's BYO contract implementable from its docs and protos: bootstrap bundle, A2A gRPC :80, `/readyz` :8081?
     Is a reference BYO image available, and how often has the contract changed recently?
  5. Can SDK permission requests map cleanly to A2A input-required/approval flows?
  6. Do MCP tools from the bundle map cleanly to SDK tool definitions?
* *Method:* a minimal adapter (bootstrap fetch, `/readyz`, an echo turn through the SDK) as a throwaway branch of
  `examples/12-copilot-harness`.
* *Output:* an ADR with a go/no-go for 3.4, a measured size estimate, and the list of contract points that need
  conformance tests.

**3.4 Copilot BYO harness (Rust adapter)** · L · R · deps: 3.3 go
* Implement every row of the §1.11a contract table in `karchistrate-workloads/harnesses/copilot/`.
* Image pinned by digest (amd64 + arm64); a `Harness` (`byo`) plus an example Agent.
* **Conformance tests** against a real kagent on kind: bootstrap, readiness, an A2A turn, an MCP tool call, an
  approval round-trip, suspend/resume with the workspace preserved, telemetry attributes, no secret in the sandbox.
* Two auth modes: Copilot subscription (kind) and BYOK via agentgateway (dev/prod).
* Add a "BYO harness" row to UPGRADING.md: re-run the conformance tests on every kagent or copilot-sdk upgrade.
* Ship it as `examples/12-copilot-harness`. Consider proposing it upstream.

### Phase 4: Event backbone
**4.1 🔒 ADR: event contracts** · M · R
* CloudEvents mode, topic naming, keys and partitions, retention, DLQ, audit topic, schema location (D16), trace
  propagation, idempotency, PII rules.

**4.2 Platform → Kafka bridges** · M · E · deps: 4.1
* Alertmanager, Kubernetes events, Argo CD notifications, and GitHub (via ingress) → Kafka, using Argo Events
  (webhook EventSource + Kafka trigger).

**4.3 Rust shared crates** · M · E · deps: 4.1 · `ae-events`, `ae-auth`, `ae-mcp`, `ae-testkit`

**4.4 `agent-waker` service** · L · R · deps: 4.3, 5.1
* Bindings from `systems/*/bindings.yaml`: CEL filter → A2A agent or WorkflowTemplate.
* Idempotency store (Postgres), concurrency limits, budget pre-check, DLQ.
* Its identity: an M2M client allowed to invoke specific agents only, enforced by agentgateway CEL on the A2A route
  (this works around kagent's `NoopAuthorizer`).

### Phase 5: Governance and HITL core
**5.1 🔒 ADR + schemas: AgentCharter, McpManifest, autonomy levels, side-effect taxonomy** · M · R
* Create the `ae-contract` crate (Rust types → JSON Schema via `schemars`) for `Tenant`, `AgentCharter`, `McpManifest`,
  `ModelPolicy` and `AppSpec` under `config.autonomous.karchistrate.dev/v1alpha1`.
* Publish the schemas to `karchistrate-platform/infrastructure/schemas/v1alpha1/`. **No CRDs** (D31, §1.16).
* Record the "every LLM-driven agent is a kagent Agent on Substrate" invariant (§1.17).

**5.2 Charter compiler (Rust CLI)** · L · R · deps: 5.1, 1.6
* Generates the kagent, Substrate and agentgateway objects, budgets, and the registry entry. The output is committed
  under `deploy/generated/` (D32).
* Runs the trifecta risk check. Runs as a CI gate.
* Rulesets make charter and grant changes non-auto-mergeable.

**5.3 HITL hub v1 (Rust)** · L · R · deps: 4.3
* Notifications, approvals (request, decide, expire, signed decision record), threads, audit to Kafka and Postgres.
* An approval web page behind Keycloak SSO (you must log in to approve). Owner requirements (2026-12-24, from E.8):
  * It shows the whole request and two large buttons, **Approve** and **Reject**. Nothing is preselected.
  * Approvers use their own Keycloak account. The alert has only the link, never credentials.
* Adapters: **ntfy** and **email** (Mailpit on kind).
* Before the hub sends real email from `karchistrate.dev` (SES in AWS, or any relay): update SPF to include the sender,
  publish its DKIM records, and only then rely on DMARC `p=reject`. Otherwise receivers bounce the hub's own mail.
* `hitl-mcp` façade.

**5.4 Approval-gated action pattern** · M · R · deps: 5.3, 1.3
* WorkflowTemplates with a `suspend` gate resumed only by a hub-signed decision. VAP protected-delete annotations are
  verified against the hub.

**5.5 Registry integration** · S · E · deps: 5.2 · CI publishes agents and MCP servers to Agent Registry.

### Phase 6: MCP servers
**6.0 Inventory & adopt** · M · E
* Verify the kagent-tools list. Deploy the GitHub MCP with GitHub App installation tokens from the **ESO GitHub access
  token generator**, with a per-agent `permissions`/`repositories` scope.
* Evaluate an Argo CD MCP and community Argo Workflows MCPs.
* Write an `mcp.yaml` with side-effect classes for each adopted server.

**6.1 `platform-mcp`** · M · E · **6.2 `cnpg-mcp`** · L · R · **6.3 `kafka-mcp`** · M · E · **6.4 `workflows-mcp`** (if not adopted) · M · E
* Each server: `ae-mcp` scaffold, actor-JWT auth behind agentgateway, a tool allow-list, contract tests, and a
  golden-path deploy.

**6.5 Delegated token exchange: the person and the agent in one token (`act`)** · S · R · deps: 1.8, an upgrade of Keycloak to 26.8 or later (owner, 2027-01-02)
* **Why:** after 1.8 a service knows the person and refuses tokens that aren't for it, but not that an agent is calling for that person.
* **First reassess: is it fully supported (GA) in Keycloak by now?** On 2027-01-02 it was experimental in 26.7, which we ran, and a preview in 26.8, off by default. It also needed fine-grained admin permissions v2, a second feature and the consent of the person. Keycloak advises against previews in production.
* **Then try it on a throwaway cluster, GA or not.** Two questions decide. Does Keycloak take a token of Substrate as the actor? If not, every agent needs a client in Keycloak, which [ADR 0003](../adr/0003-actor-jwt-mcp-auth.md) avoids. And how do both tokens get to the gateway? kagent 1.0.0 sends either the person's or the agent's to one address.
* **If it is GA and both questions are solved:** an ADR that adds to ADR 0003, and a build step right after this one, if the owner agrees. **If not:** nothing goes into the platform, and 12.2 looks at it again.
* *Done when:* the handoff says whether it is GA, what works, what is missing upstream, how much there would be to change, and what the owner decided.

### Phase 7: Agentic software developer (sub-plan)
* **Where it lives:** the private `karchistrate-autonomous` (§3.5, D59), created at 7.0. General pieces, such as MCP servers
  and golden-path templates, stay in karchistrate-workloads.

**7.0 🔒 ADR: SDLC state machine** · M · R
* States: `requested → planned → (approved) → repo-ready → implementing → pr-open → ci → preview-verified → reviewed →
  merged → deployed → verified → done`. Failures can lead to `revert` or `escalate`.
* Covers: max iterations, budgets, prompt-injection model (issue and PR text are untrusted), branch and lock strategy
  (one run per repo/unit, using an Argo `synchronization` mutex), and auto-merge rules per environment.

**7.1 🔒 GitHub App + rulesets** · S · R
* App `karchistrate-builder`: contents, PRs, checks:read, issues, and administration:write for repo creation **only**.
  **No `workflows` permission**, so it can't weaken CI.
* Rulesets: required checks, merge queue, CODEOWNERS paths are never auto-mergeable, and only the App can auto-merge
  non-prod paths.

**7.2 Workflow skeleton with fake agents** · L · E · deps: 7.0, 2.4, 4.4, 5.3
* `feature-delivery` WorkflowTemplate runs end to end with deterministic stubs, proving orchestration, notifications
  and the revert path before any LLM is involved.

**7.3 Planner agent** · M · R · deps: 7.2, 3.2
* Charter, prompts, platform-docs RAG (index `ADDING-A-*.md`, AUTH, the golden-path docs), evals. Outputs an `AppSpec`.
  Asks clarifying questions through HITL.

**7.4 Coder agent** · L · R · deps: 7.3
* **kind:** the built-in `claude`/`codex` harness as the baseline, swapped to the **Copilot BYO harness** (Copilot
  subscription) when 3.4 is ready.
* **dev/prod:** Anthropic/OpenAI, or optionally Bedrock. Either the same Copilot harness in BYOK mode ★ or the built-in
  harness (D34).
* Skills for golden-path recipes, sandboxed test runs, and `platform-mcp` validation before pushing.

**7.5 Reviewer + Verifier agents** · M · R · deps: 7.4
* The Reviewer uses a different model family. The Verifier checks Argo CD health and preview e2e results through
  `workflows-mcp`. Both produce structured verdicts.

**7.6 Loop control, revert, completion report** · M · E · deps: 7.5
* Bounded retries, an automatic revert PR on post-merge failure, and a run report (links, cost, tokens, duration)
  sent through the HITL hub. *This is MVP done.*

**7.7 New-repo path (the exception)** · M · R · deps: 7.6
* The default stays a new unit inside karchistrate-workloads (D20). Only when the AppSpec, or you, requires an
  independent lifecycle: `create_repository` from the template, then a tenant-registration PR to the platform
  (🔒 you approve), then discovery.

**7.8 Evals & red team** · M · R · deps: 7.6
* A golden-task suite ("add endpoint", "new app with topic + DB", "fix failing test").
* Prompt-injection tests through issue and PR text. Cost and latency regression gates whenever prompts or models
  change.

### Phase D: dev on EKS, with the workloads (after the kind MVP; on-demand)
**Goal:** prove the kind-built platform and the agentic SDLC run on EKS with only environment overlays changing. Then
add **kind → dev promotion**. prod stays design-only (D5) until you decide otherwise.
* **D.0–D.5 are built in the proof of concept (1.0d)** and described here once for both. In Phase D they run again with the scripts
  of 1.0d, on a platform that has changed since: expect one or two sessions. D.6–D.8 are new.
* *Context pack (every D step):* §1.18, `environments/dev/README.md`, `terraform/README.md`, `terraform/TODO.md`, and
  ADDING-A-PRODUCT "Adding a product to dev/prod (EKS)".

**D.0 🔒 Cost & account guardrails** · S · E (human-led)
* Discuss with the owner which AWS account to use: an existing one, or a new one named `karchistrate` or similar (D65). Choose its
  region, and record its account ID. Set up AWS Budgets with alerts (D49), an IAM admin role for Terraform (no long-lived keys; SSO or Identity
  Center), and the Route 53 delegation of `dev.karchistrate.dev` from Cloudflare (Step 0.7).
* Create the private configuration repo (1.0c) and put the real domain, account ID and region into dev's settings there. They replace every
  `example.com` and `111122223333`.
* **Result (2026-12-30, in 1.0d1):** all of it is done, see [handoffs/1.0d1.md](handoffs/1.0d1.md). The account, the budget, the sign-in, the DNS zone and the
  private repo stay after the proof of concept, so Phase D only checks them.

**D.1 Terraform substrate** · L · R · deps: D.0, 1.0b
* Terraform reads the same settings and writes its outputs (role ARNs, buckets, registry) to the settings file of the installation (ADR 0013), in the private
  configuration repo. They are reviewed and committed there before `deploy-argo-cd.sh` reads them with `SETTINGS_FILE`. *Change it here (1.1):* these values
  aren't decisions but facts that AWS makes up for each cluster, and with the ruleset every `up.sh` and `down.sh` would need a pull request. The deploy script should read them from Terraform's outputs. A new output needs a new key in `infrastructure/bootstrap/values.schema.json`.
* Initialize remote state (the `global/remote-state` S3 bucket).
* `terraform apply` dev: VPC, EKS ≥ 1.37, node groups (**Graviton arm64 ★**, D48), Pod Identity roles, buckets, and
  ECR repos if D64 chooses ECR.
* Script `apply`/`destroy` for on-demand use.
* **Result (2026-12-30, in 1.0d2):** [handoffs/1.0d2.md](handoffs/1.0d2.md). `scripts/aws/up.sh`, `node-test.sh`, `down.sh` and `leftovers.sh`. Only
  three outputs go to the settings file: the DNS zone, the VPC and the OIDC issuer. Role ARNs and buckets follow from the name prefix.

**D.2 Out-of-band cluster prerequisites** · M · E · deps: D.1
* kgateway + Gateway API CRDs, AWS Load Balancer Controller, ExternalDNS (scoped to `dev.karchistrate.dev`). Script them as the
  dev analog of `kind/scripts/deploy-kgateway.sh`.
* **Result (2026-12-30, in 1.0d3):** [handoffs/1.0d3.md](handoffs/1.0d3.md). `scripts/aws/deploy-prereqs.sh`, with a Let's Encrypt
  certificate (D66), and `prereqs-test.sh`.

**D.3 Images & assets** · M · E · deps: D.1, 0.6, D64
* **With GHCR ★:** the nodes pull the public multi-arch images that kind uses; the settings (1.0b) name the registry.
  `images/kagent-claude-harness` is private there (ADR 0007), so Claude comes from its upstream, as on kind.
* **With ECR:** add an ECR target to `mirror-images.sh` and `build-images.sh` (multi-arch), and
  credential-provider ECR pulls for atelet.
* Either way: `mirror-substrate-assets.sh dev`, because atelet reads its gVisor files from S3.
* **Result (2026-12-30, in 1.0d3):** the script takes the installation's settings, and `--check` verifies the bucket. `down.sh` deletes the
  bucket, so it runs again for every cluster.

**D.4 Secrets seeding** · S · E · deps: D.1
* `scripts/bootstrap/seed-aws-secrets.sh dev` creates the AWS SM entries from the table in
  `environments/dev/README.md` (values from your password manager or `openssl rand`). It's idempotent and never
  prints values.
* **Result (2026-12-30, in 1.0d3):** it reads from the ExternalSecrets which keys the products need, and asks for the OpenAI key. It knows
  the keys of `products: [kagent]`; the others are added with their products. The secrets stay between clusters (D67).

**D.5 Platform bring-up, tier by tier** · L · R · deps: D.2–D.4
* `deploy-argo-cd.sh dev` with a **slim include list** first: shared-infra, cert-manager, postgres, keycloak, substrate,
  kagent, agentgateway. Then the rest.
* Replace the placeholders (issuer ID, account, buckets, domain).
* Run the same smoke checks as Step 0.3b.
* **Result for the core (2026-12-30, in 1.0d4):** [handoffs/1.0d4.md](handoffs/1.0d4.md). All 56 applications of `products: [kagent]` were Synced and
  Healthy, installed by scripts and Git, and `scripts/aws/platform-test.sh` tests them.
* **Left for Phase D:**
  * the tiers that never ran on EKS: agentregistry, argo-workflows, clickhouse, jaeger, kafka, monitoring, opensearch, polaris and spark. Their secrets
    need `kind_of()` in `seed-aws-secrets.sh`, and OpenSearch and Spark their node groups and more vCPUs
  * the Cluster Autoscaler, the loss of a node, and an upgrade
  * tenancy (1.2), which ran only on kind: impersonation, and the credential of a private tenant repo from Secrets Manager instead of a variable
  * the parts of `down.sh` that nothing has needed yet: its own deletion of DNS records, its second try, `--delete-secrets`

**D.5b Buckets of tenants** · S · R · deps: D.5, 1.4c
* A tenant's `buckets` work on kind only. On EKS, Terraform makes the bucket, and a Pod Identity role for each ServiceAccount that the document names. Taking a name out has to take the role away and keep the bucket.
* `tenancy-test.sh` runs only on kind: say how the grants for Polaris, ClickHouse, OpenSearch and Grafana are tested on EKS. Until then they are only rendered there.

**D.5c 🔒 ADR: encryption between pods (mTLS), and its first part** · M · R · deps: D.5 (owner, 2027-01-02)
* **Today** the tokens of agents and people go to agentgateway's listener inside of the cluster, `:8080`, in plain HTTP, and from the gateways to the programs there is no TLS either. On EKS that is traffic between nodes.
* **First, TLS at agentgateway's listener,** with a certificate of `platform-internal-ca`. List every client that then has to trust the CA: Substrate's egress, kagent, the programs of tenants, and OpenSearch, which reads Substrate's keys there. The same on
  kind.
* **Then the ADR: what about the rest?** Istio Ambient, encryption by the network plugin, TLS for each program from cert-manager, or nothing more. Compare the memory and the upkeep, whether NetworkPolicies and Substrate's gVisor workers go on working, and which
  identity it shows: the connections of all agents come from Substrate's egress, so a mesh probably sees that one and not the agent. Try the favourite on a throwaway cluster.
* **It doesn't replace the network rules of 1.6.** mTLS proves who connects. That only the gateway may connect is still a rule.
* *Done when:* the ADR is accepted, and a test shows that no token goes over the network in plain text on its way to agentgateway.

**D.6 dev backups and restore** · M · R · deps: D.5, 1.5
* Enable the Step 1.5 GitOps-native CNPG backups to S3 for every dev database, and run one PITR drill.
* Close the "no backups in dev/prod" gap.
* **From 1.5b, for EKS:** the hourly check (`products/postgres/backup-check`) gets its overlay for dev and prod; `clean-tenant.sh backups` learns to delete a folder in S3; and `check-database-names.sh`, which has asked S3 only in a container so far, runs against real buckets.
* **The checklist for a new cluster after the loss of the old one** (owner, 2027-01-01): the platform first, without `TENANTS_DIR`; then the pull requests with the next generations; then the check of 1.5b that no name was used before; and only then the
  tenants. Otherwise programs write into empty databases that have no backup ([ADR 0016](../adr/0016-database-backups-and-restores-from-git.md#eks)). Go through it once, as a part of the drill.

**D.7 Workloads on dev + promotion** · M · R · deps: D.5, E.9, 7.6
* Register the `workloads` tenant for dev and deploy the examples (post-E.9) and the MVP SDLC.
* Implement **kind → dev promotion** (a PR that bumps the dev overlay's image digests; human or rule-gated per D27).
* The Coder runs the BYO harness in **BYOK** mode (Anthropic/OpenAI or **Bedrock**).

**D.8 Teardown & cost review** · S · E · deps: D.7
* `terraform destroy` works cleanly (no orphaned LBs, ENIs, volumes or buckets; 1.0d5 has the list). Compare actual spend with the estimate, and
  decide whether dev stays on-demand or always-on.

### Phase 8: Chat interface: Matrix (D14)
**8.1 🔒 Matrix homeserver spike & decision** · M · R
* Compare **tuwunel** (preferred: Rust, Apache-2.0, light) and **Synapse** (Python, + MAS, AGPL; mature fallback) on:
  * Keycloak SSO, and Element X mobile login and push with a self-hosted homeserver
  * sliding sync
  * bot E2EE via `matrix-rust-sdk`
  * arm64 images and footprint on kind
  * license (AGPL vs. Apache-2.0) for goal 3
* Federation stays **off**.
* *Output:* an ADR, plus the room model: one room per incident or run, a team room, and DMs.

**8.2 Matrix homeserver as a workload** · M · E · deps: 8.1
* The chosen homeserver: tuwunel (embedded DB on a PVC, with backups) or Synapse (+ a CNPG DB, + MAS if needed).
  Behind kgateway, with Keycloak SSO.
* Reach it from your phone through Cloudflare Tunnel (Step 0.7) or the LAN.
* The usual golden-path claims: DB, backups, Keycloak client, NetworkPolicies.

**8.3 Element, the app you actually use (nothing exists yet)** · M · E · deps: 8.2
No Element client exists on the platform today. We **deploy and configure** the official open-source Element apps
(AGPL-3.0); we don't build a client.
* **Element Web (self-hosted in kind):**
  * mirror the official image (arm64 + amd64) through `images.yaml`
  * ship a `config.json` that pins your homeserver as the default and **only** server, uses SSO-only login (Keycloak),
    disables guests, disables external integration managers and Jitsi, and carries your branding
  * serve it at `chat.kind.karchistrate.dev` through kgateway (real TLS, Step 0.7), with NetworkPolicies
* **Element X on iPhone and Android:**
  * install from the app stores and sign in to `https://matrix.kind.karchistrate.dev`
  * requires: a publicly trusted TLS certificate; the homeserver reachable from the phone (LAN, or Cloudflare Tunnel
    for away-from-home); native sliding sync; and an SSO/OIDC flow Element X supports (checked in 8.1)
  * push notifications go through Element's push gateway. Its contents are minimal (event IDs, no message text when
    configured). Self-hosting the push gateway would mean building your own app, so it's out of scope.
* **Desktop:** use Element Web in the browser (installable as a PWA). The separate `element-desktop` repo was archived
  in 2026, so verify the current desktop distribution before recommending a native app.
* **Seeding:** bot accounts (`@sre-agent`, `@sdlc`) for the `matrix-bridge`, a team room, and an alerts room. Each
  is declared in Git and created by an idempotent config Job.
* *Done when:* you can sign in with Keycloak from a browser and an iPhone or Android phone, see the seeded rooms,
  and receive a push notification for a test message posted by a bot account.

**8.4 `matrix-bridge` service (Rust, `matrix-rust-sdk`)** · L · R · deps: 8.3, 5.3
* Rooms ↔ HITL hub ↔ agents (A2A through agentgateway).
* Agent-initiated alert rooms and threads; in-flight status by message edits; approvals by reaction or command, or a
  link to the hub approval page.
* **Multiplayer:** several humans plus agents in one room. Every message carries the sender's Keycloak-mapped identity.
* **Ambient listening** for recovery-aware agents (§1.15).
* **Authorization model (D38):**
  * ★ room membership plus the agent's own identity: the room is the authorization boundary, and destructive actions
    still need an approval from an authorized human
  * alternative: Keycloak token exchange to act on behalf of the speaker

**8.5 Backlog adapters:** Slack (bridge or hub adapter), voice (Amazon Connect), SES email in AWS. SMS is the last step
of the plan (12.1).

### Phase 9: Recovery-aware SRE agents (Postgres first, then general; §1.15)
* **Where it lives:** the agents (9.3–9.5) in `karchistrate-autonomous` (§3.5). Inventory, signals and restore workflows
  (9.0–9.2) in karchistrate-platform.

**9.0 Recovery inventory & gap audit** · M · R
* For every stateful store (CNPG, RustFS/S3, Kafka, OpenSearch, Keycloak, Substrate snapshots, vault/AWS SM, Git):
  its recovery source, RPO/RTO, and whether a restore has been tested.
* Decide on gaps: Kafka backup or replay strategy, getting RustFS data off-host, OpenSearch snapshot policy, and
  Velero for namespaces and PVs (D37).
* Output: an ADR plus the machine-readable inventory schema that the agents read.

**9.1 Signals** · M · E
* CNPG PrometheusRules, checksum and log detection (needs the **D21 logging pipeline**), backup-age and
  snapshot-failure alerts for the other stores, and alert routing to Kafka.

**9.2 Restore workflows + scheduled drills** · L · R · deps: 1.5, 5.4, 9.0
* `cnpg-pitr-restore` first, then a WorkflowTemplate per store from 9.0. Weekly drills report the "last verified"
  date.

**9.3 DB-guardian agent (A1→A2)** · M · R · deps: 6.2, 9.2
* Diagnoses, computes the recoverability window, sends do/don't advice, and requests approval for restores.

**9.4 Recovery-aware conversation agent** · L · R · deps: 9.3, 8.4
* Listens in incident rooms via the `matrix-bridge`, evaluates proposed actions for reversibility and recovery
  foreclosure across the 9.0 inventory, and interjects with options and approval requests. This is the Rogo-style
  scenario.
* Evals: scripted incident transcripts where the correct answer is "stop, recovery is still possible".

**9.5 General SRE triage agent** · M · R · Kubernetes and Argo CD drift, Kafka lag, gateway denials. Uses kagent-tools
read-only.

### Phase 10: Observability, cost, evals (cross-cutting)
**10.1 Agent dashboards** · M · E
* Per agent and tenant: tokens and $, success rate, tool calls, **policy denials as signals**, run duration, and
  end-to-end traces from event to agent to tool.

**10.2 Logging pipeline (D21)** · M · E · Fluent Bit → OpenSearch (reuses the existing tier) with retention and PII
redaction.

### Phase 11: Portfolio & productization
**11.0 README v2: sharpen the purpose and the operator story** · M · E (draft for your review) · deps: 0.6 (macOS),
0.8 (license), 1.0a–1.0c (the delivery model), 1.0d (EKS proven). Can be pulled earlier and refreshed.
* Keep the 0.5 README's strengths (what/why, architecture, ADR links). Fold in the topics below. The list is
  **incomplete and unordered**, so refine it with you first.
  * **Opening line:** "This is a complete platform for …" (finish the sentence).
  * **Tested on:** WSL, macOS and AWS EKS. Claim only what has been verified, and link the evidence (0.6, 1.0d).
  * **System requirements:** CPU, RAM, disk, Docker VM sizing, and host kernel prerequisites.
  * **⚠ Very important: environment variables and secrets.** Document every variable that must be set and what it's
    for (`OPENAI_API_KEY`, `GHCR_USER`/`GHCR_TOKEN`, `ARGOCD_REPO_TOKEN`, …).
    * Justify External Secrets in the README: why ESO, and what it buys on kind vs. EKS.
    * Evaluate moving away from static secrets wherever possible: workload/web identity, actor JWTs, Pod Identity.
  * **kind and EKS integrations.** kind mirrors a production deployment wherever possible: Argo CD, Keycloak, auth,
    secrets (ESO), RustFS as the S3 stand-in, …. Note each kind-only substitute.
  * **Quick start**, plus examples of how to deploy (link the Phase E `examples/` catalog).
  * **Bootstrap `values.yaml`:** what it controls, and the minimum deployment of each product (follows the 1.0
    outcome).
  * **GHCR images** may have to be public (the actor images must be; atelet pulls them anonymously), or else need pull
    credentials.
  * **Wrapper charts:** what is wrapped, and why.
  * **Fully integrated with Keycloak** (link AUTH.md).
  * **GitOps:** Applications are managed by Argo CD and namespace-scoped.
  * **Products included:** the full list, e.g. PostgreSQL (CNPG operator, a database per app) and Kafka (Strimzi
    operator, shared topics).
  * **Links:** Auth (AUTH.md), Identities (IDENTITIES.md), Adding a product, Upgrading.
* *Done when:* you approve the README. Every claim it makes is backed by a verified step or a linked doc.

**11.0b The operator's manual** · L · R (your review after the outline and after each part) · deps: 1.7, 7.6, D.5–D.7, 10, 11.0 · added 2026-12-31 (owner)
* **One Markdown file, `docs/OPERATORS-MANUAL.md`,** with everything that an operator has to know about the cluster: how it is built, how to run it, and how to do platform
  engineering on it, build a new application and add a tenant. As a Word document it would have 20 to 50 pages. Its pictures are in `docs/assets/operators-manual/`.
* **Not before the large parts of the platform are done** (owner), so that little of it has to be rewritten: tenancy and the golden path, the agentic SDLC on kind, and dev on EKS
  with backups and promotion. Until then every step keeps its own README and handoff up to date, and nobody starts the chapters. Matrix (8) and the SRE agents (9) are written
  into it if they are done by then; otherwise they add their chapter themselves.
* **The reader** knows Kubernetes at a basic to intermediate level: pods, Deployments, Services, namespaces, RBAC, `kubectl`. Nothing else is assumed. Argo CD, Helm, Keycloak and OIDC, operators,
  Kafka, Substrate and agents are each explained at their first use, in a few sentences and with a link to more. A glossary is at the end.
* **Chapters (a first list; the outline is agreed with you before anything is written):**
  1. What the platform is, and a map of it: every product, what it is for, and what it needs
  2. The ideas behind it: GitOps, environments, settings and the private configuration repo, waves, identities, secrets, tenants
  3. Installing it: kind on one machine, and EKS, from nothing to the first sign-in
  4. A tour of the web UIs, with screenshots
  5. Daily work: is everything healthy, changing a setting, choosing products, syncing, logs, metrics, traces, users and roles
  6. Changing the platform: adding a product, upgrading one, chart patches, images, going back
  7. **Building a new application,** from an empty folder to a route with sign-in, a database and a topic
  8. **Adding a tenant:** its document, what each grant allows, a private repo, changing and removing it
  9. Agents: models and their cost, tools, approvals, egress, and what an agent must not do
  10. Data: databases, Kafka, object storage and the lakehouse; backup, restore, and a drill of it
  11. Security: who may do what, certificates, rotating credentials, policies and their messages
  12. When something is wrong: symptoms, what to look at, what to do, and recovery of the whole cluster
  13. kind and EKS: what is different, what EKS costs, bringing it up and taking it down
  14. Reference: scripts, variables, ports and hostnames, links, glossary
* **The file exists as a placeholder since 2027-01-01 (owner),** [OPERATORS-MANUAL.md](../OPERATORS-MANUAL.md), with the material that is known already: who decides what, Keycloak from Git, a tenant's own clients, people, rights inside the
  products, secrets, the network and private tenants. It says which chapter each part belongs to. A step that changes one of these things updates it. **The manual itself isn't started before its time:** whoever writes it works the material into the chapters.
* **Chapter 2 also explains how labels are used throughout the platform** (owner, 2027-01-01): which ones only describe and which ones decide something, who sets each one and what reads it. Section J of the file is the placeholder, with a first list.
* **Pictures:** Mermaid for the architecture, the way of a request, of a sign-in, of a secret and of a change from Git to the cluster, and for the decisions in chapter 12. Screenshots come from an
  installation with the defaults and test users, so that nothing private is in them.
* **How it is written:** each task has the same form: what it is for, before you start, the steps, how to see that it worked, and how to go back. Plain English and short sentences, for people whose
  first language isn't English, too. It explains, and links to AUTH.md, IDENTITIES.md, ADDING-A-PRODUCT.md, ADDING-A-TENANT.md and UPGRADING.md for the details, so that nothing is maintained twice.
* **Sessions:** the outline with one chapter as a sample; then the chapters in three or four parts; then the test below.
* *Done when:*
  * every command in it ran on a fresh kind cluster as it is written, and those for EKS on dev
  * a reader without knowledge of this project installs the platform, deploys an application, adds a tenant and restores a database with the manual alone, and what they stumble over is corrected
  * CI checks the links and that every Mermaid diagram renders
  * AGENTS.md says which changes have to update it, and you approve it
* **For the end of the manual: who may do what, and where it is controlled** (owner, 2027-01-01). The third row is corrected to what the products can do: ClickHouse's open-source version can't check tokens, and Polaris needs a
  principal for each person. The rows are the goal of 1.4c, which is built: people read a tenant's data through Grafana, and have no principal in Polaris. Check the table against the products again when the manual is written.

  | Layer | Who it governs | Where it is controlled |
  |---|---|---|
  | The limits of a tenant | Which ClickHouse databases, Kafka topics and consumer groups, and Polaris namespaces or catalogs a tenant may touch | `tenant.yaml`, by a reviewed pull request in the operator's private configuration repo. Enforced by the platform's controllers and jobs, and by `ValidatingAdmissionPolicy` |
  | Programs | Pods, Spark jobs and agents that read or write data | Created by the platform from `tenant.yaml`: ClickHouse users for the tenant's databases only, and Polaris principals. Polaris hands out short-lived storage credentials (STS) for the tenant's part of RustFS or S3. A tenant writes its `KafkaUser`s itself, within its limits |
  | People, and agents that act for them | Who queries data or calls MCP tools | Keycloak: the user, and the tenant's groups and roles, which `tenant.yaml` defines (1.4a). Polaris maps the roles of the token to its own, and the platform creates the principal. ClickHouse: through Grafana, with a data source for each tenant, until it can check tokens itself. Nobody gets a local database password, except for a desktop SQL client |

* **11.1** Docs site (mkdocs-material on GitHub Pages) across the repos, with the operator's manual (11.0b), an ADR index, architecture diagrams.
* **11.2** Demo scripts and recordings, plus write-ups:
  * "Per-agent identity for MCP with actor JWTs"
  * "Agent charters: governance as code"
  * "Copilot SDK harness for kagent in Rust"
  * "Agents propose, workflows dispose"
  * "Recovery-aware agents in a multiplayer incident room"
  * the `examples/` catalog as the portfolio entry point
* **11.3** Upstream contributions: kagent per-agent authorization or an OpenFGA authorizer, the Copilot harness, MCP
  servers.
* **11.4** Product framing: the product's own name (D62; clear it before the launch), license strategy for the product (Apache-2.0 core vs. open-core, building on the
  Step 0.8 license ADR), dependency license audit (refresh 0.8's, plus Synapse/MAS AGPL if chosen in 8.1), packaging as an OCI "distribution", SaaS vs. self-hosted, multi-tenant
  realms, whether to promote config documents to CRDs (§1.16), and a custom agent console UI (D33). The SaaS path
  itself is **Phase S**.

### Phase S: Platform as a service: customer tenancy (larger initiative, after Phase D, prod EKS and 11.4)
**Goal:** offer the product (D62), a solution running on the platform, to customers as a SaaS, probably with a web application.
The platform itself isn't sold. Each customer is isolated, either
in **its own tenant** (a separate installation, account or cluster) or by **isolation inside a shared installation**.
Which one is the core decision of this phase. "Customer tenant" here is a different thing from Phase 1's workload
tenant (§1.5 terminology note).
* **Prerequisites:**
  * the platform running on AWS **dev and prod** (Phase D; prod currently design-only, so revisit D5 first)
  * the product framing and license (0.8, 11.4)
  * workload tenancy (Phase 1)
  * the delivery model from 1.0a–1.0c
* *Context pack (every S step):* this phase, §1.5–1.6 and §1.18, the Phase 1 ADRs, ADRs 0003/0004 and the 1.0a ADR,
  AUTH.md, IDENTITIES.md, the 11.4 output.
* Steps (sizes are estimates; S.1's ADR may reshape S.3–S.7):

**S.0 🔒 Product definition and glossary** · M · R (with you)
* Decide what a customer buys:
  * the solution, running on a platform you operate ★ (D62)
  * the solution on a dedicated installation you manage for them
  * or both, as tiers
* Who the customer is (company, team or individual), and the target compliance bar (e.g. SOC 2).
* Define the terms once: customer, customer tenant, workload tenant, Keycloak realm or organization, atespace, account.
  Use them consistently afterwards.

**S.1 🔒 ADR: customer isolation model** · L · R · deps: S.0
* Evaluate the spectrum. Don't assume the answer:
  * **Silo:** an installation per customer (its own AWS account and/or EKS cluster). Provisioned as a fleet by
    Terraform + Argo CD. Strongest isolation, highest cost per customer.
  * **Pool:** a shared installation, with each customer as one or more workload tenants (namespaces, AppProject,
    grants, VAPs from Phase 1), plus per-customer:
    * Keycloak (a realm or an organization)
    * a Kafka prefix
    * databases (a CNPG cluster or a database)
    * OpenSearch indices and roles
    * a Substrate atespace
    * an S3 prefix or bucket
    * a KMS key
  * **Middle ground:** virtual control planes (e.g. vCluster or Kamaji), or a cell/shard architecture.
  * **Hybrid tiers:** pooled for standard customers, silo for enterprise.
* Criteria:
  * data isolation and blast radius
  * **cross-customer agent safety** (customer A's agents can never reach B's tools, data or LLM keys)
  * noisy neighbours and quotas
  * compliance and data residency
  * cost per customer and time to onboard
  * upgrade strategy (all at once vs. rings)
  * backup, restore, export and deletion per customer
  * BYOK for LLM keys
* Explain how the shared services that make the platform interesting (Postgres, Kafka, S3, secrets, Keycloak,
  OpenSearch) are shared or split per model.

**S.2 🔒 ADR: SaaS control plane and web application** · L · R · deps: S.1
* Code and design live in `karchistrate-autonomous` (§3.5).
* Signup and onboarding, a customer admin console, and a tenant-provisioning API. The API renders customer tenant
  definitions, or Terraform for silos, into Git, so GitOps stays the delivery path.
* Customer identity: federation to the customer's own IdP (SSO, SCIM).
* Where the web app runs (a dedicated control-plane cluster vs. the shared installation). Revisits D33 (custom UI).

**S.3 Customer provisioning automation** · L · R/E · deps: S.1, S.2
* Implement the chosen model end to end: create a customer, update it, suspend it, delete it. Negative tests prove
  isolation.

**S.4 Per-customer data lifecycle** · L · R · deps: S.3, 1.5, D.6
* Backups and point-in-time restore per customer, export, verified deletion (GDPR), per-customer encryption keys,
  audit logs.

**S.5 Metering, quotas and billing** · M · R · deps: S.3
* Usage per customer: LLM tokens from agentgateway cost metrics, compute, storage. Plans and limits, and billing
  integration.

**S.6 Security and compliance review** · M · R · deps: S.3–S.5
* Cross-customer isolation threat model and penetration test, SOC 2 readiness gaps, incident response per customer.

**S.7 Pilot** · M · R · deps: S.6
* Onboard two test customers on dev, prove isolation and the lifecycle, then prod with a real design partner.

### Phase 12: Deferred follow-ups (consider later)
**12.1 🔒 SMS and voice channels: follow up with you** · S · E (human-led)
* Decide whether you want texts or phone calls at all. If yes:
  * register a brand and campaign for **US 10DLC** (AWS End User Messaging SMS; approval typically takes **weeks**)
  * add a HITL-hub SMS adapter (and optionally an Amazon Connect voice adapter) with opt-in and STOP handling
* Note: starting registration only at this step means SMS arrives weeks after the rest. Pull just the
  *registration* earlier if you change your mind.

**12.2 🔒 Reassess delegated token exchange again** · S · R · deps: 6.5 (owner, 2027-01-02) · not needed if 6.5 led to a build step
* Is it fully supported in Keycloak now (GA), and are the two questions of 6.5 answered? Then an ADR that adds to ADR 0003, and a build step. If not: write down what is missing, and when to look again.


---

## 5. Things you may have missed (now covered or flagged)
1. **Agents modifying the cluster they run on.** Agents never merge platform changes. Tenant isolation, impersonation
   and break-glass access (the Argo CD local admin already exists) contain the damage.
2. **Supply chain for agent-written code:** signing (cosign), SBOM, provenance, admission image-registry allow-list,
   CodeQL, Dependabot, secret-scanning push protection, trivy. (2.1)
3. **Prompt injection and the "lethal trifecta":** treat issue, PR, log and web text as untrusted; restrict egress;
   never put secrets in context. The charter risk check catches the trifecta. (5.2, 7.8)
4. **GitHub → kind event ingress:** webhooks can't reach kind. Use the Cloudflare Tunnel from Step 0.7; polling is
   the fallback. (D17)
5. **Centralized logs:** traces and metrics exist, logs don't, and DB corruption detection needs them. (D21)
6. **Tenant secrets:** per-tenant SecretStore / AWS SM prefix `karchistrate-<env>/tenants/<t>/*`, so a tenant can't read
   platform secrets.
7. **Concurrency:** two runs editing the same repo or unit. Use Argo `synchronization` mutexes and one branch per run.
8. **Evals before autonomy:** don't raise an agent's autonomy level without an eval pass rate on golden tasks.
9. **kind capacity and architecture:** substrate, Kafka, OpenSearch, Keycloak, preview environments and agents
   together. Set quotas per tenant. The Mac hosts are **arm64**, so every image needs an arm64 variant. (D25, Step 0.6)
10. **A real DNS domain** (`karchistrate.dev`): label/annotation prefixes, SES email, real TLS on kind via DNS-01, a Cloudflare Tunnel for
    webhooks, GitHub org verification, the docs site, the product. (D60, Step 0.7)
11. **Public repos:** good for the portfolio, but use GitHub-hosted runners only (never self-hosted runners on public
    repos). No secret and no placeholder password goes into Git. Both repos are public since 2026-12-24, after the license
    was chosen and the history scanned. (D18, Step 0.8)
12. **LLM spend control:** a monthly ceiling enforced at agentgateway, plus a daily digest. (D29)
13. **Contract versioning between repos** (`platform-contract.lock`), so platform changes can't silently break
    workloads.
14. **Data retention:** chat transcripts, traces and approval records, especially for the product story.
15. **SMS 10DLC lead time** (weeks). It's deliberately one of the last steps (12.1), so pull the registration earlier if you
    change your mind.
16. **Example teardown completeness:** the Keycloak clients and roles, registry entries, Kafka topics, Substrate actors
    and snapshots, and RustFS buckets that a quick script forgets. `_lib/leftovers.sh` makes "clean" testable (Phase E).
17. **Recovery gaps outside Postgres:** Kafka, RustFS host data and OpenSearch snapshots have no verified restore
    path today (Step 9.0).

---

## 6. Decision log (open; ★ = recommended default this plan assumes)
The decisions of the first weeks are in the tables at the top of this file; later ones are in the second table here. **Next to
decide:** none before 1.3. D11 was decided on 2026-12-31: the native policies, with the kyverno CLI only in CI. D8 and D10 were decided in 1.1 ([ADR 0014](../adr/0014-workload-tenancy-and-delivery-contract.md)). D64 and D65 were decided in 1.0d1.

| ID | Decision | Options | ★ Recommendation |
|---|---|---|---|
| D8 | Tenant delivery mechanics | platform matrix ApplicationSet + impersonation ★ / apps-in-any-namespace | ★ now; revisit when a second human team exists. **Decided in 1.1:** as ★, without the matrix: the root chart renders the tenants' ApplicationSets from documents in the configuration repo |
| D10 | Namespace granularity | per unit ★ (and separate namespaces for agents with different privileges) / per system | ★, because authorization is per namespace/atespace today. **Decided in 1.1:** as ★, from a list in the tenant document; a namespace with agents has only agents |
| D11 | Admission policy engine | native VAP/MAP + kyverno CLI in CI ★ / Kyverno in-cluster / Gatekeeper | ★ (owner, 2026-12-31): no new product; CEL like agentgateway |
| D12 | MCP language | Rust ★ / Go / Python | ★ Rust; Go for upstream contributions |
| D15 | First notification channels | ntfy + email ★, Matrix in Phase 8 | ★ |
| D16 | Event schema registry | JSON Schema in Git + CI ★ / Apicurio | ★ now, Apicurio later |
| D17 | GitHub event ingress to kind | Cloudflare Tunnel ★ / polling / smee | ★ the tunnel runs (0.7, R.4), the receiver comes in 4.2; polling as fallback |
| D19 | Reference app domain | financial-services ledger ★ / other | ★ (your FS background) |
| D21 | Logging pipeline | Fluent Bit → OpenSearch ★ / Loki | ★ (reuses OpenSearch; recovery agents need logs) |
| D22 | CNPG generation strategy | recorded in Git ★ / `serverName` from a MutatingAdmissionPolicy / a small Rust controller | ★ (owner, 2027-01-01): [ADR 0016](../adr/0016-database-backups-and-restores-from-git.md) |
| D23 | Per-agent authorization | namespace-per-agent now ★ + upstream contribution later | ★ |
| D24 | Who can approve | only you ★ / groups / quorum | ★ |
| D26 | "Prod" on kind-only | simulated `prod` overlay with a manual-sync gate ★ / design-only | ★ so the HITL prod gate is demoable |
| D27 | Autonomy defaults | kind A3, dev A2, prod A1 ★ | ★ |
| D30a | How the Copilot token reaches the kind harness | your user token injected at Substrate egress ★ / env var in the sandbox | ★ (the sandbox never holds the secret) |
| D31 | Contract types | **config documents validated by JSON Schema** ★ / CRDs + controller now | ★ (§1.16); promote to CRDs only for in-cluster behaviour |
| D32 | How compiler output reaches Argo CD | rendered manifests committed by CI ★ / Argo CD plugin (CMP) / Source Hydrator | ★ reviewable, no repo-server plugin |
| D33 | Custom React chat/console UI | not now ★ (Matrix + kagent UI + hub pages) / build now | ★; revisit for the product (Phase 11) |
| D34 | Coder runtime in dev/prod EKS | the same Copilot harness in **BYOK** mode (Anthropic/OpenAI/Bedrock) ★ / built-in claude/codex harness | ★ same code path in every environment |
| D37 | Recovery gaps (Kafka, RustFS host data, OpenSearch, Velero) | decided in 9.0 | — |
| D38 | Matrix room → agent authorization | room membership + agent identity, approvals for destructive actions ★ / token exchange on behalf of the speaker | ★ simpler, auditable |
| D48 | EKS node architecture | **Graviton arm64** ★ / x86_64 / mixed | ★ same arch as the Macs, cheaper; multi-arch images anyway |
| D49 | dev EKS cost model | on-demand apply/destroy with AWS Budgets ★ / always-on | ★; 1.0d5 measures the first real cost, D.8 decides |
| D50 | SaaS customer isolation | silo (installation per customer) / pool (workload tenants per customer) / virtual control planes / hybrid tiers | decided in S.1 |
| D45 | Matrix homeserver (decided in 8.1) | **tuwunel** (Rust, Apache-2.0) ★ / Synapse (Python, + MAS, AGPL) kept in the comparison | ★ tuwunel if it passes the 8.1 checks; Synapse remains a live option |

**Decided**, kept with the options that were considered:

| ID | Decision | Options | Outcome (★ = chosen) |
|---|---|---|---|
| D18 | Repo visibility | platform + workloads (incl. `examples/`) **public** ★ / private | ★ (portfolio); GitHub-hosted runners only. Made public in Step 0.8c, after the license review (0.8a) and the portable quickstart (0.8b). A product repo is private (D59) |
| D36 | Argo CD project for examples before tenancy | one-time restricted `examples` AppProject ★ / use the privileged `kind` project | ★ examples should demonstrate governance, not bypass it (explained in Phase E) |
| D47 | When to first deploy dev EKS | after the kind MVP (7.6), the earlier default / right after 1.0c as a proof of concept / right after Phase 1 as an early platform-only spike / never | right after 1.0c (owner, 2026-12-29); CI renders dev continuously before and after (§1.18) |
| D51 | ClickHouse data-plane model | central (Kafka model) / app-owned (Postgres model) / hybrid (OpenSearch model) ★ | ★ one shared 2-replica cluster + app-owned clusters from the same chart; decided in ADR 0009 |
| D52 | ClickHouse operator | ClickHouse Operator (ClickHouse Inc.) ★ / Altinity `clickhouse-operator` | ★ (owner's choice), pinned at 0.0.9 with an explicit watch list; Altinity is the exit path; decided in ADR 0009 |
| D53 | Kafka → ClickHouse ingestion | Kafka table engine + MV ★ / Strimzi KafkaConnect + ClickHouse sink / custom Rust consumer | ★ native; decided in ADR 0009; the others are compared in K.7 |
| D54 | Kafka console auth | oauth2-proxy in front of SPA + BFF, roles re-checked in the BFF ★ / in-SPA PKCE | ★ platform precedent; no tokens in the browser; confirmed in K.0 (2026-12-20) |
| D55 | Lab on/off mechanism | compacted control topic + `SparkApplication` create/delete ★ / scale Deployments with Argo CD `ignoreDifferences` | ★ survives restarts, no `selfHeal` fight, Kafka-native; confirmed in K.0 (2026-12-20) |
| D56 | ClickHouse lake access | native `s3()` + named collection and `DataLakeCatalog` (Polaris REST) ★ / FUSE-mount the bucket into `user_files` | ★ no privileged pods, no POSIX-on-S3; read-only; 26.8 LTS; Iceberg with vended credentials, `s3()` with a static key on kind (web identity can't work); decided in ADR 0009, built in C.4 |
| D57 | People's SQL access to ClickHouse | personal SQL users (password ★ or client cert) via kgateway for DBeaver/`clickhouse-client` + Grafana SSO / JWT SSO (Cloud and Private only) | ★ open-source ClickHouse has no JWT sign-in; password users, both routes on 443; Grafana (own organization) stays the SSO path; decided in ADR 0009 |
| D58 | Strategy text in the public roadmap | leave it, and write new strategy in a private place ★ / rewrite the history into new repos and lose the PRs | ★ nothing in it is secret, and the PRs are part of the portfolio; confirmed by the owner (2026-12-24) |
| D59 | Third repo for the product | private `karchistrate-autonomous`, created at 7.0 ★ / now / keep karchistrate-workloads private instead | ★ §3.5, confirmed by the owner (2026-12-24); the workloads building blocks are empty today, so the cut costs nothing |
| D64 | Registry for dev EKS | GHCR, as on kind ★ / ECR mirror | ★ for 1.0d (owner, 2026-12-30): nothing to copy, and the images are public. ECR brings pulls inside AWS and no dependency on GitHub; look at it again in Phase D |
| D65 | AWS account for the proof of concept | a new, dedicated account, named `karchistrate` or similar ★ / an existing account of the owner / a new member account in an organization of the owner's existing account | the third (owner, 2026-12-30): the account `karchistrate` has its own costs, limits and leftovers and can be closed, without a second sign-up. IAM Identity Center needs an organization anyway. Region: `us-east-2` |
| D66 | Public certificate of dev's gateway | Let's Encrypt, with cert-manager and DNS-01 over Route 53 ★ / ACM | ★ (owner, 2026-12-30): TLS ends at kgateway, as on kind, and passthrough on 443 stays possible. An ACM certificate works only on the load balancer. Let's Encrypt gives out 5 identical certificates a week, so the certificate is saved on the workstation and used again |
| D67 | dev's secrets between clusters | stay in AWS Secrets Manager ★ / deleted with every `down.sh` / the free Parameter Store | ★ (owner, 2026-12-30), also after 1.0d5: $0.40 a month each (list price), and the OpenAI key is typed once. `down.sh --delete-secrets` deletes them. Parameter Store would need another store in External Secrets and another IAM policy |

---

## 7. Risks
| Risk | Mitigation |
|---|---|
| kagent BYO harness contract is private and may change | spike first (3.3); claude/codex baseline; keep the Coder pluggable |
| kind can't host everything at once | quotas, preview TTLs, scale-to-zero agents (Substrate snapshots), D25 sizing |
| Impersonation is beta in Argo CD, and all of the tenancy depends on it | the negative tests of 1.2 run again with every Argo CD upgrade; the project's limits and the policies of 1.3 are separate layers |
| Scope creep | MVP cut at 7.6; Phases 8 and 9 come after it; Phase E was capped at E.1–E.4 before Phase 1, and new examples come only when a step needs one |
| kagent can't run Agents outside the `kagent` namespace without platform changes | confirmed by the E.0 spike (watch list + namespace-local Harness/WorkerPool); E.1a makes explicit, platform-owned agent namespaces work ([ADR 0008](../adr/0008-kagent-agents-in-application-namespaces.md)); 1.4b generates them from tenant grants |
| The pre-tenancy imperative prereqs in examples become permanent | E.9 is a scheduled step with a done-when check; the `examples` AppProject is deleted there |
| Element X needs features a homeserver lacks (SSO, sliding sync) | 8.1 compares both homeservers against an explicit checklist before building |
| dev EKS surprises on first bring-up (never deployed) | CI renders dev from day one; a proof of concept (1.0d) before Phases 1–7 build on the design; slim include list, tier by tier |
| dev drifts between 1.0d and Phase D | accepted, because upkeep would cost more: CI renders dev, and Phase D plans one or two sessions for it |
| Something keeps running on AWS after a teardown | 1.0d5's list of leftovers, the budget alert, and a second look at the bill after two days |
| EKS cost competes with the LLM budget | on-demand dev, AWS Budgets before the first apply (1.0d1), measured in 1.0d5 and D.8 |
| Phones can't reach a kind cluster at home | LAN first; Cloudflare Tunnel (Step 0.7) for away-from-home access, behind Keycloak |
| Agent escapes guardrails via CI edits | App without `workflows` permission; CODEOWNERS; rulesets |
| Cost runaway | agentgateway budgets per actor, plus a global ceiling and alerts |
| Converting products to central settings (1.0b) changes something by accident | one product per PR, identical rendered output on kind, the 0.9a suite |
| Someone takes the freed name `archistrate` and overrides the redirects | an empty organization holds it since R.0; keep it, and never create a repo in it |
| The ClickHouse Operator is pre-1.0 (alpha CRDs) | C.0 pins versions, sets a CRD upgrade policy and records the Altinity exit path; data lives on PVCs and in S3 backups |
| kind can't run the Kafka lab, Spark and ClickHouse at once | low default rates, Spark and generators toggled from the console, a budget set in K.0/C.0; Kafka PVs are only 1 Gi (retention.bytes, or a PV PR) |

**Risks that have passed**, with what was done about them:

| Risk | Mitigation |
|---|---|
| Identifier migration breaks live selectors | full kind rebuild in 0.3b; backups taken in 0.1 |
| The organization rename breaks image pulls (`ghcr.io/archistrate` answers 404) | R.1 in the same sitting as R.0; anonymous pull check and database backup before its merge |
| The Phase K/C detour delays the MVP | both phases have done-when checks and are off the critical path; E.2 resumes after them; K.6 splits per theme if needed |

---

## 8. Status tracker
| Step | Status | Notes |
|---|---|---|
| 0.1 | done (2026-12-12) | branch `se3/autonomous_0_1`. [move-manifest.md](move-manifest.md) + [identifier-inventory.md](identifier-inventory.md); workstation backups in `~/backups/devenv-preflight-2026-12-12/`. Follow-ups resolved: no `rustfs-data` exists on the remote host yet (RustFS never deployed there), and `tls.*` were deleted from the workstation (the script path fix is in 0.3a). |
| 0.1b | done (2026-12-12) | Remote kind (Mac mini, 4 arm64 nodes) recreated 2026-12-12 23:43Z at `main` `a86bf48`. All 17 ApplicationSets (the include list gained `kind-integrations` after this step was written) and 141/141 apps are Synced/Healthy. Argo CD, kagent and Grafana redirect to the Keycloak `platform` realm. All 6 CNPG clusters show `ARCHIVE=True` with a first backup to RustFS. |
| 0.2 | done (2026-12-12) | Transferred + renamed to `archistrate/archistrate-platform` (D1/D2 revised to `archistrate-*`; org on Team; Argo CD uses a fine-grained read token because of the org's 366-day classic-PAT policy). The workstation clone has moved. #122 merged, and `helm-validate`/`terraform-validate` passed on `main` `706426d` once the org Actions policy allowed GitHub-created actions plus an explicit third-party list. Carried over: a fine-grained `MIRROR_IMAGES_PR_TOKEN` (needed before 0.3a mirrors images) and the Mac mini remote. See [handoffs/0.2.md](handoffs/0.2.md). |
| 0.3a | done (2026-12-13) | merged as #125 inside 0.3b; branch `se3/0.3a-identifier-migration`. Identifiers rewritten (387 files), TLS out of tree, `deploy-argo-cd.sh` requires `ARGOCD_REPO_TOKEN`; helm/terraform validation and the GHCR mirror/build pass. #123 merged too early and was reverted (#124). Merge only inside 0.3b, after the old cluster is deleted. See [handoffs/0.3a.md](handoffs/0.3a.md). |
| 0.3b | done (2026-12-13) | 0.3a merged as #125; Mac clone renamed; full rebuild from `main`: 17/17 ApplicationSets, 141/141 Synced/Healthy, all 6 DBs restored from RustFS and archiving, SSO OK, RAG agent answers. `golang-adk` had to be made public. #126 replaced the deprecated OpenAI `gpt-5`/`gpt-5-mini` pins; #127 fixed the opensearch-config connector update. See [handoffs/0.3b.md](handoffs/0.3b.md). |
| 0.4 | done (2026-12-13) | merged as #129. Private `senglehardt/devenv` created: 45 commits (44 carried over from 2024-12-23 with pre-move paths, plus a split-fixes commit; tip tree = manifest devenv set). Cloned to `~/repos/devenv`, `python/.venv` recreated there and removed from the platform clone; the workspace now opens from devenv and adds `../../../archistrate-platform`. Moved paths removed from the platform, operator CLIs → `scripts/prereqs/`, refs rewritten. `deprecated/` re-audit: 45 files, all platform → stays; ~30 stale doc paths into it fixed. Carried over: verify the Mac mini clone's `origin` is `git@github.com:archistrate/archistrate-platform.git` (needs a shell on the Mac). |
| 0.5 | done (2026-12-13) | merged as #131. README, `AGENTS.md`, `.github/copilot-instructions.md`, `CODEOWNERS`, `SECURITY.md`, retro ADRs 0001–0005 in `docs/adr/`. New always-run `ci.yml` gate (`ci-ok`; #131 ran both validations through it, all green). Ruleset `main` (id 29433796) applied from `.github/rulesets/main.json`. Private vulnerability reporting is public-repo-only, so it moves to 0.8. Plan additions: 0.8, 1.0, 11.0, Phase S. See [handoffs/0.5.md](handoffs/0.5.md). |
| 0.6a | done (2026-12-13) | merged as #133 (branch `se3/0.6-arm64-readiness`). 0.6 split (hostname move → 0.6b). arm64 audit: 63/63 upstream sources, 67/67 GHCR mirrors and 77/77 node images are arm64; gVisor actors run on arm64. `mirror-images.sh` now rejects single-arch sources and copies with `skopeo --all`; `build-images.sh` defaults to multi-arch. Docker Desktop kept ([ADR 0006](../adr/0006-mac-container-vm.md)); kind scripts are macOS-safe. Mac clone `origin` verified (0.4 carry-over). See [handoffs/0.6a.md](handoffs/0.6a.md). |
| 0.6b | done (2026-12-18) | merged as #134 (branch `se3/0.6b-kind-hostnames`). `*.local` → `*.kind.archistrate.dev`; a per-machine local CA (name-constrained) signs the gateway cert, trusted via `use-cluster.sh trust-ca`. Mac rebuilt from the branch at 40 GiB: 140/140 Synced/Healthy, zero `exec format error`/`ImagePullBackOff`, all 6 DBs restored from RustFS, and a full Keycloak login works on all 10 web UIs. Fixed on the way: CNPG generations lost on the revision switch (new `cnpg-backups.sh reapply`), Substrate and RustFS trust seeding (broken since 0.3a), `ARGOCD_TARGET_REVISION` branch pinning, realm sync of `argocd` client URLs after a DB restore, and an early check for placeholder tokens. See [handoffs/0.6b.md](handoffs/0.6b.md). |
| 0.7 | done (2026-12-18) | #136 and #138 (#138 also carried the docs of the closed #137). `*.kind.archistrate.dev` A → Mac LAN IP (DNS only); Let's Encrypt wildcard on the gateway via Cloudflare DNS-01, issued by the bootstrap (new `deploy-cert-manager.sh` seeder; the token is checked before the cluster is deleted) and restored from a saved copy on rebuilds. All 8 kind OIDC clients now verify TLS (no skip-verify). Cloudflare Tunnel serves `github-webhooks.archistrate.dev`; token rotated. GitHub org domain verified. Open: point the tunnel route at the webhook receiver once it exists. See [handoffs/0.7.md](handoffs/0.7.md). |
| 0.8a | done (2026-12-19) | merged as #140 (branch `se3/0.8a-license`). 0.8 split into 0.8a/b/c (portable quickstart before the public flip). [ADR 0007](../adr/0007-licensing.md) accepted: Apache-2.0 (docs too), DCO, `TRADEMARKS.md`; workloads license decided at E.0. `NOTICE` + `THIRD_PARTY_NOTICES.md` (26 charts, 64 mirrored + 4 built images; Grafana AGPL unmodified; `claude-harness` mirror stays private). History scan of all refs: 0 verified secrets (one dead OpenAI key in #4, not rewritten). 0.8c gates added. See [handoffs/0.8a.md](handoffs/0.8a.md). |
| 0.8b1 | done (2026-12-19) | branch `se3/0.8b-quickstart` (merged). 0.8b split into 0.8b1 / 0.8b2. [`quickstart.sh`](../../kind/scripts/quickstart.sh) + [QUICKSTART.md](../../QUICKSTART.md): full set by default, `--without` cascades. The local CA is trusted in-cluster (trust-manager Bundle `kind-gateway-ca`, 9 OIDC clients); owner tokens are optional; one managed `/etc/hosts` block; the owner profile moved to devenv. Mac, fresh clone with only repo/GHCR tokens: 140/140 Synced/Healthy, Keycloak login on all 10 UIs. The Mac now runs the stranger cluster. See [handoffs/0.8b1.md](handoffs/0.8b1.md). |
| 0.8b2 | done (2026-12-20) | branch `se3/0.8b2-archistrate-rename` (merged). Cluster `archistrate`, `archistrate-gateway`, `archistrate-tls` (90 files). Mac owner rebuild: Let's Encrypt, 140/140 Synced/Healthy, 6 DBs restored and archiving, Keycloak login on all 10 UIs. The 0.8b1 pre-delete backups of 3 DBs lacked their end WAL: restored by PITR (kagent to 2026-12-18 22:35Z). `cnpg-backups.sh backup` now waits for the end WAL. Owner: re-point the tunnel route to `archistrate-gateway`. See [handoffs/0.8b2.md](handoffs/0.8b2.md). |
| 0.8c1 | done (2026-12-24) | READMEs, language bar, descriptions, organization profile. The trademark policy waits in an open draft PR in each repo. |
| 0.8c2 | done (2026-12-24) | generated vaults for keycloak, agentgateway, argo-workflows and kafka; CI rejects `change-me`; rotated on the owner's cluster, 162/162 Synced/Healthy. Cleanups left, see the step. |
| 0.8c3 | flip done (2026-12-24), rest **postponed** | public since 2026-12-24. Left: revoke two read tokens, the stranger check. Can be picked up at any time; nothing waits for it (owner, 2026-12-29). Updated in 1.2d: the friend needs only `QUICKSTART.md` |
| 0.8d | **postponed** | the web UIs from the phone, over a VPN. Can be picked up at any time; nothing waits for it (owner, 2026-12-29) |
| 0.9a | done (2026-12-26) | merged as #15 and karchistrate/karchistrate-workloads#35. `scripts/verify-all.sh`, the lock, a throwaway publisher for `04-registry`; platform: `oauth-smoke-test.sh` fails unless it reads its own messages back. Full run on the Mac: 14 of 14 suites, 569 checks, 87 minutes; `--quick`: 60. A grant taken away failed only `04-registry`. Fixed: `08-approval-gate` depended on the model's exact words. [Handoff](handoffs/0.9a.md) |
| 0.9b | done (2026-12-29) | merged as #18 and karchistrate/karchistrate-workloads#37. `scripts/weekly-run.sh`, a systemd user timer and one public GitHub issue with names only. A grant taken away failed only `04-registry` and was reported (karchistrate/karchistrate-workloads#36); restored, the same suites passed. Timer enabled on 2026-12-29; the first run is on Sunday, 2027-01-03. [Handoff](handoffs/0.9b.md) |
| 0.9c | done (2026-12-29) | merged as #19 and karchistrate/karchistrate-workloads#38, fix #39, docs #21. `scripts/live-verify.sh`: `/live-verify <commit>` on a pull request runs the suites of the changed paths and posts the status `live-verify`. A platform commit is pinned and always undone; upgrades that can't be undone are refused. On the Mac: 155 Applications pinned in 1 min 40 s, restored in 30 s; after `kill -9` the guard restored `main` when the lock ran out. First status: `success` on #21. The timer stays off (owner's decision): sessions run live-verify themselves. [Handoff](handoffs/0.9c.md) |
| 0.9d | done (2026-12-29) | karchistrate/karchistrate-workloads#40 and the PR of the same branch here. `scripts/fresh-run.sh`: a kind cluster from nothing on the workstation, the suites that fit, then everything is deleted. `main` passed with the core tiers in 14 minutes. A removed database password and a removed client secret each failed it, and both refusals work. On the Mac, 11 of 14 suites passed; the other 3 failed for reasons outside this step and passed when run again. The timer is installed but off until the merge; the owner enables it. [Handoff](handoffs/0.9d.md) |
| 0.10 | in review (2026-12-30) | karchistrate/karchistrate-workloads#44 (branch `se3/maintenance-rust-1.101`). Not deployed or tested on a cluster; the weekly run on Sunday, 2027-01-03, does that. |
| E.0 | done (2026-12-19) | merged as #145 (branch `se3/E.0-workloads-examples`); workloads fixes in archistrate-workloads#1; round-trip re-run from workloads `main` `37a528b`. Private `archistrate/archistrate-workloads` (Apache-2.0 + DCO, its ADR 0001), §3.2 layout, CI `ci-ok` (shellcheck, yamllint, kind/dev/prod render + kubeconform, Rust when present), ruleset `main`. `examples/_lib` + `00-smoke`: deploy/verify (3 negative AppProject checks)/teardown round-trip with zero leftovers on the Mac. Kind-only `examples` AppProject live (Helm rev 3). Argo CD reads the workloads repo with the platform's fine-grained token (extended to the repo). Spike → 1.4b. See [handoffs/E.0.md](handoffs/E.0.md). |
| E.1a | done (2026-12-19) | merged as #148 (branch `se3/E.1a-kagent-app-namespaces`); root re-enabled, 141/141 Synced/Healthy on `main`. [ADR 0008](../adr/0008-kagent-agents-in-application-namespaces.md) **Accepted**. Platform-owned agent namespace `ex-01-hello-agent` (kagent prereq + watch list), Substrate grant, `kagent/shared-openai`, Harness/WorkerPool in the `examples` whitelist and `ex-*` in the `kind` project (found in the build; Helm rev 5). Mac: a scratch Agent answered a `kagent-users`-only throwaway user through `invoke-agent-as.sh`; no extra NetworkPolicy. Teardown finding: sessions pin actor templates and tags (→ E.1b). See [handoffs/E.1a.md](handoffs/E.1a.md). |
| E.1b | done (2026-12-20) | merged as #149 + archistrate/archistrate-workloads#2 (branches `se3/E.1b-hello-agent`). Workloads `examples/01-hello-agent`: Argo CD syncs SA + WorkerPool + Harness + Agent (`kagent/shared-openai`) into `ex-01-hello-agent`; throwaway user `ex-01-hello-agent` (`kagent-users`, password in a labelled Secret); new `_lib/substrate.sh`, `_lib/kagent.sh`. Platform: `scripts/kagent/sessions-as.sh` (list/delete a user's sessions via `/mcp`), sign-in shared with `invoke-agent-as.sh`. Mac: deploy → verify (10/10, incl. 2 negative 401s) → teardown (sessions first; template, golden tag, session actor and worker pod gone in ~15 s) → zero leftovers; teardown idempotent. Golden tags are named by uid (`status.actorTemplateUid`). See [handoffs/E.1b.md](handoffs/E.1b.md). |
| E.2 | done (2026-12-23) | branches `se3/E.2-mcp-actor-jwt` in both repos (build and verify sessions). Platform (kind only): agent namespace `ex-02-mcp-actor-jwt` with `substrate-ca-bundle`, the watch-list entry and the Substrate grant. Workloads: `examples/02-mcp-actor-jwt`, a Rust MCP server (rmcp) behind agentgateway; `verify.sh` tests layers 2–4 from raw Substrate actors instead of trusting the model. Its own Cargo workspace, so 11-kafka-markets isn't rebuilt (workloads ADR 0002, decision 10). Mac: deploy 44 s → verify **20/20** (read works; write refused by agentgateway with 400; direct calls blocked) → teardown 56 s, zero leftovers, idempotent; `01-hello-agent` still 10/10. No fixes and no `helm upgrade` needed; only `k8s-credential-provider` and `kagent-controller` were replaced. Three live apps track the branch until the merge. See [handoffs/E.2.md](handoffs/E.2.md). |
| E.3 | done (2026-12-23) | branches `se3/E.3-per-user-tools` in both repos (build and verify sessions). Platform (kind only): agent namespace `ex-03-per-user-tools`, the watch-list entry and the Substrate grant. Workloads: `examples/03-per-user-tools`, one Agent that forwards each user's Keycloak token to a Rust MCP server; agentgateway allows tools per realm role, and a user without one gets 403. Finding: a realm role reaches `jwt.groups` only if client scope `microprofile-jwt` maps it. Mac: deploy 43 s → verify **22/22** (alice sees and calls the tools; bob gets 403, also without the model) → teardown 94 s, zero leftovers, idempotent; `01-hello-agent` still 10/10. One fix, in `02-mcp-actor-jwt`: teardown deletes the probe pod of an interrupted verify (still 20/20). No `helm upgrade` needed; only `k8s-credential-provider` and `kagent-controller` were replaced. Three live apps track the branch until the merge. See [handoffs/E.3.md](handoffs/E.3.md). |
| E.4 | done (2026-12-23) | branches `se3/E.4-registry` in both repos (build and verify sessions). Platform (kind only): agent namespace `ex-04-registry`, its watch-list entry and Substrate grant, and its atespace on Agent Registry's actor route. Workloads: `examples/04-registry` publishes example 02's server and agent (device-flow token), and a second agent finds them through the read-only registry MCP server as itself. `_lib/registry.sh` checks each entry's status, because `/v0/apply` answers 200 even when an entry fails. Mac: deploy → verify **19/19** (the agent names both entries; a reader's publish gets 403, an actor's 401) → teardown, entries gone and zero leftovers. Three small workloads fixes: 02's `probe_cleanup` used directly, README output, a lint suppression. No `helm upgrade` needed; only `k8s-credential-provider` and `kagent-controller` were replaced. Four live apps track the branch until the merge. See [handoffs/E.4.md](handoffs/E.4.md). |
| E.5 | done (2026-12-23) | branches `se3/E.5-edge-exposure` in both repos (build and verify sessions). Platform (kind only): agent namespace `ex-05-edge-exposure`, its watch-list entry and Substrate grant; `kagent/manifests/edge-agents.yaml` (two ReferenceGrants, and the route from agentgateway to this one Agent); `GatewayExtension` and `TrafficPolicy` in the `examples` AppProject (`helm upgrade argocd`, revision 9); the hostname `ex-05-edge`. Workloads: `examples/05-edge-exposure`, a read-only Rust MCP server and an Agent's A2A endpoint on kgateway, with an audience, a realm role and a device-flow client. Mac: deploy 49 s → verify **22/22** from the workstation (alice reaches both; no token, a forged one, another audience, a user without the role and direct calls are refused) → teardown 47 s, zero leftovers, idempotent. The routes were never open without their policy during a deploy or teardown, and the Cloudflare tunnel doesn't serve the hostname. One fix: the platform's policy for the Agent syncs before its route. `01-hello-agent` still 10/10; example 11's console sign-in works. Four live apps track the branch until the merge. See [handoffs/E.5.md](handoffs/E.5.md). |
| E.6 | done (2026-12-23) | branches `se3/E.6-egress-and-secrets` in both repos (build and verify sessions). Platform (kind only): agent namespace `ex-06-egress-and-secrets`, its watch-list entry and Substrate grant, plus a Role that lets Substrate's credential provider read one Secret of that namespace (`resourceNames`). Workloads: `examples/06-egress-and-secrets`, an Agent that calls dummyjson.com with a throwaway token it never holds; no image. Mac: deploy 22 s → verify **29/29** (the real model names the token's user; the token is in no environment, file, log or answer; every other site and IP address is blocked) → teardown 77 s, zero leftovers, idempotent, and Ctrl-C during verify leaves nothing. Three small fixes, all in the example: the token scan missed a token at the end of a file without a newline. No `helm upgrade`. See [handoffs/E.6.md](handoffs/E.6.md). |
| E.7a | done (2026-12-23) | branches `se3/E.7-ambient-agent` in both repos (build and verify sessions). E.7 split into a (events) and b (schedule). Platform (kind only): agent namespace `ex-07-ambient-agent`, its watch-list entry and Substrate grant, Kafka grants, the three Argo Events kinds in the `examples` whitelist (`helm upgrade argocd`, revision 10), and a platform-owned route to one Agent for one Keycloak client with a rate limit (ADR 0008 decision 6). Workloads: `examples/07-ambient-agent`, Argo Events and a Rust `waker`; duplicates and retries start no second run, what fails goes to a dead-letter topic. Mac: deploy 37 s → verify **19/19**, twice → teardown 26 to 70 s, zero leftovers, idempotent; no broker restarted; `01-hello-agent` still 10/10. One fix: teardown deletes the consumer group. Five live apps track the branch until the merge. See [handoffs/E.7a.md](handoffs/E.7a.md). |
| E.7b | done (2026-12-24) | branches `se3/E.7b-scheduled-agent` in both repos (build and verify sessions). Owner decision: an Argo Events calendar (Mondays 06:00 UTC) in front of the `waker`, not kagent's `ScheduledRunService` (ADR 0008 decision 6): same identity, route and rate limit, in Git, no new grant. One slot is one run. Mac: deploy 22 s → verify **23/23** (E.7a's 19 and 4 new; two ticks of one slot gave one kagent session; the real model answered) → teardown 46 s, zero leftovers, idempotent; Ctrl-C during verify deletes `schedule-now`, and Argo CD leaves it alone. No fixes, no `helm upgrade`, no platform app touched. Not proven: a real Monday tick. See [handoffs/E.7b.md](handoffs/E.7b.md). |
| E.8 | done (2026-12-24) | branches `se3/E.8-approval-gate` in both repos (build and verify sessions). Platform (kind only): [ADR 0011](../adr/0011-approval-gates-for-application-workflows.md), agent namespace `ex-08-approval-gate`, gate namespace `ex-08-approval-gate-workflows` with an approver account, two admission policies and a quota (`kind-argo-workflows-approval-gates`), `WorkflowTemplate` in the `examples` whitelist (`helm upgrade argocd`, revision 11). Workloads: `examples/08-approval-gate`, one Rust binary (MCP tool, notify, publish) and ntfy. Mac: deploy 46 s → verify **52/52** with the full 30 minutes (nothing is published without a person; the agent and the tool server can't approve, change or forge a request; the same request publishes once) → the owner's approval in a browser → teardown 60 s, zero leftovers, idempotent; `02-mcp-actor-jwt` still 20/20, `spark-platform-smoke` succeeded. One fix: the route syncs after its policy. Merged as #187 + archistrate/archistrate-workloads#26. Then, on `se3/E.8-approval-form`: the approval form asks `approve-or-reject` and starts with `choose`, because the owner overlooked the preselected `reject` twice (`verify.sh` **53/53**). See [handoffs/E.8.md](handoffs/E.8.md). |
| E.9 | not started | after 1.8; needs the tenancy of 1.2–1.4 |
| E.10 | not started | after E.9; `10-opensearch-notes`, added by the owner on 2027-01-01. The optional step that had this number is E.11 |
| R.0 | done (2026-12-26) | organization `karchistrate`, the empty organization `archistrate` holds the old name, repos renamed, old SSH and HTTPS URLs redirect, rulesets and secrets kept, 163/163 Synced/Healthy; mirrors in `~/backups/karchistrate-pre-rename-2026-12-26/`. Display name and organization profile updated; the owner did the trademark search |
| R.1 | done (2026-12-26) | #9 and karchistrate/karchistrate-workloads#33 merged after a backup of all 6 databases; Argo CD's own image through the bootstrap `helm upgrade` (revision 13). About 5 minutes to 163/163 Synced/Healthy; only finished Jobs still name the old registry. `cnpg-backups.sh backup` timed out on the idle `kagent-db`: `select pg_switch_wal()` archived its end WAL. Do the same in R.4 |
| R.2 | done (2026-12-26) | `.com` and `.io`, with and without `www`: 301 to `https://karchistrate.dev`, path and query kept. `karchistrate.dev` and `www`: 302 to the GitHub organization until there is a website. Domain verified on GitHub and set as the website of the organization and both repos. The API token's new zone moved to R.4 |
| R.3 | done (2026-12-29) | merged inside R.4: #24, karchistrate/karchistrate-workloads#41 and senglehardt/devenv#6. Every workloads image rebuilt and pinned. The trademark drafts were left alone. See [handoffs/R.3.md](handoffs/R.3.md). |
| R.4 | done (2026-12-29) | cluster `karchistrate`, rebuilt from `main` in 36 minutes: 162/162 Synced/Healthy, all 6 DBs restored and archiving, sign-in OK on 10 UIs, Let's Encrypt, tunnel route moved, no old name left. Full run: 14 of 14 suites, 569 checks, the same as the baseline. See [handoffs/R.4.md](handoffs/R.4.md). |
| R.5 | done (2026-12-30) | old worktrees, clones, units, CA and safety copy deleted, clones renamed, `.dev`/`.io`/`.ai` of the old name redirect to `karchistrate.dev`. Full run through the renamed weekly unit: 14 of 14 suites, 569 checks, the same as R.4; its timer is on. See [handoffs/R.5.md](handoffs/R.5.md). |
| K.0 | done (2026-12-20) | approved by the owner; merged as #152 + archistrate/archistrate-workloads#3 (branches `se3/K.0-kafka-markets-design`). Workloads `examples/11-kafka-markets/DESIGN.md` + ADR 0002 (images: native amd64/arm64, tags = hash of the inputs, digest pins with no bot token) + ADR 0003 (Kafka clients and event contracts), both Accepted. Owner decisions (DESIGN §12): chapters confirmed; 10×, with a configurable universe (★ 100) and rate; Iceberg access limited to the example's namespace; new platform ADR 0010 (0009 is C.0's); Cruise Control as a runtime switch, off by default; a separate **Lab** area in the console for every parameter and start/stop of producers and consumers (K.3–K.5; PLAN Phase K aligned). Live Mac: ≈ 9 GiB memory free, Kafka at 27 MiB/broker. Anchor changes: realm roles `kafka-viewer`/`kafka-admin`, `.v1` on every topic and DLQs per source topic, `ex11.lab.state.v1`, `partitioner=murmur2_random`, deterministic sink rotation, `linger.ms` 500 (measured), console structural ACLs only on `ex11.scratch.`, Spark in a platform-owned example namespace. Platform PRs P1–P9 (K.1: P1–P7 + ADR 0010). Refined the same day: break-it experiments (bounded runs, 8 lab consumers, event timeline, the owner's six themes, worked example G6 in K.4) and `ch-sink` as K.7's third ClickHouse path. See [handoffs/K.0.md](handoffs/K.0.md). |
| K.1 | done (2026-12-20) | merged as #153 + archistrate/archistrate-workloads#4 (branches `se3/K.1-kafka-markets-grants`, `se3/K.1-kafka-markets-generator`). Platform P1–P7 + [ADR 0010](../adr/0010-data-plane-grants-for-application-namespaces.md) (found live: Argo CD needs a platform Role for the Spark chart's ServiceAccount in the namespace); brokers didn't roll; `helm upgrade argocd` rev 6; realm synced. Workloads: Rust workspace, `market-sim` (GBM + factor model + jumps, deterministic, 4 delivery modes, restart replay, bounded runs), `ex11-lab`, 8 schemas, the first image pipeline (native amd64/arm64, `inputs-<hash>`, digest pins, CI check). Owner decision: `rate` is the wall rate at 10×. Mac: deploy → verify 19/19 (4 negative) → restart resumed from its checkpoint → teardown, zero leftovers. After the merge (checked 2026-12-20): root re-enabled, no app pinned to a branch, 141/141 Synced/Healthy on `main`, `kafka-lab` in the workstation's hosts block. See [handoffs/K.1.md](handoffs/K.1.md). |
| K.2a | done (2026-12-20) | merged as #155 + archistrate/archistrate-workloads#6 (branches `se3/K.2-kafka-metrics`, `se3/K.2-kafka-console`). K.2 split into K.2a/K.2b (owner). Image build cache (cargo-chef + GHA cache, `main` warms it; owner: release builds everywhere, no LTO): warm rebuild 1.6–2.5 min/arch vs 7–8.5 cold. P8: metrics reporter + Kafka Exporter (brokers rolled once), dashboards, PodMonitor, Prometheus grant (ADR 0010 monitoring row). Console: Rust BFF + React SPA behind oauth2-proxy at `kafka-lab`; Mac: deploy 58 s → verify **34/34** (viewer walks cluster → topic → partition; nobody 403; BFF 401 ×3) → teardown 35 s, zero leftovers, idempotent. Found: reporter labels sanitize `.`→`_`; KRaft metadata's controller id is random (UI shows the quorum leader). After the merge (checked 2026-12-20): root re-enabled, no app pinned to a branch, 143/143 Synced/Healthy on `main` (141 + the two P8 elements), the brokers didn't roll again; the example redeployed from workloads `main` verifies 34/34 and is left running for the owner. Workloads `main`'s images run warmed the build cache for both images × arches (cache-only, nothing pushed). See [handoffs/K.2a.md](handoffs/K.2a.md). |
| K.2b | done (2026-12-20) | merged as #157 + archistrate/archistrate-workloads#7 (branches `se3/K.2b-*`). Workloads only (no platform change): messages (offset, time, key → murmur2 partition, bounded filter, schema check per record), live tail (SSE at `/api/tail/`, `assign` without a group, buffer 1,000, 3 per user), consumer groups (classic and KIP-848: members, target assignment, live lag per partition, Kafka Exporter history), schema and ACL views. Group calls go through `rdkafka-sys` in `ex11-common::groups`; `ex11-lab list`/`cleanup` use them too, so teardown also deletes consumer-protocol groups. Found: Envoy's 15 s default route timeout (tail path gets 960 s), and librdkafka's 64 MiB prefetch OOM-killed a 128 Mi Job. Mac: deploy 47 s → verify **54/54** → teardown 45 s, zero leftovers, idempotent; a fresh deploy verifies again. After the merge (checked 2026-12-21): no app pinned to a branch, 143/143 Synced/Healthy; from workloads `main` `d497737`: deploy 40 s → verify **54/54** → teardown, zero leftovers (the example stays torn down, as the owner left it). See [handoffs/K.2b.md](handoffs/K.2b.md). |
| K.3a | done (2026-12-21) | merged as #159 + archistrate/archistrate-workloads#8 (branches `se3/K.3a-kafka-console-admin`); closed in the same PR, no follow-up. K.3 split into K.3a/K.3b (owner). Workloads only (no platform change): admin actions in context for `kafka-admin` (create/alter/grow/produce/delete scratch topics within DESIGN §3.2's caps and 64 MiB budget, DeleteRecords on any `ex11.*` topic but the audit topic, offset resets of an empty group with a preview), quotas read-only, one `audit.v1` record per attempt (`ok`/`error`/`denied`), CSRF header and typed confirmations checked by the BFF. Found: librdkafka producers auto-create topics by default (a deleted scratch topic came back after 4 min 16 s, unbounded), now off for every ex11 producer (workloads ADR 0003 amended); AlterConfigs replaces all overrides (the BFF merges). Mac: fresh deploy 50 s → verify **71/71** → teardown, zero leftovers. See [handoffs/K.3a.md](handoffs/K.3a.md). |
| K.3b | done (2026-12-21) | merged as #160 + archistrate/archistrate-workloads#9 (branches `se3/K.3b-kafka-console-lab`); closed in the same PR, no follow-up. Workloads only (no platform change). The **Lab** page: `market-sim`'s spec next to its status (generation vs observed, pending, heartbeat), a form built from `control.v1.json`, start/stop, presets, reset to the Git defaults (a tombstone), Platform read-only. Changes are `kafka-admin` only and audited (`lab-update`/`lab-preset`/`lab-reset`). The BFF checks each one with market-sim's own rules and requires a typed confirmation for disruptive fields. Found: market-sim ignored a reset until it restarted, and a tombstone lost the key's generation (now in an `ex11_generation` header). The schema accepted `acks` values market-sim rejects. `effective` showed the requested universe before it applied. Mac: fresh deploy 43 s → verify **83/83** → teardown, zero leftovers. A browser preset's universe applied at the next simulated day. See [handoffs/K.3b.md](handoffs/K.3b.md). |
| K.4a | done (2026-12-21) | merged as #161 + archistrate/archistrate-workloads#10 (branches `se3/K.4a-lake-sink-auditor`). K.4 split into K.4a/K.4b (owner); K.3b's PRs merged first. Workloads only (no platform change). `lake-sink`: trades → Parquet in RustFS (web identity), deterministic batches, commit after upload, DLQ, static membership, backpressure; `market-auditor`: `read_committed` from the simulated day's start, missing/duplicates/reordering, bars, latency, `/report`. Console: the Lake page (coverage vs committed offsets, Parquet preview) and both Lab panels. `deny.toml` allows ISC (owner). Found: `rd_kafka_offset_store` stores offset + 1 (a restart skipped a record), a static member blocks `DeleteGroups` for 45 s, the Rust SDK ignores `AWS_CA_BUNDLE`, a CA-file race in every ex11 process, Argo CD's Role needed `podmonitors`, the auditor OOMKilled on a busy-day replay (bounded fetches: 87 → 42 MB). Mac: fresh deploy 48 s → verify **106/106** → teardown 85 s, zero leftovers, 143/143 Synced/Healthy. verify.sh hardened against kind's VM clock drift (5 s) and stalled connections to the Mac. See [handoffs/K.4a.md](handoffs/K.4a.md). |
| K.4b | done (2026-12-21) | #163 + archistrate/archistrate-workloads#12 (branches `se3/K.4b-lab-consumers`; build and verify sessions). Workloads only (no platform change). `lab-consumer` ×8 (a supervisor's child worker: a crash is a real exit 137), commit `auto`/`before`/`after`/`transactional`, classic or KIP-848, static membership; BFF: instances, runs, timeline + evidence (`ex11-common::evidence`), brokers; SPA panels; `experiments/lib.sh` + `G6.sh`. Mac: deploy 58 s → verify **118/118** → teardown 90 s, zero leftovers, 143/143 Synced/Healthy. `G6.sh` with 100,000 events, stop/crash/pause/static on both protocols: zero gaps everywhere, duplicates 0 after a stop or pause, 145–1,612 after a crash; G6 from the Lab area in a browser: 0 duplicates, 0 gaps, reassignment 2.9 s. Found in the verify: the VM clock steps on resync (up to 14 s), gateway stalls (requests retried only when nothing was sent), a never-crashed worker at 75 Mi of 96 Mi (`MALLOC_ARENA_MAX=2`: ~26 Mi). Open: KIP-848 crash → reassignment 62 s against a 45 s session; KRaft controller churn on the Mac. See [handoffs/K.4b.md](handoffs/K.4b.md). |
| K.5a | done (2026-12-22) | branches `se3/K.5a-spark-bars` (build and verify sessions). Workloads: `spark/bars_stream.py` (ConfigMap): trades → dedup within the watermark → 1-min OHLCV + VWAP in Iceberg `lakehouse.ex11_markets.bars_1m` and on `ex11.markets.bars.1m.v1`, S3 checkpoints per query and name, driver progress; `_lib/polaris.sh` (namespace + writer/reader principals on it only); the BFF creates/deletes the `SparkApplication` (Lab panel, audited) and reads Iceberg from Polaris. Platform: kind Polaris catalog `kmsUnavailable` (RustFS STS rejected the `kms:Decrypt` statement Polaris adds to read-only vends) and the Spark operator pod's `watched-namespaces` annotation (the operator reads the list only at start and had never watched `ex-11-kafka-markets`). Found in the verify too: Argo CD's Role needed `configmaps`; Keycloak applies `microprofile-jwt` only to holders of its mapped roles, so each Polaris client gets its own `groups` mapper; the first spec change didn't show as pending (generation 0 twice). Mac: fresh deploy 97 s → verify **137/137** → teardown 105 s, zero leftovers, 143/143 Synced/Healthy. S3: driver kill, 0 duplicates; R2: `latest` after 60 s down left 19 minutes without a bar, `earliest` 177 duplicates; B5: batches ≤ 500. Found in the build: no pandas/pyarrow in the platform image (K.5b: interval-join fallback). See [handoffs/K.5a.md](handoffs/K.5a.md). |
| K.5b | done (2026-12-22) | branches `se3/K.5b-spread-reconcile` (build and verify sessions; workloads; platform = plan + handoff only). A third query of the bars stream: every trade as-of its latest quote (≤ 120 simulated s) and the effective spread in Iceberg `trade_spreads`, over sliding windows (interval join measured at 38–78 s per 20,000 trades near the open, windows 6–12 s). A per-batch ledger on S3 (Spark's counters end with the driver). `bars_batch.py` + `reconcile.py`: which trades were late is computed from the ledger, checked per batch against `numRowsDroppedByWatermark`, and has to explain every differing bar. Console: `spark-reconcile` runs, reports and panel; `spark.max_concurrent` 1 enforced. Local, with the real simulator, sink, Kafka and RustFS: a clean day equal on 21,198 bars; with 10% late events difference 327 = dropped 327, 0 unexplained. Mac: fresh deploy 65 s → verify **153/153** → teardown 106 s, zero leftovers, 143/143 Synced/Healthy; clean window 2,119 bars equal; S1 difference 71 = dropped 71, 0 unexplained; a run from the Lab area in a browser. Found in the verify: a Spark restart slower than Envoy's 15 s route timeout left the stream deleted and unaudited (the BFF now finishes it; 150 s for that route); verify.sh's reconcile helper ignored its filter. Open: the Mac mini sleeps about every 48 s when idle, the likely cause of K.4b's churn, clock and auth issues: set `pmset` before K.6. See [handoffs/K.5b.md](handoffs/K.5b.md). |
| K.5c | done (2026-12-23) | branch `se3/K.5c-spark-token-renewal` (platform only). The failure was real: on both paths the first commit after the token's 5 minutes failed, because Keycloak refuses Iceberg's token exchange. `token-exchange-enabled=false` in all six files; `scripts/spark/check-token-renewal.sh` (commits at 0, 6 and 11 minutes) fails before and passes after, through `spark-submit` and Spark Connect; `validate-helm.sh` rejects one property without the other. Smoke passes. Spark Connect isn't deployed on kind, so the check starts a temporary server. dev/prod untested. The live `kind-spark-argo-workflows` tracks the branch until the merge. See [handoffs/K.5c.md](handoffs/K.5c.md). |
| K.6a | done (2026-12-22) | branches `se3/K.6a-experiments` (build and verify sessions; workloads; platform = plan + handoff only). 29 experiment scripts next to G6 (partitioning, groups, backpressure, delivery, replay, state, admin) on a shared framework (evidence as JSON, claims as predicates over it, every change undone), `run-all.sh`, `LAB.md` with the runs worth keeping. Mac: all 30 held, 17 of them again after a clean redeploy; final commit: fresh deploy 57 s → verify **153/153** → teardown 109 s, zero leftovers, 143/143 Synced/Healthy. Found in the verify: the bars stream died every 5 minutes and recovered unnoticed (Iceberg's token exchange, refused by Keycloak; now `token-exchange-enabled=false`); kindnet's NetworkPolicy doesn't cut established connections and a forced pod delete is a clean stop, so faults are now a network cut from an ephemeral container, then the delete; no sizes in the console for topics with a hyphen; four checks that measured the wrong thing (S2, G5, B6, O3); a race in the scripts' lag sampler. Open: the platform's own Spark defaults probably have the same token problem (untested); K.6b needs a real broker crash, not a pod delete. See [handoffs/K.6a.md](handoffs/K.6a.md). |
| K.6b | done (2026-12-22) | branches `se3/K.6b-cruise-control` (platform, P9) and `se3/K.6b-broker-failures` (workloads), build and verify sessions; merged. P9: `scripts/kafka/cruise-control.sh on\|off\|status` lists a kustomize component on the generated Application; the ApplicationSet keeps it, RollingSync never syncs it (argo-cd#30556), so the script starts the sync and the Git-switch fallback isn't needed. D1, D2, O1, O2, O4 on `experiments/brokers.sh`, gated by `EX11_DISRUPTIVE=1`, with a restore that runs on failure, Ctrl-C and SIGKILL (watchdog), and `restore-brokers.sh --check`. Mac: clean deploy → verify **154/154** → broker experiments **5/5** → zero leftovers, `kind-kafka` back on `main`, 145/145 Synced/Healthy, Data Prepper's group back after each one. Corrected hypotheses: a crashed broker stops acks=all on every partition, until it is fenced (≈ 8 s) or its restarted process follows again (≈ 4–5 s), whichever comes first; two brokers down give `NOT_ENOUGH_REPLICAS` only after a clean stop; Cruise Control can't see a hot partition. Open: why Data Prepper got stuck on 2026-12-20. See [handoffs/K.6b.md](handoffs/K.6b.md). |
| K.7a | done (2026-12-23) | branches `se3/K.7a-clickhouse-sink` in both repos (build and verify sessions). Platform: database `ex11_markets`, three users, the trades collection and the network grant (kind only). Workloads: `ch-sink` on lake-sink's framework (now `ex11_common::sink`), the Kafka engine with live bars, the console's ClickHouse page, all optional (`EX11_CLICKHOUSE`). Mac: deploy 73 s → verify **214/214** → teardown 2 min, zero leftovers; with `EX11_CLICKHOUSE=0` **205/205**, zero leftovers; `check.sh --kafka --grant` 100/100; brokers not restarted; no fixes needed. Rows on both replicas after ~3 s (p50); both tables equal the auditor, also after `ch-sink` was killed and paused. In the build, under an accidental overload, the Kafka engine wrote 303 duplicates and `ch-sink` none. The live tiers track the branch until the merge. See [handoffs/K.7a.md](handoffs/K.7a.md). |
| K.7b | done (2026-12-23) | branches `se3/K.7b-kafka-connect` in both repos (build and verify sessions). **P10:** Strimzi watches the example's namespace (owner's OK), the `examples` project allows `KafkaConnect` and `KafkaConnector`, ClickHouse allows `KeeperMap` and has a user for the connector. Not planned: the namespace moved from the Spark tier to the Kafka tier (a fresh cluster would have deadlocked). Workloads: image `connect`, Component `manifests/connect` (`EX11_CONNECT`), the console's third path, experiment A3. Mac: deploy 2 min → verify **218/218** → teardown 2 min, zero leftovers; with `EX11_CONNECT=0` **215/215**, zero leftovers; A3 **8/8** with the Kafka engine's part; `check.sh --kafka --grant --lake --backup` **128/128**; brokers not restarted; Connect uses about 0.5 GiB, peak 0.83. A3: ch-sink is exact; the Connect sink is exactly-once while records keep coming, but stores the batch in flight twice if it crashes on a topic that goes quiet; at least once it wrote 1,943 rows twice under the same crashes; the Kafka engine 108. Fixed in the verify: A3's kill came too late on the Mac; Connect could start before its CA Secret and then waited 8 minutes; the ClickHouse restore drill failed for a database with a `KeeperMap` table. The annotation did save the namespace: Argo CD wanted to prune it. The live tiers track the branch until the merge. See [handoffs/K.7b.md](handoffs/K.7b.md). |
| C.0 | done (2026-12-22) | branch `se3/C.0-clickhouse-adr`. [ADR 0009](../adr/0009-clickhouse-product-design.md) **Accepted** by the owner (alpha operator with Altinity as the fallback, stated in the product README from C.1; trailing slash on the Polaris endpoint, noted where it is set): ClickHouse Operator 0.0.9 (explicit watch list, Altinity as exit), 26.8 LTS, hybrid model, Kafka engine, sizing 2.1 GiB requested / 3.9 GiB limits (fits next to the lab with one Spark application, not two). Tested on a throwaway local kind cluster, not only read in the docs. Corrected the plan: web identity can't work with RustFS; Polaris does vend on kind; 26.8 LTS breaks Iceberg reads through our Polaris without a workaround; 8443/9440 aren't mapped on the kind host, so clients use 443; Grafana OSS can't restrict a data source by role. See [handoffs/C.0.md](handoffs/C.0.md). |
| C.1 | done (2026-12-22) | branch `se3/C.1-clickhouse-operator` (build and verify sessions). ClickHouse Operator 0.0.9 tier for kind, dev and prod: both charts vendored, chart patch for per-namespace RBAC (the operator reads Secrets in `clickhouse` only), images, StorageClass, bootstrap wiring and health checks, an offline CR check in CI, and `platforms/clickhouse/README.md` with the Altinity fallback. Mac: Synced/Healthy ~30 s after the apply, Secret access in `clickhouse` and in none of the other 37 namespaces, 145/145 apps Synced/Healthy; no fixes needed. The live tier tracks the branch until the merge. See [handoffs/C.1.md](handoffs/C.1.md). |
| C.2a | done (2026-12-22) | branch `se3/C.2a-clickhouse-cluster` (build and verify sessions). The shared cluster for kind, dev and prod: 3 Keepers, 2 servers, TLS on every port that can have it, the access Job (roles, limits, users as SQL in Git), our own NetworkPolicies, vault seeding, and `scripts/clickhouse/check.sh` with every acceptance check. Found in the build: the operator's NetworkPolicies admit any pod that copies its label; Keeper's Raft traffic was plaintext; the operator's generated Secret would lock a re-created cluster out of its data. Mac: all waves in ~70 s, `check.sh --failover` **73/73**, no insert lost when a server and the Keeper leader were deleted or SIGKILLed, 150 of 151 apps Synced/Healthy (the paused root is OutOfSync until the merge). Found in the verify: Keeper's log cache defaults to 1 GiB, so minutes of small inserts (or days idle) made every table read-only and OOM-killed the Keepers in a loop while everything still showed Healthy; capped at 16 MiB in every environment, 384 MiB limit on kind (ADR 0009 "As built"). Open: C.2b needs alerts for exactly that. The live tier tracks the branch until the merge. See [handoffs/C.2a.md](handoffs/C.2a.md). |
| C.2b | done (2026-12-23) | branch `se3/C.2b-clickhouse-backups` (build and verify sessions). Daily native backups to S3 (weekly full, daily differential, whole weeks expire), `scripts/clickhouse/restore.sh` with a restore drill, Grafana's organization `ClickHouse` with Keycloak SSO, metrics, dashboards and alerts, for kind, dev and prod (Terraform bucket and roles). The collection `backups` has a generated name. Tested on a throwaway local kind cluster, including a lost database, the SSO matrix and alerts that fired. Found: a backup with default settings takes a small server's whole memory; ClickHouse logs the collection names (now masked); on EKS users could have switched on the servers' own identity (now locked). Mac: `check.sh` with every option **122/122**, no insert lost; a dropped database of 3.2M rows restored in place with equal hashes on both replicas; the owner checked SSO and both dashboards in a browser; K.7a's database unchanged; 156 of 157 apps Synced/Healthy (the paused root is OutOfSync until the merge). Fixed in the verify: the backup alert never fired if no backup had ever succeeded. The live tiers track the branch until the merge. See [handoffs/C.2b.md](handoffs/C.2b.md) |
| C.3 | done (2026-12-22) | branch `se3/C.3-clickhouse-kafka` (build and verify sessions). **The OAuth spike passed**: ClickHouse's Kafka engine signs in with a Keycloak token fetched through kgateway, token renewal included; no fallback needed. Keycloak client and KafkaUser `clickhouse`, one named collection per grant (optional last element), the ADR 0010 grant for applications, and `check.sh --kafka --grant`, for kind, dev and prod. Mac: `check.sh --kafka --grant` **100/100** and `--failover` 73/73, tokens renewed (consumers ran 9 and 11 minutes; tokens last 5), brokers not restarted, 152 of 153 apps Synced/Healthy (the paused root is OutOfSync until the merge); no fixes needed. Collection names are generated per cluster (C.2b and C.4 too). The live tier tracks the branch until the merge. [Handoff](handoffs/C.3.md) |
| C.4 | done (2026-12-23) | branch `se3/C.4-clickhouse-lake-clients` (build and verify sessions). ClickHouse reads the lakehouse: the database `lakehouse` (Iceberg through Polaris, Keycloak token, vended credentials) and `s3()` with a named collection; DBeaver/JDBC and `clickhouse-client` through kgateway on 443, with a personal SQL user; for kind, dev and prod (Terraform role). **Both risky parts passed, no fallback needed**: the Keycloak token at Polaris, and Iceberg reads with the trailing slash (404 without it). Found in the build: a lost replica got no traffic until the operator could copy `lakehouse` (fixed; it still needs Polaris at that moment); the access Job failed on an empty cluster (old bug of C.2a, fixed); the Keycloak operator removes a service account's realm roles with every change of the client, so the realm sync has to run after it. Mac: `check.sh` with every option **150/150**, no insert lost; the Spark smoke workflow passes with the slash, and both replicas count what Spark wrote; the owner connected with DBeaver. Found in the verify: DBeaver didn't list the lake tables, because ClickHouse hides them by default (fixed). 158 of 159 apps Synced/Healthy (the paused root is OutOfSync until the merge). The live tiers track the branch until the merge. See [handoffs/C.4.md](handoffs/C.4.md) |
| 1.0a | **done** (2026-12-30) | branch `se3/1.0a-delivery-model` in both repos; part 1 of the combined step 1.0a–1.0c. [ADR 0013](../adr/0013-installation-settings-and-product-dependencies.md) (accepted): `infrastructure/environments` is a Helm chart that the root Application renders; it fills in `${settings.…}`, selects the products by their `requires`, and pins every Application to a commit. kagent is converted, with identical manifests in kind, dev and prod. Prototype on a local kind cluster: `products: [kagent]` deploys exactly 8 products, sign-in works. Found: RollingSync never syncs a change that comes without a commit (argo-cd#30556), so the bootstrap does. See [handoffs/1.0a.md](handoffs/1.0a.md). |
| 1.0b | **done** (2026-12-30), with one open point | branch `se3/1.0b-central-settings`; part 2 of the combined step 1.0a–1.0c. All 18 products take their settings from one file, one commit each with an identical render on kind, and declare what they need. Scripts use the same file. Kafka is in wave 3, Cruise Control's switch survives a merge, and kind needs 2.6 GiB less (measured). CI checks names, needs and a made-up installation. On a local cluster under another domain and prefix: 8 products (kagent and what it needs), 64 Applications Synced/Healthy, sign-in with Keycloak on Argo CD and kagent. The suites passed on the Mac (see 1.0c). **Open:** the other nine products on a cluster under another domain. See [handoffs/1.0b.md](handoffs/1.0b.md). |
| 1.0c | **done** (2026-12-30) | branch `se3/1.0c-profiles` in both repos; part 3 of the combined step 1.0a–1.0c. `products: [kagent]` or a profile deploys products with everything they need, `quickstart.sh up kagent` too. `kind-integrations` is dissolved. dev and prod take only committed settings, and `deploy-argo-cd.sh <env> --check` compares a cluster with them. The weekly fresh run builds the profile `light`. On a local cluster: the move from part 2 kept every pod, and a fresh cluster with kagent alone got exactly 8 products and passed the 7 suites that fit. On the Mac: the cluster rebuilt from this branch in 20 minutes, 6 databases restored, 163/163 Synced/Healthy, 14 of 14 suites (565 ok, 0 failed, 2 skipped; the 30-minute wait of the approval gate left out). See [handoffs/1.0c.md](handoffs/1.0c.md). |
| 1.0d1 | done (2026-12-30) | branch `se3/1.0d1-aws-account`. The member account `karchistrate` with a budget whose alerts go to the owner (a test alert arrived from the management account), sign-in through IAM Identity Center without access keys, 32 On-Demand vCPUs in `us-east-2`, `dev.karchistrate.dev` delegated to Route 53, and dev's real settings in the private repo `karchistrate/karchistrate-configuration`. D64: GHCR. D65: a new member account. Nothing was applied with Terraform. See [handoffs/1.0d1.md](handoffs/1.0d1.md). |
| 1.0d2 | done (2026-12-30) | branch `se3/1.0d2-terraform` in karchistrate-platform and karchistrate-configuration. `scripts/aws/`: `up.sh`, `node-test.sh`, `down.sh`, `leftovers.sh`. EKS 1.37 with 3 Graviton nodes came up by script, passed the node test (also the certificate APIs that Substrate needs), and was destroyed by script. Nothing that costs money is left except the DNS zone and the state bucket. Open: one `up.sh` from nothing with the admin access entry, which came with a second apply. See [handoffs/1.0d2.md](handoffs/1.0d2.md). |
| 1.0d3 | done (2026-12-30) | branch `se3/1.0d3-prerequisites` in karchistrate-platform and karchistrate-configuration. `deploy-prereqs.sh` (kgateway, AWS Load Balancer Controller, ExternalDNS, Let's Encrypt certificate, public gateway), `prereqs-test.sh`, `seed-aws-secrets.sh`, and the Argo CD client secret from Secrets Manager; CI rejects `change-me` in every environment. One `up.sh` from nothing, every script twice on EKS, a test app reachable over HTTPS, and a clean `down.sh` with a Gateway in the cluster. See [handoffs/1.0d3.md](handoffs/1.0d3.md). |
| 1.0d4 – 1.0d5 | done for the core (2026-12-30) | branch `se3/1.0d4-bring-up` in karchistrate-platform and karchistrate-configuration, one session. `products: [kagent]` on EKS from scripts and Git: 56 applications Synced and Healthy, trusted certificates, sign-in through Keycloak to Argo CD and kagent (by the owner), and an agent that answered from a Substrate sandbox. Destroyed by script after 69 minutes, and nothing is left in any region that costs money, except the DNS zone, the state bucket and four secrets. Fixed: ExternalSecrets without defaults blocked the rollout (now checked in CI), a fix in Git couldn't reach a blocked rollout (`retry-root-sync.sh`), and `deploy-argo-cd.sh dev` could have written to the kind cluster. The other nine tiers never ran on EKS (Phase D). Open: the real cost, from 2027-01-02 on. See [handoffs/1.0d4.md](handoffs/1.0d4.md). Next: 1.1 |
| 1.1 | done (2026-12-31) | merged as #35. [ADR 0014](../adr/0014-workload-tenancy-and-delivery-contract.md) (accepted): tenants are in the installation's configuration repo and not in this public one; the platform's ApplicationSets deliver them as an account of the tenant; a namespace per unit from a list. The schema of `tenant.yaml`, one example, 12 invalid ones, and the check in CI. Trial on a throwaway kind cluster: the tenant can't leave its namespaces, a broken one doesn't stop the platform, and today's applications need a mapping before impersonation is turned on. Nothing ran on EKS. See [handoffs/1.1.md](handoffs/1.1.md). |
| 1.2a | done (2026-12-31) | merged as #36. Impersonation is enforced, with an account for every project and a check in CI; Keycloak's six applications really run in `keycloak-tenant`; the `platform-tenant` chart, `TENANTS_DIR` for the deploy script, credentials for private repos, and `tenancy-test.sh` with the negative tests. Proven on a throwaway kind cluster with `products: [keycloak]`, and in 1.2c on the Mac; not on EKS. See [handoffs/1.2a.md](handoffs/1.2a.md) |
| 1.2b | done (2026-12-31) | merged as #38 (#37 went into the branch of 1.2a by mistake); the CI check of the documents is merged as karchistrate/karchistrate-configuration#5, and is a required check there. `runs` fills the lists of kagent, Substrate, Strimzi and Spark, each agent namespace gets a `WorkerPool` `agents`, `clean-tenant.sh`, and dev and prod take tenant documents, and prod everything, only from `main`. See [handoffs/1.2b.md](handoffs/1.2b.md) |
| 1.2c | done (2026-12-31) | branch `se3/1.2c-verify`. The Mac runs `main` with impersonation enforced: 163 applications Synced and Healthy, and only Argo CD's own pods were replaced. `tenancy-test.sh run` with all products: 50 checks, 0 failed, nothing left over. `verify-all.sh --quick`: 14 suites, all passed. ADR 0014 corrected in three places. See [handoffs/1.2c.md](handoffs/1.2c.md). Next, in the owner's order: neutral defaults for kind (1.2d), Claude as the default model, 1.3 |
| 1.2d | done (2026-12-31) | merged as #41, karchistrate/karchistrate-workloads#45, karchistrate/karchistrate-configuration#7 and devenv#9; verified on the Mac in 1.3c. The defaults for kind work for anybody (`kind.karchistrate.test`), `SETTINGS_FILE` has only what differs, and the examples take the domain from the cluster. See [handoffs/1.2d.md](handoffs/1.2d.md) |
| 1.3a | done (2026-12-31) | merged as #42; verified on the Mac in 1.3c. 12 `ValidatingAdmissionPolicy` per tenant, one wave before its rights; 179 cases in CI, with the kyverno CLI and on a small kind cluster; the owner confirms the deletion of a database; an optional grant for image registries; the version of the contract. ADR 0014 corrected: one set of policies per tenant. Proven on throwaway kind clusters and on the Mac; not on EKS. See [handoffs/1.3a.md](handoffs/1.3a.md). Next: 1.3b |
| 1.2e | done (2026-12-31) | verified on the Mac in 1.3c; merged as #44, karchistrate/karchistrate-configuration#8 and karchistrate/karchistrate-workloads#46. Claude is the agents' default model, and the models are settings. Example 06 skips one check with Claude for now. See [handoffs/1.2e.md](handoffs/1.2e.md) |
| 1.3b | done (2026-12-31) | merged as #43; verified on the Mac in 1.3c. A tenant asks for an approval gate with `gate` in its document: the namespace, three policies for every caller, a limit on requests, and one approver account for all gates. New: no answer is a rejection by policy, and a step can't report an approval. Proven on throwaway kind clusters with Argo CD, Keycloak and Argo Workflows: approve, reject, no answer and a forged decision; on the Mac only no answer; not on EKS. Example 08 is unchanged until E.9. See [handoffs/1.3b.md](handoffs/1.3b.md). Next: 1.3c |
| 1.3c | done (2026-12-31) | branch `se3/1.3c-verify`, only docs: nothing failed. One deployment on the Mac, 163 applications Synced and Healthy, no pod replaced. `tenancy-test.sh run` with all products: 84 checks, 0 failed, nothing left over. `verify-all.sh --quick` with Claude as the default model: 14 suites, all passed. Not proven: a tenant's Spark job, connector and Kafka user at work. The tag `contract-v1alpha1.1` is on 7a95a62, the tested commit. See [handoffs/1.3c.md](handoffs/1.3c.md). Next: 1.4a |
| 1.4a | done (2026-12-31) | merged as #48. A tenant's realm roles, groups and client secrets come from its document, and no script runs by hand on a new installation: Keycloak's operator grants the service accounts' roles, and a small reconciler adds the rest (ADR 0015). The contract is `v1alpha1.2`. On the Mac: 164 applications Synced and Healthy, `tenancy-test.sh run` 95 checks, 0 failed, `verify-all.sh --quick` 14 suites, all passed. Not on EKS, where it is only rendered. See [handoffs/1.4a.md](handoffs/1.4a.md). Next: 1.4b, after the owner has answered the questions there |
| 1.4b | done (2027-01-01) | branch `se3/1.4b-tenant-network-access`, #50. A label that only the platform sets opens Kafka, buckets, Polaris, ClickHouse and Jaeger for a namespace. A tenant's document asks for it with `access`, and Kafka's CA comes with it. Roles for External Secrets have only `get` on named Secrets. The contract is `v1alpha1.3`. On the Mac, commit `508b12c`: 165 applications Synced and Healthy, no pod replaced, `tenancy-test.sh run` with all products 110 checks, 0 failed, none skipped, `verify-all.sh --quick` 14 suites, all passed, with examples 07 and 11. Not proven: how long a running example has no connection during the rollout, and EKS. See [handoffs/1.4b.md](handoffs/1.4b.md). Next: the tag `contract-v1alpha1.3` after the merge, then 1.4c |
| 1.4c | done (2027-01-01) | branch `se3/1.4c-tenant-data-grants`, #52. Buckets, OpenSearch, Polaris, ClickHouse and Grafana for tenants, and revoked when they leave the document. Verified on the Mac with 1.4d in one deployment: `tenancy-test.sh run` with 188 checks and all 14 suites, 0 failed. See [handoffs/1.4c.md](handoffs/1.4c.md) and [ADR 0017](../adr/0017-data-grants-for-tenants.md) |
| 1.4d | done (2027-01-01) | branch `se3/1.4d-tenant-secrets`, #53 against the branch of 1.4c. A tenant's document says which namespace gets which secret; the operator writes the value into a vault namespace, or on EKS into Secrets Manager, and the platform copies it. The store `aws-secrets-manager` is only for 14 namespaces. The SQL users of people in ClickHouse are in the settings of an installation. Verified on the Mac with 1.4c, 0 failed; not on EKS. See [handoffs/1.4d.md](handoffs/1.4d.md) and [ADR 0018](../adr/0018-secrets-for-tenants.md) |
| 1.5a | done (2027-01-01) | branch `se3/1.5a-cnpg-backup-design`, #51, only docs. [ADR 0016](../adr/0016-database-backups-and-restores-from-git.md) is accepted: the generation of a database is its name in Git, a restored one starts next to the old one, and the switch is a pull request. Tried on a throwaway kind cluster without Argo CD; not on EKS. See [handoffs/1.5a.md](handoffs/1.5a.md). Next: 1.5b, after 1.4c and 1.4d |
| 1.5b | done (2027-01-02) | branch `se3/1.5b-cnpg-backups`, #54. A tenant's database is backed up, restored to a point in time and switched over with pull requests, and a weekly drill restores the newest backup. The archive of a database can't change, and its account is only for it. Argo CD shows a database that can't archive, and an hourly job finds those without a backup. The contract is `v1alpha1.5`. On the Mac, commit `dd0664c`: 169 applications Synced and Healthy, `database-test.sh run` 57 checks, `tenancy-test.sh run` 188 checks, `verify-all.sh --quick` 14 suites, 0 failed, and the alert came and went. A cluster that was made again: only on a throwaway one. Not on EKS. See [handoffs/1.5b.md](handoffs/1.5b.md). Next: 1.6 |
| 1.6 | built, verify pending (2027-01-02) | branch `se3/1.6-product-charts`, draft PR #56 against `main`, **not merged**, no chart published. [ADR 0019](../adr/0019-golden-path-charts.md) is accepted. `platform-db`, `platform-app`, `platform-mcp` and `platform-agent` in `infrastructure/charts/golden-path`, and the workflow that publishes them with a tag. The contract is `v1alpha1.6`. Proven on throwaway kind clusters with Argo CD and Keycloak; not with a real agent, and not on EKS. See [handoffs/1.6.md](handoffs/1.6.md). Next: a verify session on the Mac, then the tags, then 1.7 |
| 1.7 | done (2027-01-02) | branch `se3/1.7-adding-a-tenant`, draft PR #57 against the branch of 1.6, only docs. [ADDING-A-TENANT.md](../../infrastructure/ADDING-A-TENANT.md): add, change, stop and remove a tenant, and what happens to each kind of data. AUTH.md §4.14 has how a tenant's programs sign in. Checked against the scripts, the schema and the charts, not on a cluster. Next: 1.8 |
| 1.8 | built, verify pending (2027-01-02) | branch `se3/1.8-token-audience` in both repos, draft PRs #58 (against the branch of 1.7) and karchistrate/karchistrate-workloads#50, **not merged**. [ADR 0020](../adr/0020-tokens-only-for-their-service.md) is accepted. A tenant's program gets no role of the platform, agentgateway exchanges a person's token for OpenSearch, and agentgateway, OpenSearch, Polaris and Spark Connect refuse tokens for others. `scripts/staging/token-test.sh` tests it, on throwaway kind clusters so far; not with the real agents, and not on EKS. See [handoffs/1.8.md](handoffs/1.8.md). Next: the verify session on the Mac, with E.9 and E.10 |
| 2 – 12.2 | not started | update as sessions complete. 6.5 (delegated token exchange: reassess and try) and 12.2 (look at it again) added 2027-01-02. 11.0 (README v2) added 2026-12-13, 11.0b (the operator's manual) 2026-12-31 |
| D.0 | done (2026-12-30) | in 1.0d1; Phase D only checks it |
| D.1 | built (2026-12-30) | in 1.0d2; runs again after the kind MVP |
| D.2 – D.4 | built (2026-12-30) | in 1.0d3; run again after the kind MVP |
| D.5 | core built (2026-12-30) | in 1.0d4; runs again after the kind MVP, with the tiers that never ran on EKS |
| D.5c | not started | encryption between pods (mTLS), added by the owner on 2027-01-02 |
| D.6 – D.8 | not started | after the kind MVP |
| S.0 – S.7 | not started | SaaS customer tenancy (added 2026-12-13); after Phase D, prod EKS and 11.4 |
