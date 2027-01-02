# Argo CD bootstrap chart

The **one manual step** that stands up GitOps. A small umbrella Helm chart that
installs Argo CD + the handover objects (AppProject, controller cluster RBAC,
kgateway HTTPRoute, root Application). It **does not define products**: those are
explicit static ApplicationSets (see below), which the root Application deploys.

```
scripts/bootstrap/deploy-argo-cd.sh kind
# = helm dependency build + helm upgrade --install argocd infrastructure/bootstrap
#   + scripts/bootstrap/seed-secrets.sh, for the secrets that Git doesn't have
```

## Settings of the installation

[`environments/<env>/settings.yaml`](../environments/kind/settings.yaml) has everything that differs from one
installation to the next: domain, name prefix, image registry, Git repo and revision, and the AWS account and region.
[`values.schema.json`](values.schema.json) lists and checks the keys. Keep yours outside of the repo, in a file that `SETTINGS_FILE` names:

```
SETTINGS_FILE=~/my-platform.yaml scripts/bootstrap/deploy-argo-cd.sh kind
```

* **kind:** the file in this repo has defaults that work for anybody. Yours is laid over it and needs only what differs. A list
  in it replaces the default list.
* **dev and prod:** the file in this repo is a template with made-up values. Yours replaces it, so it has to be complete. A setting that is
  missing there is an error, and never comes from the template.
* **Both:** a key that doesn't exist and a file that doesn't exist are errors. The script prints the files that it used, and `--check`
  compares the merged result with the cluster.

A file says `${settings.domain}` where the domain belongs. How it gets in:
[ADR 0013](../../docs/adr/0013-installation-settings-and-product-dependencies.md). Every script takes the settings
from [`scripts/lib/settings.sh`](../../scripts/lib/settings.sh), the only place that puts the files together. So export `SETTINGS_FILE` for every script.
Scripts that would write another domain into a running kind platform stop. `CHANGE_DOMAIN=1` allows it.

After a change of the settings, run the script again. To see what it does first, without a cluster:
`scripts/staging/render-apps.sh kind <out dir>`.

Argo CD itself is **not** managed by Argo CD: a merged change to `environments/<env>/bootstrap/values.yaml`
(for example an `argocd-cm` setting) takes effect only when this chart is applied again. Re-run
`deploy-argo-cd.sh` with the same variables as before. To check the change first, compare `helm get manifest argocd -n argocd` with

```
helm template argocd infrastructure/bootstrap -n argocd -f <(SETTINGS_ENVIRONMENT=<env> scripts/lib/settings.sh settings) \
  -f <(SETTINGS_ENVIRONMENT=<env> scripts/lib/settings.sh fill infrastructure/environments/<env>/bootstrap/values.yaml)
```

Helm can't fill settings into a subchart's values, so the script does. The chart refuses a file that nobody has filled in.

## What it renders

| Template | Purpose |
| --- | --- |
| `argo-cd` subchart | Installs Argo CD (HA, namespace-scoped, multi-tenant). |
| `crds/` | The 3 argo CRDs (Application/ApplicationSet/AppProject), installed **first** so the AppProject applies in the same release. |
| `templates/appproject.yaml` | The `AppProject` scoping the products (explicit namespace list in values). |
| `templates/additional-projects.yaml` | Scoped projects of products (`additionalProjects`), like `keycloak-tenant`. |
| `templates/tenancy-project.yaml` | The project `tenancy`: what the platform sets up for each tenant. None of the platform's namespaces, except `argocd`, `kafka` and `keycloak`. |
| `templates/cluster-rbac.yaml` | The ONE out-of-band controller cluster grant (also allows namespaced `roles`/`rolebindings` so per-namespace RBAC can be a GitOps prereq). |
| `templates/httproute.yaml` | kgateway HTTPRoute for the Argo CD UI. |
| `templates/applicationsets-app.yaml` | The root Application `<env>-applicationsets`: the settings, the selection of products, the tenants, and each database's backup archive. It renders [`../environments`](../environments/Chart.yaml). |

Argo CD **Application health checks** and **ApplicationSet Progressive Syncs** are
enabled in the argo-cd `configs` (needed by the ApplicationSets' RollingSync).

## Sync impersonation

Argo CD syncs as the account that the AppProject names, and refuses a project that names none (`values.yaml`,
`application.sync.impersonation.enabled` and `.enforced`). The projects here name Argo CD's own account.

- **A merge doesn't turn it on.** It is in this chart, so it takes a run of `deploy-argo-cd.sh`. On a cluster from before it,
  the script first gives every project in use its account, and only then turns it on. Argo CD's own pods restart, no others.
- **Back:** check out the commit from before, and run its `deploy-argo-cd.sh` with the same variables.
- Is it on? `kubectl -n argocd get configmap argocd-cm -o yaml | grep impersonation`

## Tenants

A tenant is a team or repo that brings its own workloads
([ADR 0014](../../docs/adr/0014-workload-tenancy-and-delivery-contract.md)). It is a document, `<tenant>/tenant.yaml`, in the
configuration repo of the installation and never in this one. The schema and an example are in
[`schemas/v1alpha1/`](../schemas/v1alpha1/). What a tenant may do with its grants, and how to read a refusal:
[TENANTS.md](../TENANTS.md). Step by step: [ADDING-A-TENANT.md](../ADDING-A-TENANT.md). Verified on kind (Step 1.3c), not on EKS yet.

```
TENANTS_DIR=<configuration repo>/<env>/tenants \
TENANT_REPO_CREDENTIAL_<TENANT>=<read-only token> \
  scripts/bootstrap/deploy-argo-cd.sh <env>
```

- Without `TENANTS_DIR` there are no tenants. **Export it for every later run**, like `SETTINGS_FILE`: a run without it takes the
  tenants out of the root Application. They keep running, but nobody updates what the platform set up for them.
- The script checks all documents first ([`check-tenants.py`](../../scripts/staging/check-tenants.py)), and changes nothing if one
  is wrong. dev and prod take the documents only as they are on `main` of their repo on the server now, and the repo and commit
  are recorded with the other files.
- **A private repo:** give the credential once, with the tenant's name in capitals and `_` for `-`. A token for
  `https://`, a private key for `ssh://` or `git@`. It becomes a repository Secret that only the project of this tenant can use.
  It is never in the document. A later run without the variable keeps the Secret.
- For each tenant, the root Application has `tenant-<name>-base` (namespaces, rights, limits) and `tenant-<name>-delivery` (the
  project and the ApplicationSet that finds its units), both from [`charts/platform-tenant`](../charts/platform-tenant/).
  A tenant that is broken doesn't hold up the platform.
- **`runs` in the document** adds the namespace to the lists of the products that act only in listed namespaces: `agents` for kagent
  and Substrate, `kafkaConnect` for Strimzi, `spark` for Spark's operator
  ([`environments/templates/_tenants.tpl`](../environments/templates/_tenants.tpl)). The operators restart for it, and the running
  workloads don't.
- **`access` in the document** becomes labels on the namespace, `access.platform.karchistrate.dev/<service>`, which open the network to Kafka, Polaris,
  ClickHouse or Jaeger and bring Kafka's CA ([TENANTS.md](../TENANTS.md#shared-services)). No operator restarts for it.
- **A namespace with agents gets a `WorkerPool` named `agents`** with the environment's own worker image. The Harness of an agent
  refers to it: `spec.substrate.workerPoolRef.name: agents`. A tenant can't write one, and no network rules there either.
- The script and `--check` end with what is worth knowing: a grant whose product isn't deployed, a repo that can't be read, and a
  tenant or namespace that is still there without a document. Nothing is deleted.
- Can a tenant leave its limits? `scripts/staging/tenancy-test.sh run` tries it, on kind.

**Cleaning up** is a second step, because taking something out of Git deletes nothing.
[`scripts/bootstrap/clean-tenant.sh`](../../scripts/bootstrap/clean-tenant.sh) shows what it will delete, and asks. The runbook, with what happens to the data: [ADDING-A-TENANT.md](../ADDING-A-TENANT.md#remove-a-tenant). In short:

0. a single database: take its file out of the tenant's repo, then `clean-tenant.sh confirm <namespace> cluster/<name>`
   ([why](../TENANTS.md#deleting-a-database))
1. a unit: take its folder out of the tenant's repo, then `clean-tenant.sh unit <tenant> <unit>`
2. a namespace: clean its units, take it out of the document, run `deploy-argo-cd.sh`, then `clean-tenant.sh namespace <namespace>`. The same for an
   [approval gate](../TENANTS.md#an-approval-gate), whose rules go last
3. a tenant: back up, take its document away, run `deploy-argo-cd.sh`, then `clean-tenant.sh tenant <tenant>`. The account goes after the
   units, because Argo CD deletes with it, and the policies go last

It refuses what would come back, because it is still in Git. To stop a tenant at once and keep its data: take its document away,
run `deploy-argo-cd.sh`, and `kubectl delete namespace tenant-<tenant>`.

## Products = explicit static ApplicationSets

Product definitions are **plain, reviewable YAML** — one `ApplicationSet` file per
tier under [`../environments/<env>/appsets/`](../environments/kind/appsets):

```
environments/kind/appsets/
  kind-shared-infra.yaml   # external-secrets (ESO)
  kind-postgres.yaml       # operator (+ commented cluster stack)
  kind-kafka.yaml
  kind-kagent.yaml
```

Each is a standard ApplicationSet: a `list` generator with one explicit element
per component, a `RollingSync` strategy (sync-wave steps), a static `template`,
and no sources. The root Application adds those from the element: `helm` (chart +
values file) or `path` (raw manifests or a Kustomize folder).

- **Toggle a product:** add/remove/edit its file (or comment elements, like the
  postgres cluster stack). The diff shows the exact operational change.
- **Deploy only some products:** name them, next to the settings (the same file, or one in
  `BOOTSTRAP_VALUES_EXTRA`):

  ```yaml
  applicationSets:
    products: [kagent]
  ```

  They and all that they need are deployed, by the annotation `platform.karchistrate.dev/requires`
  on each ApplicationSet. A name can also be a profile, a list of products in
  [`environments/profiles.yaml`](../environments/profiles.yaml): `[light, kafka]`. Without names,
  every product is deployed. A name that doesn't exist is an error, and Argo CD then keeps what
  is deployed. To see the result first: `scripts/staging/render-apps.sh sets <env> <file>`.
- **Remove a product:** leave it out of the selection, or delete its file. **That deletes
  its data too, so Argo CD waits until you confirm it** (`Prune=confirm` on every
  ApplicationSet): with *Confirm Pruning* on the root Application in the UI, or

  ```sh
  kubectl -n argocd annotate --overwrite applications.argoproj.io <env>-applicationsets \
    argocd.argoproj.io/deletion-approved="$(date -u +%FT%TZ)"
  ```

  Until then the root Application deploys nothing else, not even later commits. To keep the
  product instead, put it back, stop the waiting sync (*Terminate* in the UI), and run
  `deploy-argo-cd.sh` again. The script says all this while it waits.
- **Per-machine layering:** `BOOTSTRAP_VALUES_EXTRA` (colon-separated values
  files, last wins) is layered on `values.yaml` by `deploy-argo-cd.sh` and
  `seed-secrets.sh` alike, so the seeders follow the same subset.
  `kind/scripts/quickstart.sh up <products>` writes its selection to
  `~/.local/state/karchistrate/quickstart-values.yaml` this way
  ([QUICKSTART.md](../../QUICKSTART.md)). Re-run with the same variable: an
  upgrade without it drops the overlay.
- **dev and prod run what is in Git.** For them `deploy-argo-cd.sh` takes the settings, the
  selection and `bootstrap/values.yaml` only as they are committed (prod: as they are on `main` of their repo on the server), in this repo or in a private one
  (`SETTINGS_FILE=<its clone>/dev/settings.yaml`). It records their repo, commit and path on the root
  Application, as `platform.karchistrate.dev/configuration`. A commit there deploys nothing by
  itself: run the script. kind takes any file.
- **Does the cluster still run what the files say?** `deploy-argo-cd.sh <env> --check` compares the
  live root Application with them and changes nothing.
- **Pick a branch:** `ARGOCD_TARGET_REVISION=<branch> scripts/bootstrap/deploy-argo-cd.sh kind`,
  or `revision` in the settings. The root Application follows it, and pins every Application
  to the commit that it finds there.
- **Change a setting or the selection:** edit the file and run `deploy-argo-cd.sh` again, with the
  same variables. Such a change has no new commit, and RollingSync doesn't sync an Application
  without one (argoproj/argo-cd#30556). So the script ends with `sync-changed-apps.sh`, which
  syncs what the change left OutOfSync, wave by wave.
- **A product never gets healthy, and its fix is in Git:** the root Application waits for the product
  on the old commit and doesn't deploy the fix. `scripts/bootstrap/retry-root-sync.sh <env>` stops
  that sync, and Argo CD goes on with the newer commit. It deletes nothing.
- **ESO gating:** RollingSync rolls out `wave -2 → 0 → 1`, and the `*-secrets`
  (ExternalSecret) sits at wave 0 while the workload is wave 1 — so kagent/
  postgres workloads don't start until ESO has materialised the secret.

## Prerequisites are GitOps now

Namespaces + the per-namespace Argo CD controller RBAC are **not** created by
scripts any more — each product ships a `manifests/prereq/` bundle
(namespaces + `argocd-rbac.yaml`) that its ApplicationSet deploys at **sync-wave
`-2`**, before the operator (wave `0`). The broadened cluster ClusterRole in
`cluster-rbac.yaml` lets the controller lay down those namespaced grants itself.

What remains genuinely out-of-band are the true secrets: on kind, the local vaults that
`scripts/bootstrap/deploy-<product>.sh` seeds with generated passwords, and the API keys of the models, `ANTHROPIC_API_KEY` and `OPENAI_API_KEY`.

## Registry auth is node-level (no imagePullSecrets)

Image pull auth is handled at the **node**, not per-namespace. `deploy-kind.sh`
generates a Docker `config.json` from your local `GHCR_USER`/`GHCR_TOKEN` and
mounts it into the kind nodes at `/var/lib/kubelet/config.json`; the kubelet uses
it as a cluster-wide pull credential. So **no `imagePullSecrets` are needed in
any manifest**, and Argo CD never manages a registry secret — the repo stays
clean of infrastructure credentials. The generated file
(`kind/.ghcr-docker-config.json`) is gitignored; only the blank mount +
`kind/ghcr-docker-config.json.example` template are committed.

This is the local analog of the cloud pattern:

| | kind | AKS | EKS |
| --- | --- | --- | --- |
| Node pull auth | kubelet `config.json` | `az aks update --attach-acr` (kubelet MI `AcrPull`) | node IAM role `AmazonEC2ContainerRegistryReadOnly` |

On AKS/EKS the workload/app **secrets** (not registry) come from Key Vault /
Secrets Manager via ESO using **Workload Identity** — Argo CD manages the
`ExternalSecret`/`SecretStore` CRs, ESO (not Argo CD) holds the vault access.

## Self-management & dev/prod (TODO)

- **Argo CD self-management** is not wired up by default; add a static
  ApplicationSet element pointing at the vendored argo-cd chart (and commit
  `bootstrap/charts`) if you want Argo CD to manage itself.
- **dev/prod:** the chart's own `values.yaml` is **env-agnostic** — every
  environment-specific value (`global.environment`/`project`/`domain`/`image`,
  `project.destinationNamespaces`, and the Argo CD HA sizing / replica counts)
  lives ONLY in the per-env overlay `environments/<env>/bootstrap/values.yaml`.
  To onboard dev/prod, copy the kind overlay to
  `environments/<env>/bootstrap/values.yaml` and set those values (image repo
  differs by registry — GHCR on kind, ACR/ECR on AKS/EKS; keep hard pod
  anti-affinity ON for multi-node clusters), plus (AKS/EKS) storage/gateway
  specifics + registry auth (attach-ACR / ECR instead of the kind kubelet
  `config.json`). Mirror the static ApplicationSets under
  `environments/<env>/appsets/`, repointing the `environments/kind/...`
  value/manifest paths in each element. The base chart is reused as-is — no
  chart edits per env.

## Legacy path

The previous app-of-apps tree is preserved under
[`deprecated/infrastructure/releases/app_of_apps`](../../deprecated/infrastructure/releases/app_of_apps) (grouped roots, no monolithic
`kind` root). Switch back with `deprecated/scripts/argocd/argocd-app-of-apps-sync.sh`.
