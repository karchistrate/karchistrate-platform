# Karchistrate Platform

**A GitOps-managed data platform that runs autonomous workloads, including AI agents, securely and as first-class
citizens. Identity, data, messaging, streaming and observability are built in.**

Karchistrate brings the foundations of an enterprise data platform together: databases, a lakehouse, streaming, search,
single sign-on, secrets and observability. It scales out, you extend it with your own products and workloads, and it
runs on open-source software, from one machine to the cloud. Agents get what a production service gets: an identity,
least-privilege access to tools and data, an audit trail, and a platform it can be rebuilt on from Git. It assembles
proven open-source products (Argo CD, Keycloak, kagent, Agent Substrate, agentgateway, CloudNativePG, Kafka,
OpenSearch and more) into one cluster that Argo CD reconciles from this repository.

> 🎬 **Demo:** _coming soon: a short recording of a kind cluster bootstrapping from Git and an agent answering a
> question over RAG with its own identity._
> <!-- ![Demo](docs/assets/demo.gif) -->

## Why

Most agent demos run on a laptop, with a shared API key and no record of who did what. Karchistrate's goal is the
opposite: agents as **first-class, governed workloads**.

* **Agents have identities, not secrets.** Each agent calls MCP tools with a short-lived, per-actor JWT that Agent
  Substrate mints. The gateway and the data service authorize that identity, and no agent holds a credential
  ([ADR 0003](docs/adr/0003-actor-jwt-mcp-auth.md)).
* **Everything is GitOps.** Static ApplicationSets ([ADR 0002](docs/adr/0002-static-applicationsets.md)) deliver every
  product, in order, from Git. A full rebuild converges with no manual steps beyond secrets, and restores databases
  from continuous backups.
* **The same platform runs locally and in the cloud.** An environment-first layout
  ([ADR 0001](docs/adr/0001-environment-first-layout.md)) runs the same products on `kind` and on EKS (`dev`/`prod`),
  swapping local fakes for AWS-native services.
* **Reproducible and reviewable.** Charts are vendored and patched explicitly, and images are pinned, digest-tracked
  and mirrored ([ADR 0005](docs/adr/0005-vendored-charts-and-patch-policy.md)). Every change is a reviewable diff.

## Architecture

The platform as it runs today on kind (17 ApplicationSets, about 140 Argo CD Applications):

```mermaid
flowchart TB
  git[(This repo<br/>main)] --> argocd
  subgraph cluster[Kubernetes cluster: kind today, EKS for dev/prod]
    argocd[Argo CD<br/>bootstrap chart + static ApplicationSets]
    subgraph edge[Edge & trust]
      kgw[kgateway<br/>ingress, HTTPRoutes]
      certs[cert-manager + trust-manager]
      eso[External Secrets]
    end
    subgraph id[Identity]
      kc[Keycloak<br/>realm platform: SSO + M2M]
      o2p[oauth2-proxy]
    end
    subgraph agents[Agents]
      kagent[kagent agents]
      sub[Agent Substrate<br/>gVisor sandboxes, actor JWTs]
      reg[Agent Registry]
      agw[agentgateway<br/>LLM egress, MCP routes]
      mcp[MCP servers<br/>OpenSearch RAG, Agent Registry]
    end
    subgraph data[Data & messaging]
      pg[(CloudNativePG<br/>Postgres)]
      kafka[(Strimzi Kafka)]
      os[(OpenSearch<br/>search + vectors)]
      lake[Spark + Polaris<br/>Iceberg lakehouse]
      s3[(RustFS<br/>S3 object store)]
    end
    wf[Argo Workflows]
    subgraph obs[Observability]
      prom[Prometheus + Grafana]
      jaeger[Jaeger]
    end
  end
  llm[(LLM providers)]
  argocd -. deploys .-> edge & id & agents & data & wf & obs
  kagent --> sub --> agw
  agw --> mcp --> os
  agw --> llm
  kgw --> o2p --> kagent
  kc -. tokens .-> kgw & agw & kafka & os
  pg -- WAL + base backups --> s3
  lake --> s3
  terraform[Terraform<br/>VPC, EKS, IAM, ECR] -. provisions .-> cluster
```

Where it's going (an event backbone, governance and human-in-the-loop, an agentic software developer) is in the
[target architecture](docs/roadmap/PLAN.md#2-target-architecture).

## Status

| Environment | State |
|---|---|
| `kind` | Running: every tier Synced/Healthy on a 4-node arm64 cluster, with SSO, continuous database backups and a RAG agent. Works on one machine without DNS or accounts. Options: a domain of your own with a Let's Encrypt certificate, and a Cloudflare Tunnel for inbound webhooks |
| `dev` (EKS) | Not running; it comes up on demand. The core (Argo CD, cert-manager, PostgreSQL, Keycloak, agentgateway, Agent Substrate and kagent) ran on EKS once, on 2026-12-30: installed and removed by script, with trusted certificates, sign-in through Keycloak, and an agent that answered from a Substrate sandbox ([evidence](docs/roadmap/handoffs/1.0d4-evidence.md)). The other tiers are only validated in CI and never ran on EKS |
| `prod` (EKS) | Placeholder, migrated to the `dev` shape when needed |

## Quick start (kind)

Run the whole platform on your own machine (Docker with 29–40 GiB for every tier, less with fewer):

```bash
kind/scripts/quickstart.sh products       # what each product costs and needs
kind/scripts/quickstart.sh up [<product>...]  # create kind, bootstrap Argo CD, trust the local CA, print URLs
```

No tokens are needed: the gateway uses a certificate from a CA generated on your machine, and databases start
empty. See **[QUICKSTART.md](QUICKSTART.md)** for prerequisites, opting out of tiers, troubleshooting and teardown.

The defaults work without an account, a domain or another repository. Your own domain, cluster name or fork go into a file with
only what differs, and `SETTINGS_FILE` names it ([Your own values](QUICKSTART.md#your-own-values)).

### A cluster for other machines

By default only your machine reaches the cluster, under `kind.karchistrate.test`. To share it on your network, use a domain that you
own and that is a zone in Cloudflare. All of this is optional, and each part works without the others:

```bash
export SETTINGS_FILE=~/my-platform.yaml    # global: {settings: {domain: kind.example.com}}
export KIND_LISTEN_ADDRESS=0.0.0.0         # other machines reach the ports; the default is 127.0.0.1
export KIND_API_SANS=<IP of the machine>   # kubectl from another machine (kind/scripts/use-cluster.sh remote)
export KIND_PUBLIC_TLS=1                   # Let's Encrypt certificate and the DNS record *.<domain>
export KIND_REMOTE_IP=<IP of the machine>  # where that record points
export CLOUDFLARE_API_TOKEN=<token>        # for KIND_PUBLIC_TLS; permissions in kind/scripts/deploy-cloudflare-dns-tls.sh

kind/scripts/deploy-kind-argocd.sh     # deletes and creates the cluster without asking, installs Argo CD, deploys every product
kubectl -n argocd get applications     # watch it converge (20–40 min)

cp scripts/local/identities.example.sh scripts/local/identities.sh   # then edit; gitignored
scripts/local/identities.sh            # your users and clients in Keycloak; re-run after every rebuild
```

With `KIND_PUBLIC_TLS=1` the bootstrap checks the Cloudflare token before it deletes anything, then issues the
gateway's Let's Encrypt certificate and publishes the `*.<domain>` DNS record once cert-manager is up.
The issued certificate is saved under `~/.local/state/karchistrate/tls/` and restored on the next rebuild, so
rebuilds don't order a new one (Let's Encrypt allows 5 identical certificates a week). Until it's issued, the
gateway serves the local-CA certificate, which every SSO client also trusts. For inbound webhooks, also run
`CLOUDFLARE_TUNNEL_TOKEN=<token> kind/scripts/deploy-cloudflare-tunnel.sh`.

To deploy only some products, with everything they need, use `quickstart.sh up kagent`, or layer a values
file with `applicationSets.products: [kagent]` through `BOOTSTRAP_VALUES_EXTRA` (see
[bootstrap/README.md](infrastructure/bootstrap/README.md)).

## Repository layout

```
infrastructure/
  bootstrap/       Argo CD bootstrap chart (the one manual step)
  environments/    kind/ dev/ prod/: per-environment values, manifests and ApplicationSets
  charts/          vendored Helm charts (never hand-edited)
  chart-patches/   local fixes re-applied to vendored charts
  images/          image pins and digests, plus Dockerfiles for platform-built images
  products/        environment-agnostic raw manifests and kustomize bases
  registry.yaml    chart pins and registry namespace
  terraform/       AWS substrate for dev/prod (VPC, EKS, IAM, ECR)
platforms/         one design doc per product: decisions, capabilities, runbooks
scripts/           bootstrap, staging (mirror/build/validate), prereqs, local identities
kind/              kind cluster config and scripts
docs/adr/          architecture decision records
docs/roadmap/      the plan, its status tracker and step handoffs
deprecated/        retired material, kept for reference
```

## Documentation

* **Roadmap:** [docs/roadmap/PLAN.md](docs/roadmap/PLAN.md). The master plan, with its phases and §8 status tracker.
* **Decisions:** [docs/adr/](docs/adr/README.md).
* **Playbooks:** [Adding a product](infrastructure/ADDING-A-PRODUCT.md) ·
  [Upgrading a chart or image](infrastructure/UPGRADING.md) · [Repository layout](infrastructure/FOLDERS.md).
* **Operator's manual:** [a placeholder so far](docs/OPERATORS-MANUAL.md), with who decides what, and where.
* **Security model:** [Authentication & authorization](infrastructure/AUTH.md) ·
  [Identities](infrastructure/IDENTITIES.md).
* **Products:** `platforms/<product>/README.md`, e.g. [kagent](platforms/kagent/README.md),
  [Agent Substrate](platforms/substrate/README.md), [Keycloak](platforms/keycloak/README.md),
  [Postgres](platforms/postgres/README.md).

## Contributing

`main` is protected: changes land through pull requests that pass the `ci-ok` check
([.github/rulesets/](.github/rulesets/README.md)). Coding agents (and humans) should start with
[AGENTS.md](AGENTS.md). Report vulnerabilities privately; see [SECURITY.md](SECURITY.md).

## License

[Apache License 2.0](LICENSE) ([ADR 0007](docs/adr/0007-licensing.md)). Third-party charts, manifests and images keep
their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [NOTICE](NOTICE). The license does not
cover the "Archistrate" name; see [TRADEMARKS.md](TRADEMARKS.md). Contributions are welcome under the DCO
([CONTRIBUTING.md](CONTRIBUTING.md)).
