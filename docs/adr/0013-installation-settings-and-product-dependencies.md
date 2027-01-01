# 0013. Installation settings and product dependencies

* **Status:** Accepted (owner, 2026-12-30)
* **Date:** 2026-12-30
* **Roadmap step:** 1.0a (built in 1.0b and 1.0c)
* **Amended:** 2026-12-31, roadmap step 1.2d: on kind, `SETTINGS_FILE` is laid over defaults that work for anybody (decision 1);
  step 1.2e: the AI models are settings (decision 11)
* **Amends:** [ADR 0002](0002-static-applicationsets.md): the ApplicationSets stay static files, but a chart fills them in

## Context
Two problems change the same files, so one decision covers both.

**Settings.** The domain, the image registry, the AWS account, the Git URL and the names of the kind nodes are written into about 330
files. Nobody can install the platform under a domain of their own without changing them, and dev and prod have placeholders
(`example.com`, `111122223333`) that must go before the first deployment on EKS (step 1.0d).

**Dependencies.** Which products are deployed is a list of 18 file names in the bootstrap values. What a product needs is written in
comments, in `quickstart.sh` and in the sync waves, and these disagree. `quickstart.sh` says that substrate needs monitoring. Nothing
that substrate deploys uses it. It says that kafka needs nothing, but kafka deploys a `PodMonitor`, whose CRD comes from monitoring, so
`--without monitoring` would leave kafka's tier stuck.

**The pattern itself is sound.** One ApplicationSet per product, explicit lists and waves give a readable diff and an order that
rebuilds from nothing (proven every week, step 0.9d). Shared Postgres, Kafka, S3, secrets, identity and trust are wanted. What is
missing is that the coupling is stated and checked.

### What needs what
From the rendered manifests of kind: an arrow means that a product uses a CRD, a namespace or a Service of the other one. All products
also need shared-infra (External Secrets), and through it cert-manager.

```mermaid
flowchart BT
  certs[cert-manager]
  eso[shared-infra] --> certs
  postgres --> certs
  rustfs --> eso
  keycloak --> postgres & rustfs
  agentgateway --> keycloak
  monitoring --> keycloak & postgres & rustfs
  kafka --> monitoring & keycloak
  polaris --> monitoring & postgres & rustfs
  workflows[argo-workflows] --> keycloak & postgres & rustfs
  substrate --> keycloak & postgres & rustfs
  kagent --> substrate & agentgateway & postgres
  spark --> workflows & kafka & polaris
  clickhouse --> kafka & polaris & monitoring
  opensearch --> kagent & kafka & agentgateway
  registry[agentregistry] --> kagent & monitoring
  jaeger --> opensearch & agentgateway & monitoring
  kagent -. traces .-> jaeger
  substrate -. traces .-> jaeger
```

The dotted arrows are not requirements. kagent and substrate send traces to jaeger if it is there. Counted as a need, that would be a
cycle: jaeger needs opensearch, which needs kagent.

## Options

### How settings reach the products

| Option | For | Against |
|---|---|---|
| **A. GitOps Bridge:** settings as metadata of Argo CD's cluster Secret, read by a cluster generator in a matrix with the list | known pattern; made for one Argo CD with many clusters | We have one Argo CD per cluster. In a matrix the cluster's `name`, `server` and `project` replace the list's fields of the same name (Argo CD 3.5.2, `matrix.go`), so all 50 files change. By the same code, no matching Secret means no Applications, and Argo CD then deletes them (read, not tried). It doesn't choose products, and the raw manifests and Kustomize folders still need a mechanism |
| **B. The root Application renders one small Helm chart** over the ApplicationSet files ★ | one mechanism for settings and selection, for kind, dev and prod; files stay plain YAML; a wrong setting is an error, and Argo CD then keeps what is deployed; CI renders exactly what Argo CD does | under 200 lines of Helm template to maintain |
| **C. A config management plugin** (`envsubst` in the repo server) | least change to the files | a sidecar to build, patch and secure; can't be rendered without it; D63 wants Helm and Kustomize |
| **D. A script that rewrites the files** in a fork | no mechanism in the cluster | every installation is a fork; D63 rules it out |

### How a product brings its dependencies

| Option | For | Against |
|---|---|---|
| **1. The list, plus a documented map and profiles** | nothing to build | the map is what is wrong today; nothing checks it |
| **2. Each product declares what it requires**, and the chart adds it ★ | naming a product is enough; one line per product; CI compares it with the manifests | declared needs can be too broad: a product is all or nothing |
| **3. Self-contained products** that wait for each other (health gates, retries, an ordering controller) | products can be onboarded one at a time | Argo CD has no dependencies between Applications. Retries hide errors, and a controller is one more thing to run. The waves already order what is there |
| **4. Claims:** shared services offer a database, topic, client or bucket | the right contract for tenants | much larger, and doesn't answer which operators to install. It is Phase 1 (1.1, 1.6), on top of this |

## Decision
**B and 2.** The folder `infrastructure/environments` is a Helm chart, and the root Application renders it.

1. **The settings of an installation** are in `environments/<env>/settings.yaml` and in a file outside of the repo that `SETTINGS_FILE` names. They are
   `domain`, `namePrefix`, `registry`, `repoURL`, `revision`, and for AWS `aws.accountId` and `aws.region`.
   `scripts/aws/up.sh` adds what only Terraform knows: `aws.hostedZoneId`, `aws.vpcId` and `aws.oidcIssuer` (1.0d2).
   `infrastructure/bootstrap/values.schema.json` checks it. Prefixes of labels and APIs, event types and paths in containers are not settings.
   **dev and prod:** the settings and the selection are in a private configuration repo, because this one is public and the settings get the real AWS
   account. The deploy script refuses a file that isn't committed, and records its repo and commit on the root Application (1.0c). So Git says what a
   cluster runs, and who changed it. On kind any file will do. The file isn't encrypted: it has no secrets, and nobody could review the changes.
   **How the two files go together (1.2d):**
   * *kind:* the public file has defaults that work for anybody, with the reserved domain `kind.karchistrate.test`. `SETTINGS_FILE` is laid over it and has only
     what differs; a list in it replaces the default list. So a new default reaches everybody, and nobody's own values are in this repo.
   * *dev and prod:* the public file is a template with made-up values. `SETTINGS_FILE` replaces it, and a setting that is missing there is an error.
     Laid over the template, a forgotten account or domain would become the made-up one.
   * *Both:* an unknown key is an error, because with defaults below it a misspelled one would do nothing. So is a `SETTINGS_FILE` that doesn't exist.
   * `scripts/lib/settings.sh` alone decides this, for every script and for `render-apps.sh`. The chart gets the merged settings, as before.
   * *The danger of defaults:* a shell without `SETTINGS_FILE` has a valid domain, the wrong one. So the scripts that write names into a running kind
     platform compare the domain with its root Application, and stop if it is another one (`same_domain_as_cluster`; `CHANGE_DOMAIN=1` allows it).
2. **`${settings.domain}` in a file** is replaced with the setting. Everything else stays as it is: `{{ }}`, `${VARIABLE}`. An unknown or empty
   setting is an error.
3. **An Application gets settings from the root Application only**, in one of three ways that its list element decides:
   * *vendored chart:* the content of the values file goes into the Application (`helm.valuesObject`)
   * *raw manifests:* the Application renders the files with the same chart. No product gets a chart of its own
   * *Kustomize folder:* the Application overrides the images, and the files of a ConfigMap that have settings

   So no Application reads an unfilled file from Git, not even while the root Application is behind.
4. **Every Application is pinned to the commit that the root Application renders**, not to its branch. RollingSync syncs an Application when its
   revision changes, but not when only its spec does (argoproj/argo-cd#30556; seen on 3.5.2, see Trial). With the branch, an Application could
   see a new commit before its new values, and then never sync them. A changed setting doesn't come with a commit, so `deploy-argo-cd.sh` syncs what
   it changed (`sync-changed-apps.sh`), in the order of the waves.
5. **A list element names what is particular to it.** The chart adds the Git URL, the revision, the sources and the `templatePatch`, which were
   copied into 50 files.
6. **`platform.karchistrate.dev/requires: "agentgateway,keycloak"`** on an ApplicationSet names its direct, hard needs. `products: [kagent]` deploys
   kagent and all that it needs, directly or not. An unknown name is an error. Waves keep the order, so every need has to be in an earlier wave than
   its product. The chart and CI check that (1.0b), and with it that there is no cycle. A limit on the depth would not: the longest chain has eight products today.
7. **The same mechanism for kind, dev and prod.** They differ in their files, not in how they are delivered.
8. **The selection is in the settings of the bootstrap release, not in this repo** (1.0c). It is a property of an installation, like its domain.
   In this repo it would be the same for everybody. Profiles, which are named lists of products, are in this repo (`environments/profiles.yaml`), and
   `products` takes their names like a product's. For dev and prod the selection is in the private configuration repo, next to the settings.
   Without names, every product is deployed. The list of file names (`include`, `exclude`) is gone, and a root Application that still has one is an error.
9. **`kind-integrations` is dissolved** (1.0c). Each of its secrets serves one consumer: the OpenAI key goes to kagent, OpenSearch's client key
   to opensearch, and the Keycloak client of the RustFS console to keycloak, which always has RustFS below it on kind.
10. **What only one cluster knows of its databases** (the backup archive, a restore) is a value of the root Application, `databases.<name>`.
    `cnpg-backups.sh` chooses it before Argo CD is installed. Before, it patched the live Applications in a race with Argo CD, and any changed
    source dropped it.
11. **The AI models are settings with defaults, in every environment** (1.2e): `models.default` is the provider of the agents that don't name one
    (`anthropic` or `openai`), `models.anthropic` and `models.openai` are the model of each, and `models.openaiChat` is the one of OpenSearch. The default is Claude.
    * *Where the defaults are:* `infrastructure/environments/values.yaml`, the values of the chart itself. They are no property of an installation, unlike an account or a domain, so dev
      and prod get them too, and decision 1 stays as it is for all others. Helm puts them below the settings of the root Application. So a cluster whose last
      `deploy-argo-cd.sh` is older than a setting still renders after a merge, and gets the default. `settings.sh` reads the same file, for the scripts.
      A later setting that works for everybody can go there too. One that only the installation can know can't.
    * *How the provider is chosen:* settings only replace strings, and the CRD refuses `spec.anthropic` with another provider. So there is one file for each provider,
      `modelconfig-default-<provider>.yaml`, with the same two names, and the setting is a part of the file name that the Application includes. The chart
      refuses a provider without a file. Otherwise the Application would render without the default models, and delete them.
      Two alternatives were worse: both providers' fields in one file need conditions in the manifests, which decision 3 rules out, and a patch for each provider in the
      ApplicationSet hides the model there.
    * *API keys are never settings.* They come from the vault. The Claude key is optional there: its ExternalSecret writes a placeholder while it is missing,
      because a Degraded one would stop the rollout of a merge on every cluster that doesn't have the key yet.
    * *Fixed:* the embedding model, because the index depends on it. Routing, fallback and budgets for each provider are step 3.1.

## Trial
**kagent is converted** in kind, dev and prod: two charts, a database, routes, a Keycloak client and a Kustomize folder. The rendered manifests of
all Applications are identical before and after: 161 Applications with 1213 objects on kind, 146 with 959 in dev and in prod.
With a made-up installation nothing of today's names is left in kagent, and with the names replaced back only a checksum differs.

**kagent alone on a new kind cluster** (the workstation, 2026-12-30). For this the other products had their `requires` too, which come with 1.0b. Without
them, `products: [kagent]` leaves out cert-manager, because kagent itself doesn't use it. With them, it deployed exactly eight products (cert-manager, shared-infra,
postgres, rustfs, keycloak, agentgateway, substrate and kagent) with 64 Applications, all Synced and Healthy. Sign-in with Keycloak works on
Argo CD and on kagent. On the same cluster:

| Change | Result |
|---|---|
| an upgrade to a newer version of this chart | all Applications on the new commit after about 30 seconds; no pod and no object changed; the databases kept their archives |
| a commit that changes one value of kagent | deployed by itself after about 45 seconds; one Deployment changed |
| another `domain` in the settings, without a commit | the four Applications that use it stayed OutOfSync until `sync-changed-apps.sh` synced them, in the order of their waves |
| the old `domain` again | the same, and all 64 Applications had exactly the specs of before |
| a commit with an unknown setting and another, valid change | the root Application reports the file and the setting; nothing is deployed, not the valid change either; fixed by the next commit |

**The move from `main`,** on a local cluster built from `main` with five products and a database: `deploy-argo-cd.sh` from this branch changed no pod and no
object, and the database kept its archive. The way back works too: `deploy-argo-cd.sh` from `main`, **without** `ARGOCD_TARGET_REVISION`, and then
`cnpg-backups.sh reapply` from `main`. Without `reapply`, the database's Application has lost its archive, and a sync would make it write to another one.

**What could delete a product,** on such a cluster too (five products, 26 Applications):

| Change | Result |
|---|---|
| the folder `applicationsets/` disappears from the commit that a root Application from `main` follows: a merge before the move | the root Application is `Unknown` and reports the missing folder. Also after a hard refresh and a manual sync with pruning, no ApplicationSet, Application or pod changed |
| `deploy-argo-cd.sh` from this branch in that state | the cluster has moved after 89 seconds; no pod replaced |
| a product leaves the selection | nothing is deleted; the script names the product and waits. A later commit waits too |
| the sync is stopped and the product put back | everything as before |
| the deletion is confirmed | the product is deleted, the later commit is deployed, and the script ends |
| a misspelled product | an error; no Application changed |

The 15 GiB workstation is just enough for kagent's selection, next to an editor. When tests ran on it at the same time, the cluster ran out of memory, and it
recovered only with one Keycloak instance instead of two. So the rest of the prototype ran with one.

## Consequences
* A new installation writes one file with what differs, and changes nothing in this repo. On kind it needs none.
* A merge is deployed in two steps: the root Application changes the ApplicationSets, which change the Applications. The Argo CD UI shows
  the filled values, and each Application shows the commit that it runs.
* One chart renders most Applications (102 of 161 on kind are raw manifests), so a mistake in a template reaches all of them, and CI shows what a PR changes
  (1.0b). A change that renders the same doesn't make them OutOfSync: Argo CD compares manifests, not files. So `ignoreDifferences` isn't needed, and
  it would hide real changes.
* Whatever edits a generated Application by hand is undone by the next merge. Kafka's Cruise Control switch did that, so 1.0b made it a value of
  the root Application.
* A changed setting or selection needs `deploy-argo-cd.sh`, not only a merge. ADR 0002 accepted this for the list.
* **A product that leaves the selection is deleted with its data, but only after somebody has confirmed it:** the chart sets `Prune=confirm` on every
  ApplicationSet. Until then the root Application deploys nothing else, not even later commits. `deploy-argo-cd.sh` says what it waits for, and how to
  confirm or keep the product. A name in `products` that doesn't exist is an error, which the script reports before it changes anything.
* The root Application has Helm's `resource-policy: keep`. Whoever deletes it deletes every product with its data. The bootstrap from before this
  ADR does so on a running cluster when `ARGOCD_TARGET_REVISION` is set: it turns the root Application off, and Helm deletes it. That happened on a
  throwaway cluster in this step. With `keep`, the same command deleted nothing.
* The folders `applicationsets/` are now `appsets/`. A root Application from before this ADR would deploy the new files without their patch, and Argo CD
  would delete the products' Applications. Now it finds no folder, reports an error and changes nothing (see Trial).
* `live-verify` in karchistrate-workloads renders the chart too, and compares images with the settings filled in. Otherwise it would refuse every
  conversion of a product with data as an upgrade.
* **A cluster from before this ADR has to move before the first converted product is merged:** run `deploy-argo-cd.sh` from the branch, with
  `ARGOCD_TARGET_REVISION=<branch>`, merge, and run it again without. Otherwise its Applications read kagent's files from `main` as they are. Later
  conversions need nothing.
* `infrastructure/products/` is outside of the chart, so its files can't have settings. The Keycloak operator has an image there, and got a Kustomize
  folder in each environment (1.0b).
* CI (1.0b) fails on a literal domain, account, registry or Git URL outside of the settings, renders every environment with a made-up installation,
  and compares `requires` with what the manifests use.

### Where to test another domain
1.0b is done when all 18 products run under another domain and name prefix. They use about 26 GiB on the Mac mini, and the workstation has 15 GiB: it holds
kagent and its seven dependencies, but not OpenSearch and Kafka with theirs. **Decided** (owner, 2026-12-30): one deployment on the Mac mini for
1.0a to 1.0c. It has the owner's domain, because the suites name it. So another domain is tested with kagent's selection on the workstation, and with the
rendered manifests of every product (CI). **Open:** the other nine products on a cluster under another domain, sign-in above all. More urgent since 1.2d: the default
domain is now one that only kagent's selection has run under.

## References
* `infrastructure/environments/Chart.yaml` and `templates/`: the chart. `scripts/staging/render-apps.sh` renders an environment as Argo CD does.
* Plan steps 1.0a to 1.0c, decision D63.
