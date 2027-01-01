# Quick start: Karchistrate on your own kind cluster

`kind/scripts/quickstart.sh` builds the whole platform on a local [kind](https://kind.sigs.k8s.io/) cluster: Argo CD,
Keycloak SSO, and every product tier, reconciled from this repository. It needs no account, no token,
no domain and no other repository. It runs on macOS (Docker Desktop) and Linux, on arm64 and amd64.

## What you need

* **Docker** with enough memory for the products you choose (run `kind/scripts/quickstart.sh products`):

  | Products | In use | Docker memory (minimum / recommended) | CPUs |
  | --- | --- | --- | --- |
  | all (default) | ~22 GiB | 29 / 40 GiB | 12+ |
  | `light` (without Kafka and OpenSearch) | ~13 GiB | 17 / 23 GiB | 8+ |
  | `kagent` (and what it needs) | ~10 GiB | 13 / 17 GiB | 8+ |

  Plus 200+ GB of free disk for images and data (less with fewer products). On Docker Desktop: *Settings → Resources*.
* The CLIs `kind`, `kubectl`, `helm`, [`yq` v4 (mikefarah)](https://github.com/mikefarah/yq), `jq`, `openssl`,
  `curl`, `git` (see [scripts/prereqs/](scripts/prereqs/README.md)).
* `sudo`, once at the end: for a block in `/etc/hosts` (the default domain has no DNS) and for trusting the local CA. On Linux, the script may also
  raise two kernel limits (`vm.max_map_count`, inotify) with `sudo` before it creates the cluster.
* No tokens: the repository and its images are public. Only a private fork needs `ARGOCD_REPO_TOKEN` (fine-grained,
  *Contents: read*).

## Run it

```bash
git clone https://github.com/karchistrate/karchistrate-platform.git
cd karchistrate-platform
export ANTHROPIC_API_KEY=<key>   # optional: Claude, the default model of the agents
export OPENAI_API_KEY=<key>      # optional: OpenAI, for agents that choose it, and for OpenSearch's RAG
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

## Your own values

You don't need any for the quick start. The defaults are in
[`infrastructure/environments/kind/settings.yaml`](infrastructure/environments/kind/settings.yaml): the domain `kind.karchistrate.test`,
the cluster name `karchistrate`, this Git repository and its images.

To change something, don't edit that file. Write a file of your own, outside of the repository, **with only what differs**, and
export its path:

```yaml
# ~/my-platform.yaml
global:
  settings:
    domain: lab.example.test
```

```bash
export SETTINGS_FILE=~/my-platform.yaml   # for every script, not only this one: put it into your shell's profile
kind/scripts/quickstart.sh up             # https://kagent.lab.example.test
```

* Everything that your file doesn't name keeps its default. A list in your file replaces the default list. A complete copy of the
  defaults works too, but then you don't get later changes of them.
* A misspelled key is an error, and so is a `SETTINGS_FILE` that doesn't exist. The scripts print which files they used.
* `domain` needs at least two parts. It doesn't have to exist: the script maps the names in `/etc/hosts`, and the local CA signs them.
* **The AI models** are settings too. For OpenAI as the default of the agents, write `models: {default: openai}` below `settings`, next to `domain`, and export
  `OPENAI_API_KEY`. The names of the models and their defaults are in
  [`infrastructure/environments/values.yaml`](infrastructure/environments/values.yaml). On a running cluster, a change needs only
  `scripts/bootstrap/deploy-argo-cd.sh kind`. Keys never go into a settings file.
* `namePrefix` names the kind cluster. Two clusters can't run at the same time, because both need ports 80 and 443.
* Change `repoURL` for a fork, and `registry` if you mirror the images yourself.
* **Choose the domain before the first `up`.** The certificate, the names inside the cluster and the sign-in clients are made for it. To change it
  later, start over with `teardown --purge`, which deletes the data. On a running cluster, the scripts refuse another domain, so a shell
  without your `SETTINGS_FILE` can't move your platform back to the default one.

These are options of your machine, not settings of the platform, so they are environment variables:

* `KIND_LISTEN_ADDRESS=0.0.0.0`: other machines can reach the cluster's ports. The default is `127.0.0.1`, only yours. Set it before
  the cluster is created.
* `KIND_PUBLIC_TLS=1`: a public certificate and a DNS record, for a domain that you own ([README.md](README.md#a-cluster-for-other-machines)).

## How it works

* **Hostnames.** The default domain is `kind.karchistrate.test`. `.test` is reserved for uses like this one, so
  no DNS server has these names. The script adds a managed block to your `/etc/hosts` (`# BEGIN karchistrate` … `# END karchistrate`)
  that maps them to `127.0.0.1`, and checks that they resolve before it prints the URLs. Inside the cluster, CoreDNS
  sends `iam.<domain>` to the gateway. Don't add names by hand: `quickstart.sh hosts` writes the whole block again. With a domain
  that has a DNS record for `*.<domain>`, you don't need the block.
* **TLS.** A CA generated on your machine (`~/.local/state/karchistrate/tls/ca.crt`, name-constrained to your domain) signs the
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
  no connection to `ghcr.io`, or your own `registry` without the images or without credentials. Evictions or `OOMKilled` mean Docker needs more memory, or fewer products.
* **An app stays OutOfSync/Missing** (a RollingSync step finished without syncing it and left auto-sync off): the
  quick start syncs such apps once progress stalls for 5 min; otherwise sync it once in the Argo CD UI.
* **Signing in to an app fails right after the bootstrap.** `kubectl -n keycloak logs deploy/keycloak-realm-reconciler` names what Keycloak's realm still lacks.
* **Agents don't answer.** The default model is Claude: export `ANTHROPIC_API_KEY` and run `scripts/bootstrap/deploy-kagent.sh kind`. It says which
  keys are missing, and what doesn't work without them. To use OpenAI instead, see [Your own values](#your-own-values).
* **Argo CD is down.** Use the break-glass `admin` account; the script prints how to read its password.

## Teardown

```bash
kind/scripts/quickstart.sh teardown           # delete the cluster and the /etc/hosts block; keep data and the CA
kind/scripts/quickstart.sh teardown --purge   # also delete local_mount/ data and the local CA (and untrust it)
```
