# Quick start: Karchistrate on your own kind cluster

`kind/scripts/quickstart.sh` builds the whole platform on a local [kind](https://kind.sigs.k8s.io/) cluster: Argo CD,
Keycloak SSO, and every product tier, reconciled from this repository. It needs no accounts or tokens of the
project owner. It runs on macOS (Docker Desktop) and Linux, on arm64 and amd64.

## What you need

* **Docker** with enough memory for the products you choose (run `kind/scripts/quickstart.sh products`):

  | Products | In use | Docker memory (minimum / recommended) | CPUs |
  | --- | --- | --- | --- |
  | all (default) | ~24 GiB | 31 / 42 GiB | 12+ |
  | `light` (without Kafka and OpenSearch) | ~13 GiB | 17 / 24 GiB | 8+ |
  | `kagent` (and what it needs) | ~11 GiB | 14 / 19 GiB | 8+ |

  Plus 200+ GB of free disk for images and data (less with fewer products). On Docker Desktop: *Settings → Resources*.
* The CLIs `kind`, `kubectl`, `helm`, [`yq` v4 (mikefarah)](https://github.com/mikefarah/yq), `jq`, `openssl`,
  `curl`, `git` (see [scripts/prereqs/](scripts/prereqs/README.md)).
* `sudo`, once at the end: for the `/etc/hosts` block and for trusting the local CA. On Linux, the script may also
  raise two kernel limits (`vm.max_map_count`, inotify) with `sudo` before it creates the cluster.
* No tokens: the repository and its images are public. Only a private fork needs `ARGOCD_REPO_TOKEN` (fine-grained,
  *Contents: read*).

## Run it

```bash
git clone https://github.com/karchistrate/karchistrate-platform.git
cd karchistrate-platform
export OPENAI_API_KEY=<key>      # optional: kagent's OpenAI models stay unavailable without it
kind/scripts/quickstart.sh up    # 30–60 min; deletes an existing cluster of the same name (asks first)
```

At the end it prints the URLs and the password of **`platform-admin`**, a kind-only test user that is an admin in every
product (see [IDENTITIES.md](infrastructure/IDENTITIES.md)). The password is generated for your cluster. To read it later:

```bash
kubectl -n keycloak get secret keycloak-local-vault -o jsonpath='{.data.platform-admin-password}' | base64 -d; echo
```

## Choosing what to install

Every product is installed by default. **Name the ones you want, and you get those and everything they need**, or
leave some out:

```bash
kind/scripts/quickstart.sh products                       # list products, memory, needs, profiles
kind/scripts/quickstart.sh up kagent                      # kagent, and what it needs
kind/scripts/quickstart.sh up light                       # a profile: everything without Kafka and OpenSearch
kind/scripts/quickstart.sh up --without kafka,opensearch  # also leaves out spark, clickhouse and jaeger, which need them
```

| Product | What you get | Needs, besides the first row |
| --- | --- | --- |
| always there | Argo CD, Keycloak, cert-manager, External Secrets, CloudNativePG, RustFS (S3) | |
| `agentgateway` | AI/MCP gateway and its UI | |
| `monitoring` | Prometheus, Alertmanager, Grafana | |
| `argo-workflows` | Argo Workflows and Events | |
| `substrate` | Agent Substrate, which runs kagent's agents | |
| `kafka` | Strimzi Kafka with Keycloak OAuth | monitoring |
| `polaris` | Apache Polaris (Iceberg REST catalog) | monitoring |
| `kagent` | kagent: agents and UI | agentgateway, substrate |
| `spark` | Spark operator and History Server | argo-workflows, kafka, monitoring, polaris |
| `clickhouse` | ClickHouse: a shared 2-replica analytics database (alpha operator), also in Grafana and for desktop SQL clients; reads the lakehouse | kafka, monitoring, polaris |
| `opensearch` | OpenSearch and Dashboards (RAG, traces) | agentgateway, kafka, kagent, substrate |
| `jaeger` | Jaeger tracing UI | agentgateway, monitoring, opensearch |
| `agentregistry` | Agent Registry | agentgateway, kagent, monitoring, substrate |

The needs are declared by the products themselves (`platform.karchistrate.dev/requires` in
`infrastructure/environments/kind/appsets/`), and the profiles are in `infrastructure/environments/profiles.yaml`.

Your choice is saved to `~/.local/state/karchistrate/quickstart-values.yaml` and layered onto the bootstrap chart
(`BOOTSTRAP_VALUES_EXTRA`). To change it, run the quick start again with other names.

## Your own domain

The domain, the cluster's name, the image registry and the Git repository are in one settings file. Copy it, change what you need, and
export its path. Nothing in the repository changes:

```bash
cp infrastructure/environments/kind/settings.yaml ~/my-platform.yaml   # e.g. domain: lab.example.test, namePrefix: lab
export SETTINGS_FILE=~/my-platform.yaml                                # for every script, not only this one
kind/scripts/quickstart.sh up                                          # https://kagent.lab.example.test
```

* `domain` needs at least two parts. It doesn't have to exist: the script maps the names in `/etc/hosts`, and the local CA signs them.
* `namePrefix` names the kind cluster. Two clusters can't run at the same time, because both need ports 80 and 443.
* Change `repoURL` for a fork, and `registry` if you mirror the images yourself.
* Pick them before the first `up`: that is when the certificate and the names inside the cluster are made.

## How it works

* **Hostnames.** The default domain is `kind.karchistrate.dev`. Public DNS points its names at the project
  owner's LAN, so the script adds a managed block to your `/etc/hosts` (`# BEGIN karchistrate` … `# END karchistrate`)
  that maps them to `127.0.0.1`, and checks that they resolve before it prints the URLs. Inside the cluster, CoreDNS
  sends `iam.<domain>` to the gateway.
* **TLS.** `.dev` is HSTS-preloaded, so browsers won't let you click through a bad certificate. A CA generated on
  your machine (`~/.local/state/karchistrate/tls/ca.crt`, name-constrained to your domain) signs the
  gateway certificate. The script adds it to your OS trust store, and every SSO client in the cluster trusts it too.
* **Data.** Databases start empty. Persistent volumes live in `local_mount/` in your clone. Every database archives
  to the in-cluster RustFS (`local_mount/rustfs-data`), so a rebuild restores them; `teardown --purge` starts over.
* **GitOps.** Argo CD deploys `main` from GitHub, not your working tree. To test your own changes, push a branch
  and set `ARGOCD_TARGET_REVISION=<branch>`.

## Troubleshooting

* **The browser still warns about the certificate.** Restart it. Firefox has its own store: import
  `~/.local/state/karchistrate/tls/ca.crt` (*Settings → Privacy & Security → Certificates*), or set
  `security.enterprise_roots.enabled` to `true` on macOS/Windows. Chrome on Linux reads `~/.pki/nssdb`: install
  `certutil` (`libnss3-tools`) and run `kind/scripts/use-cluster.sh trust-ca`.
* **A name doesn't resolve to 127.0.0.1.** A VPN or DNS proxy may bypass `/etc/hosts`. Check with
  `kind/scripts/quickstart.sh hosts`. On WSL, `/etc/hosts` is regenerated at startup unless `/etc/wsl.conf` sets
  `[network] generateHosts = false`; Windows browsers need `kind/scripts/use-cluster.sh local`.
* **Apps stay Progressing.** A first sync takes 30–60 min while images download. Watch with
  `KUBECONFIG=~/.kube/config_kind kubectl -n argocd get applications`. Pods in `ImagePullBackOff` usually mean
  missing GHCR credentials. Evictions or `OOMKilled` mean Docker needs more memory, or fewer products.
* **An app stays OutOfSync/Missing** (a RollingSync step finished without syncing it and left auto-sync off): the
  quick start syncs such apps once progress stalls for 5 min; otherwise sync it once in the Argo CD UI.
* **Signing in to an app fails right after the bootstrap.** Re-run `scripts/bootstrap/sync-keycloak-realm.sh kind`.
* **kagent has no models.** Export `OPENAI_API_KEY` and run `scripts/bootstrap/deploy-kagent.sh kind`.
* **Argo CD is down.** Use the break-glass `admin` account; the script prints how to read its password.

## Teardown

```bash
kind/scripts/quickstart.sh teardown           # delete the cluster and the /etc/hosts block; keep data and the CA
kind/scripts/quickstart.sh teardown --purge   # also delete local_mount/ data and the local CA (and untrust it)
```
